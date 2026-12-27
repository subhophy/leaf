import Foundation

/// The text as the server has it. In the newer form that is more than what anyone is `shown`.
protocol LiveServerText {
    associatedtype Op: LiveOp
    associatedtype Here: LiveHere where Here.Op == Op
    init?(_ doc: OverleafDoc)
    var shown: NSString { get }
    /// The same text, for the side of the editor.
    var here: Here { get }
    /// One of its own.
    var copy: Self { get }
    /// Whether they can be made, one after the other.
    func fits(_ ops: [Op]) -> Bool
    mutating func make(_ op: Op)
    func difference(to other: Self) -> Op
    func inWhole(_ shown: Int) -> Int
}

/// What stands between the text in the editor and the server's: turns a change of one into one of the other.
protocol LiveHere {
    associatedtype Op: LiveOp
    /// You made `edit`. It is a tracked change if `tracker` says whose.
    mutating func edit(_ edit: TextOp, _ tracker: Tracker?) -> Op
    mutating func take(_ op: Op) -> TextOp
    func inShown(_ whole: Int) -> Int
}

/// Whose edits Overleaf is to keep as tracked changes: yours, while Track Changes is on for you.
struct Tracker: Equatable { let user: String }

/// A change to send: `before` names the connections it went out on already, for the server to tell whether it has it;
/// `after` works out the text that it leads to, which the server checks in the older form; nil in the newer.
struct Outgoing {
    let op: [Any], before: [String], after: (@Sendable () -> String)?
}

/// One of Overleaf's text documents while it is edited here and there at once.
protocol LiveDocument {
    var id: String { get }
    /// The number of changes the server has made to the text known here.
    var version: Int { get }
    var isSettled: Bool { get }
    /// Whether a change is on its way.
    var isSending: Bool { get }
    /// The server's text at `version`, as it is shown, and once it has made the change on its way.
    var server: String { get }
    var withSent: String? { get }

    /// Someone here changed the text.
    mutating func edited(_ edit: TextOp, _ tracker: Tracker?)
    /// The change to send now over the connection `source`, if none is on its way.
    mutating func next(from source: String) -> Outgoing?
    /// What to send again over the connection `source`, as it may have been lost with the one before.
    mutating func again(from source: String) -> Outgoing?
    /// The server's changes since `version`, as read over the connection `source`. Answers with what they change in
    /// the text here, up to the first that doesn't fit.
    mutating func read(_ updates: [Any], over source: String) -> [TextOp]
    /// The server says that it made a change: ours, if it doesn't say what. `early`: it said so before the changes
    /// were last read. Answers with what that changes in the text here.
    mutating func made(_ update: [String: Any], early: Bool) throws -> [TextOp]
    /// The server's text is now `doc`, and what happened in between isn't known: take the difference for one
    /// change by someone else. Answers with what it changes in the text here.
    mutating func jumped(to doc: OverleafDoc) throws -> TextOp
    /// Where a place in the server's text, by line and column from 0, is in the text here.
    func place(row: Int, column: Int) -> Int
}

enum LiveTrouble: Error {
    /// A change is missing, or doesn't fit the text: what is known here isn't what is there.
    case lost
}

extension OverleafDoc {
    /// The document for live editing, with `edits` made here that the server doesn't have.
    func live(edits: TextOp, _ tracker: Tracker?) -> LiveDocument {
        history == nil ? LiveText<PlainText>(self, edits: edits, tracker)! : LiveText<HistoryText>(self, edits: edits, tracker)!
    }
}

/// At any moment
///
///     the text here = the server's text, as far as it is known here, then `sent`, then `waiting`
///
/// where `sent` is the one change on its way and `waiting` what was typed since. A change by someone else
/// is fitted round both (`LiveOp.transform`), so typing never waits for the network and nobody's text is
/// replaced. The server numbers the changes it makes, which tells a repeated one and a missing one.
struct LiveText<Text: LiveServerText>: LiveDocument {
    typealias Op = Text.Op
    let id: String
    private(set) var version: Int
    private var text: Text, here: Text.Here
    private var sent: Op?, waiting = Op()
    /// The names of the connections `sent` went out on: the server tells by them that it has it already.
    private var sources: [String] = []

    // The server says each change once and in order, but maybe also some that were read already. The older form's
    // numbers tell those. In the newer one the server numbers a change as its sender did, who may not have known of
    // others made before it, so a low number says nothing.
    private var isNumbered: Bool { Text.self == PlainText.self }
    /// The connection that changes are heard over, and those last read, as `name` has them.
    private var connection = "", known: [String] = []
    /// Whether all that was read has been heard too, so that the next change heard is the next one made.
    private var isInStep = false
    /// Changes of ours known to be made before the server has said so.
    private var unheard = 0

    var isSettled: Bool { sent == nil && waiting.isEmpty }
    var isSending: Bool { sent != nil }
    var server: String { text.shown as String }

    init?(_ doc: OverleafDoc, edits: TextOp, _ tracker: Tracker?) {
        guard let text = Text(doc) else { return nil }
        id = doc.id
        version = doc.version
        self.text = text
        here = text.here
        edited(edits, tracker)
    }

    mutating func edited(_ edit: TextOp, _ tracker: Tracker?) { waiting.append(here.edit(edit, tracker)) }

    mutating func next(from source: String) -> Outgoing? {
        guard sent == nil, !waiting.isEmpty else { return nil }
        sent = waiting
        waiting = Op()
        sources = []
        return again(from: source)
    }

    mutating func again(from source: String) -> Outgoing? {
        guard let sent, sources.last != source else { return nil }           // still on its way there
        connection = source
        defer { sources.append(source) }
        var after: (@Sendable () -> String)?
        if Text.self == PlainText.self {
            let text = text.copy
            after = { var with = text; with.make(sent); return with.shown as String }
        }
        return Outgoing(op: sent.json, before: sources, after: after)
    }

    mutating func read(_ updates: [Any], over source: String) -> [TextOp] {
        if source != connection { (connection, unheard) = (source, 0) }
        isInStep = false
        known = []
        var changes: [TextOp] = []
        for u in updates {
            guard let u = u as? [String: Any], let op = u["op"], let theirs = try? take(op, by: Self.source(u)) else { break }
            changes += theirs
            known.append(Self.name(u))
        }
        return changes
    }

    mutating func made(_ update: [String: Any], early: Bool) throws -> [TextOp] {
        guard let v = update["v"] as? Int, v <= version else { throw LiveTrouble.lost }
        let op = update["op"]
        if isNumbered {
            if v < version { return [] }
        } else if op == nil {
            if unheard > 0 { unheard -= 1; return [] }
            if sent == nil { return [] }
        } else if v < version, !isInStep {
            let name = Self.name(update)
            if known.contains(name) { isInStep = name == known.last; return [] }
            if early { return [] }
            throw LiveTrouble.lost                             // new or long known: reading on from here tells
        }
        isInStep = true
        return try take(op, by: Self.source(update))
    }

    /// Make the next change: `op`, by `source`; nil for ours.
    private mutating func take(_ op: Any?, by source: String?) throws -> [TextOp] {
        if op == nil || source.map(sources.contains) == true {
            guard let sent, text.fits([sent]) else { throw LiveTrouble.lost }
            text.make(sent)
            settle(heard: op == nil)
            version += 1
            return []
        }
        guard let ops = Op.read(op), text.fits(ops) else { throw LiveTrouble.lost }
        version += 1
        return ops.map { fit($0) }
    }

    /// `sent` is made. If that wasn't `heard` over this connection, but it went out on it, it will be.
    private mutating func settle(heard: Bool) {
        if !heard, sources.last == connection { unheard += 1 }
        sent = nil
    }

    private static func source(_ update: [String: Any]) -> String? { (update["meta"] as? [String: Any])?["source"] as? String }

    /// What tells a change from every other: nobody sends two at once.
    private static func name(_ update: [String: Any]) -> String {
        let meta = update["meta"] as? [String: Any]
        return "\(update["v"] ?? "") \(meta?["source"] ?? "") \(meta?["ts"] ?? "")"
    }

    mutating func jumped(to doc: OverleafDoc) throws -> TextOp {
        guard let now = Text(doc) else { throw LiveTrouble.lost }
        var theirs = text.difference(to: now)
        // `sent` may be in it. It is if the text there is closer to one with it.
        if let sent {
            var with = text.copy
            with.make(sent)
            let rest = with.difference(to: now)
            if rest.size < theirs.size {
                text = with
                settle(heard: false)
                theirs = rest
            }
        }
        version = doc.version
        return fit(theirs)
    }

    private mutating func fit(_ theirs: Op) -> TextOp {
        var op = theirs
        text.make(op)
        if let mine = sent { (sent, op) = Op.transform(mine, op) }
        (waiting, op) = Op.transform(waiting, op)
        return here.take(op)
    }

    func place(row: Int, column: Int) -> Int {
        // Line by line through copies of its characters: asking for each by itself is slow in a long text.
        let server = text.shown
        var start = 0, end = server.length, line = 0, at = 0
        var units = [UInt16](repeating: 0, count: 4096)
        search: while at < server.length {
            let n = min(units.count, server.length - at)
            server.getCharacters(&units, range: NSRange(location: at, length: n))
            for i in 0..<n where units[i] == 10 {
                if line == row { end = at + i; break search }
                line += 1
                start = at + i + 1
            }
            at += n
        }
        let place = text.inWhole(min(start + max(column, 0), end))
        return here.inShown(waiting.moved(sent?.moved(place, pushed: false) ?? place, pushed: false))
    }

    var withSent: String? {
        guard let sent else { return nil }
        var with = text.copy
        with.make(sent)
        return with.shown as String
    }
}

/// The text of a document of the older form, ShareJS text: what there is of it is shown.
struct PlainText: LiveServerText {
    private let text: NSMutableString

    init?(_ doc: OverleafDoc) { text = NSMutableString(string: doc.text) }
    private init(_ text: NSMutableString) { self.text = text }

    var shown: NSString { text }
    var here: AsIs { AsIs() }
    var copy: PlainText { PlainText(text.mutableCopy() as! NSMutableString) }
    func fits(_ ops: [TextOp]) -> Bool { ops.allSatisfy { $0.fits(text) } }          // an update here holds one
    mutating func make(_ op: TextOp) { op.apply(to: text) }
    func difference(to other: PlainText) -> TextOp {
        TextOp(LineEdit.byWord(text as String, other.text as String), in: Array((text as String).utf16))
    }
    func inWhole(_ shown: Int) -> Int { shown }

    /// A change to it is the same in the editor.
    struct AsIs: LiveHere {
        mutating func edit(_ edit: TextOp, _ tracker: Tracker?) -> TextOp { edit }
        mutating func take(_ op: TextOp) -> TextOp { op }
        func inShown(_ whole: Int) -> Int { whole }
    }
}

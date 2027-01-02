import Foundation

/// The text as the server has it. In the newer form that is more than what anyone is `shown`.
protocol LiveServerText {
    associatedtype Op: LiveOp
    associatedtype Here: LiveHere where Here.Op == Op
    typealias Batch = LiveBatch<Op>
    init?(_ doc: OverleafDoc)
    var shown: NSString { get }
    /// The same text, for the side of the editor.
    var here: Here { get }
    /// One of its own.
    var copy: Self { get }
    /// Whether they can be made, one after the other.
    func fits(_ ops: [Op]) -> Bool
    mutating func make(_ batch: Batch)
    func difference(to other: Self) -> Op
    func inWhole(_ shown: Int) -> Int
    /// The tracked changes and comments in the text here, which is this one after `mine`.
    func review(after mine: [Batch], _ here: Here) -> Review
    /// Take them as `doc` has them: they are of the same text, but may have changed by other ways.
    mutating func adopt(_ doc: OverleafDoc)
    /// Whether the server has these tracked changes yet.
    func has(_ changes: Set<String>) -> Bool
    /// They were accepted there.
    mutating func accepted(_ changes: Set<String>)
    /// What isn't known here for sure any more, and is to be read again.
    var isUnsure: Bool { get }
}

/// What stands between the text in the editor and the server's: turns a change of one into one of the other.
protocol LiveHere {
    associatedtype Op: LiveOp
    /// You made `edit`. It is a tracked change if `tracker` says whose.
    mutating func edit(_ edit: TextOp, _ tracker: Tracker?) -> Op
    mutating func take(_ op: Op) -> TextOp
    func inShown(_ whole: Int) -> Int
    /// Put the comment `id` on `words`, at `place` here.
    mutating func comment(_ id: String, on words: String, at place: Int) -> Op
    /// Accept tracked changes; nil if that isn't done by a change to the text.
    mutating func accept(_ changes: Set<String>) -> Op?
}

/// Whose edits Overleaf is to keep as tracked changes: yours, while Track Changes is on for you, or always
/// if you are a reviewer, whose other edits it refuses.
struct Tracker: Equatable {
    let user: String
    var isReviewer = false
}

/// What goes to Overleaf as one: a change, and if it is tracked, for whom.
struct LiveBatch<Op: LiveOp> {
    var op: Op
    var signature: Signature?
}

/// A change to send: `before` names the connections it went out on already, for the server to tell whether it has it;
/// `after` works out the text that it leads to, which the server checks in the older form; nil in the newer.
struct Outgoing {
    let op: [Any], signature: Signature?, before: [String], after: (@Sendable () -> String)?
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

    /// The tracked changes and comments in the text here.
    var review: Review { get }
    /// Whether the document has to be read again to be sure of them (see `adopt`).
    var isUnsure: Bool { get }
    /// Someone here changed the text.
    mutating func edited(_ edit: TextOp, _ tracker: Tracker?)
    /// Put the comment `id` on `words`, at `place`.
    mutating func comment(_ id: String, on words: String, at place: Int)
    /// Accept tracked changes. False if Overleaf has to be asked to (the older form).
    mutating func accept(_ changes: Set<String>) -> Bool
    /// Whether the server has these tracked changes yet, and is to be asked to accept them; they were accepted there.
    func has(_ changes: Set<String>) -> Bool
    mutating func accepted(_ changes: Set<String>)
    /// The document as it was just read again, at the version known here: its tracked changes and comments are so.
    mutating func adopt(_ doc: OverleafDoc)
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
    private var sent: Text.Batch?, waiting: [Text.Batch] = []
    /// Text put back here met another change on its way, and the server then doesn't see that it was put back.
    private var isPuzzled = false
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
    private var mine: [Text.Batch] { (sent.map { [$0] } ?? []) + waiting }
    var review: Review { text.review(after: mine, here) }
    var isUnsure: Bool { isPuzzled || text.isUnsure }

    init?(_ doc: OverleafDoc, edits: TextOp, _ tracker: Tracker?) {
        guard let text = Text(doc) else { return nil }
        id = doc.id
        version = doc.version
        self.text = text
        here = text.here
        edited(edits, tracker)
    }

    mutating func edited(_ edit: TextOp, _ tracker: Tracker?) {
        let op = here.edit(edit, tracker)
        if let last = waiting.last, !last.op.isComment, last.signature?.user == tracker?.user { waiting[waiting.count - 1].op.append(op) }
        else { waiting.append(.init(op: op, signature: tracker.map { Signature(seed: Signature.seed(), user: $0.user) })) }
        waiting.removeAll(where: \.op.isEmpty)
    }

    // On its own, as not everyone who may comment may edit.
    mutating func comment(_ id: String, on words: String, at place: Int) { waiting.append(.init(op: here.comment(id, on: words, at: place))) }

    mutating func accept(_ changes: Set<String>) -> Bool {
        guard let op = here.accept(changes) else { return false }
        if !op.isEmpty { waiting.append(.init(op: op)) }
        return true
    }

    func has(_ changes: Set<String>) -> Bool { text.has(changes) }
    mutating func accepted(_ changes: Set<String>) { text.accepted(changes) }

    mutating func adopt(_ doc: OverleafDoc) {
        guard doc.version == version else { return }
        text.adopt(doc)
        here = text.here
        for batch in mine { _ = here.take(batch.op) }
        isPuzzled = false
    }

    mutating func next(from source: String) -> Outgoing? {
        guard sent == nil, !waiting.isEmpty else { return nil }
        sent = waiting.removeFirst()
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
        return Outgoing(op: sent.op.json, signature: sent.signature, before: sources, after: after)
    }

    mutating func read(_ updates: [Any], over source: String) -> [TextOp] {
        if source != connection { (connection, unheard) = (source, 0) }
        isInStep = false
        known = []
        var changes: [TextOp] = []
        for u in updates {
            guard let u = u as? [String: Any], let op = u["op"], let theirs = try? take(op, u["meta"] as? [String: Any]) else { break }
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
        return try take(op, update["meta"] as? [String: Any])
    }

    /// Make the next change: `op`, as `meta` has it; nil for ours.
    private mutating func take(_ op: Any?, _ meta: [String: Any]?) throws -> [TextOp] {
        if op == nil || (meta?["source"] as? String).map(sources.contains) == true {
            guard let sent, text.fits([sent.op]) else { throw LiveTrouble.lost }
            text.make(sent)
            settle(heard: op == nil)
            version += 1
            return []
        }
        guard let ops = Op.read(op), text.fits(ops) else { throw LiveTrouble.lost }
        version += 1
        let signature = (meta?["tc"] as? String).map {
            Signature(seed: $0, user: meta?["user_id"] as? String ?? "", date: OverleafDate.read(meta?["ts"]) ?? Date())
        }
        return ops.map { fit(.init(op: $0, signature: signature)) }
    }

    /// `sent` is made. If that wasn't `heard` over this connection, but it went out on it, it will be.
    private mutating func settle(heard: Bool) {
        if !heard, sources.last == connection { unheard += 1 }
        sent = nil
    }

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
        defer { adopt(doc) }
        return fit(.init(op: theirs))
    }

    private mutating func fit(_ theirs: Text.Batch) -> TextOp {
        var op = theirs.op
        text.make(theirs)
        if let mine = sent?.op {
            (sent!.op, op) = Op.transform(mine, op)
            if (sent!.op as? TextOp)?.restores == true { isPuzzled = true }
        }
        for i in waiting.indices { (waiting[i].op, op) = Op.transform(waiting[i].op, op) }
        waiting.removeAll(where: \.op.isEmpty)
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
        return here.inShown(mine.reduce(place) { $1.op.moved($0, pushed: false) })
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
    typealias Op = TextOp
    private let text: NSMutableString
    private var ranges: TrackedRanges

    init?(_ doc: OverleafDoc) { self.init(NSMutableString(string: doc.text), doc.ranges) }
    private init(_ text: NSMutableString, _ ranges: TrackedRanges) { self.text = text; self.ranges = ranges }

    var shown: NSString { text }
    var here: AsIs { AsIs() }
    var copy: PlainText { PlainText(text.mutableCopy() as! NSMutableString, ranges) }
    func fits(_ ops: [TextOp]) -> Bool { ops.allSatisfy { $0.fits(text) } }          // an update here holds one
    mutating func make(_ batch: Batch) {
        batch.op.apply(to: text)
        ranges.make(batch.op, tracked: batch.signature)
    }
    func difference(to other: PlainText) -> TextOp {
        TextOp(LineEdit.byWord(text as String, other.text as String), in: Array((text as String).utf16))
    }
    func inWhole(_ shown: Int) -> Int { shown }
    func review(after mine: [Batch], _ here: AsIs) -> Review {
        mine.reduce(into: ranges) { $0.make($1.op, tracked: $1.signature) }.review
    }
    mutating func adopt(_ doc: OverleafDoc) { ranges = doc.ranges }
    func has(_ changes: Set<String>) -> Bool { changes.isSubset(of: ranges.review.changes.map(\.id)) }
    mutating func accepted(_ changes: Set<String>) { ranges.remove(changes: changes) }
    var isUnsure: Bool { ranges.isUnsure }

    /// A change to it is the same in the editor.
    struct AsIs: LiveHere {
        mutating func edit(_ edit: TextOp, _ tracker: Tracker?) -> TextOp { edit }
        mutating func take(_ op: TextOp) -> TextOp { op.withoutComments }
        func inShown(_ whole: Int) -> Int { whole }
        mutating func comment(_ id: String, on words: String, at place: Int) -> TextOp { TextOp(comment: id, on: words, at: place) }
        mutating func accept(_ changes: Set<String>) -> TextOp? { nil }
    }
}

import Foundation

/// One of Overleaf's text documents while it is edited here and there at once. At any moment
///
///     the text here = the server's text, as far as it is known here, then `sent`, then `waiting`
///
/// where `sent` is the one change on its way and `waiting` what was typed since. A change by someone else
/// is fitted round both (`TextOp.transform`), so typing never waits for the network and nobody's text is
/// replaced. The server numbers the changes it makes, which tells a repeated one and a missing one.
struct LiveText {
    let id: String
    /// The number of changes the server has made to the text known here.
    private(set) var version: Int
    /// The server's text at `version`.
    let server: NSMutableString
    private(set) var sent: TextOp?
    private(set) var waiting = TextOp()
    /// The names of the connections `sent` went out on: the server tells by them that it has it already.
    private(set) var sources: [String] = []

    var isSettled: Bool { sent == nil && waiting.isEmpty }

    enum Trouble: Error {
        /// A change is missing, or doesn't fit the text: what is known here isn't what is there.
        case lost
    }

    /// The document as the server has it, with `edits` made here that it doesn't have.
    init(_ doc: OverleafDoc, edits: TextOp) {
        id = doc.id
        version = doc.version
        server = NSMutableString(string: doc.text)
        waiting = edits
    }

    /// Someone here changed the text.
    mutating func edited(_ op: TextOp) { waiting.append(op) }

    /// The change to send now over the connection `source`, if none is on its way.
    mutating func next(from source: String) -> TextOp? {
        guard sent == nil, !waiting.isEmpty else { return nil }
        sent = waiting
        waiting = TextOp()
        sources = [source]
        return sent
    }

    /// A new connection, `source`: what to send again, as its answer was never heard, with the names it went out under.
    mutating func again(from source: String) -> (op: TextOp, before: [String])? {
        guard let sent else { return nil }
        defer { sources.append(source) }
        return (sent, sources)
    }

    /// The server made the change numbered `v`: `op`, by `source`; nil for one of ours. Answers with what it
    /// changes in the text here.
    mutating func made(_ v: Int, _ op: TextOp?, by source: String?) throws -> TextOp {
        guard v >= version else { return TextOp() }                         // known already
        guard v == version else { throw Trouble.lost }
        if op == nil || source.map(sources.contains) == true {
            guard let sent, sent.fits(server) else { throw Trouble.lost }
            sent.apply(to: server)
            self.sent = nil
            version += 1
            return TextOp()
        }
        guard let op, op.fits(server) else { throw Trouble.lost }
        version += 1
        return fit(op)
    }

    /// The server's text is now `doc`, and what happened in between isn't known: take the difference for one
    /// change by someone else. Answers with what it changes in the text here.
    mutating func jumped(to doc: OverleafDoc) -> TextOp {
        var theirs = Self.difference(server as String, doc.text)
        // `sent` may be in it. It is if the text there is closer to one with it.
        if let sent, let withSent {
            let rest = Self.difference(withSent, doc.text)
            if rest.size < theirs.size {
                sent.apply(to: server)
                self.sent = nil
                theirs = rest
            }
        }
        version = doc.version
        return fit(theirs)
    }

    /// Where a place in the server's text, by line and column from 0, is in the text here.
    func place(row: Int, column: Int) -> Int {
        // Line by line through copies of its characters: asking for each by itself is slow in a long text.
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
        let place = min(start + max(column, 0), end)
        return waiting.moved(sent?.moved(place) ?? place)
    }

    private mutating func fit(_ theirs: TextOp) -> TextOp {
        var op = theirs
        op.apply(to: server)
        if let mine = sent { (sent, op) = TextOp.transform(mine, op) }
        (waiting, op) = TextOp.transform(waiting, op)
        return op
    }

    private static func difference(_ a: String, _ b: String) -> TextOp {
        TextOp(LineEdit.byWord(a, b), in: Array(a.utf16))
    }

    /// The server's text once it has made `sent`.
    var withSent: String? {
        guard let sent else { return nil }
        let s = server.mutableCopy() as! NSMutableString
        sent.apply(to: s)
        return s as String
    }
}

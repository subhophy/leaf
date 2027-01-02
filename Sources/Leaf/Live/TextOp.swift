import Foundation

/// A change to a text on Overleaf, in one of the two forms its documents have: `TextOp` or `HistoryOp`.
protocol LiveOp: Equatable {
    init()
    var isEmpty: Bool { get }
    /// Whether it puts a comment on the text: no change to the text itself can be done after it in one.
    var isComment: Bool { get }
    /// How much of the text it is about.
    var size: Int { get }
    /// As it is sent.
    var json: [Any] { get }
    /// The changes in an update received; nil if it isn't of this form.
    static func read(_ json: Any?) -> [Self]?
    /// Do `next` after this.
    mutating func append(_ next: Self)
    /// T(mine, theirs), for changes to the same text: mine to do after theirs, and theirs to do after mine.
    /// Of two insertions at one place `mine` comes first: the server takes an arriving change for `mine`
    /// against those it has made already, so on this side too `mine` is what it hasn't made yet.
    static func transform(_ mine: Self, _ theirs: Self) -> (mine: Self, theirs: Self)
    /// Where a caret at `place` is afterwards. An insertion right there comes after it, unless `pushed`.
    func moved(_ place: Int, pushed: Bool) -> Int
}

/// A change to a text as Overleaf's server knows it: insertions and deletions at UTF-16 offsets, each on
/// the text the ones before it leave. A comment put on a piece of the text counts as a change too, to nothing.
///
/// This is ShareJS's "text" type, which Overleaf runs. Two people's changes to the same text, a and b,
/// are fitted round each other by T(a, b) = (a′, b′) such that a then b′ gives the same text as b then a′.
/// The server and every editor work T out for themselves, so all must agree to the letter: which of two
/// insertions at one place comes first, and what becomes of an insertion inside a deletion. So
/// `transform` follows ShareJS step by step (Ellis and Gibbs, SIGMOD 1989, is where T comes from).
struct TextOp: LiveOp {
    struct Part: Equatable {
        enum Kind: Equatable {
            case insert, delete
            /// Puts the comment with this id on the text.
            case comment(String)
        }
        var at: Int
        var text: [UInt16]
        var kind: Kind
        /// It takes back an earlier change, which with Track Changes on isn't a new one to track (see `TrackedRanges`).
        var undoes = false
        var inserts: Bool { kind == .insert }
        var isComment: Bool { if case .comment = kind { true } else { false } }
        var end: Int { at + text.count }

        init(at: Int, text: [UInt16], kind: Kind, undoes: Bool = false) {
            self.at = at; self.text = text; self.kind = kind; self.undoes = undoes
        }
        init(at: Int, text: [UInt16], inserts: Bool) { self.init(at: at, text: text, kind: inserts ? .insert : .delete) }
    }

    private(set) var parts: [Part] = []
    var isEmpty: Bool { parts.isEmpty }
    var isComment: Bool { parts.contains(where: \.isComment) }
    /// Whether it puts text back (see `Part.undoes`).
    var restores: Bool { parts.contains { $0.undoes && $0.inserts } }

    init() {}

    /// The replacement of `old`, at `place`, by `new`.
    init(at place: Int, old: String, new: String, undoes: Bool = false) {
        append(Part(at: place, text: Array(old.utf16), kind: .delete, undoes: undoes))
        append(Part(at: place, text: Array(new.utf16), kind: .insert, undoes: undoes))
    }

    /// The comment `id` put on `text`, at `place`.
    init(comment id: String, on text: String, at place: Int) { parts = [Part(at: place, text: Array(text.utf16), kind: .comment(id))] }

    /// What it does to the text alone.
    var withoutComments: TextOp { TextOp(parts.filter { !$0.isComment }[...]) }

    /// The same, told as taking something back, or not.
    func undoing(_ undoes: Bool) -> TextOp {
        var op = self
        for i in op.parts.indices { op.parts[i].undoes = undoes }
        return op
    }

    /// `edits` of the text `old`, first to last.
    init(_ edits: [LineEdit], in old: [UInt16]) {
        var shift = 0
        for e in edits {
            let place = e.old.lowerBound + shift, new = Array(e.new.utf16)
            append(Part(at: place, text: Array(old[e.old]), inserts: false))
            append(Part(at: place, text: new, inserts: true))
            shift += new.count - e.old.count
        }
    }

    /// How many units it inserts and deletes.
    var size: Int { parts.reduce(0) { $0 + $1.text.count } }

    // MARK: As Overleaf sends it

    /// From components {i or d: text, p: offset}; nil for anything else, such as the other document form's.
    /// As they came, not joined: the ids of tracked changes depend on it (`TrackedRanges`).
    init?(json: Any?) {
        guard let list = json as? [[String: Any]] else { return nil }
        for c in list {
            guard let at = c["p"] as? Int, at >= 0 else { return nil }
            let undoes = c["u"] as? Bool == true
            if let text = c["i"] as? String { parts.append(Part(at: at, text: Array(text.utf16), kind: .insert, undoes: undoes)) }
            else if let text = c["d"] as? String { parts.append(Part(at: at, text: Array(text.utf16), kind: .delete, undoes: undoes)) }
            else if let text = c["c"] as? String, let id = c["t"] as? String { parts.append(Part(at: at, text: Array(text.utf16), kind: .comment(id))) }
            else { return nil }
        }
    }

    static func read(_ json: Any?) -> [TextOp]? { TextOp(json: json).map { [$0] } }

    var json: [Any] {
        parts.map { p in
            let text = String(decoding: p.text, as: UTF16.self)
            switch p.kind {
            case .insert: return p.undoes ? ["i": text, "p": p.at, "u": true] : ["i": text, "p": p.at]
            case .delete: return p.undoes ? ["d": text, "p": p.at, "u": true] : ["d": text, "p": p.at]
            case .comment(let id): return ["c": text, "p": p.at, "t": id]
            }
        }
    }

    // MARK: Making it

    /// Do `next` after this.
    mutating func append(_ next: TextOp) { for p in next.parts { append(p) } }

    /// One part more, joined to the last one where they touch (as ShareJS joins them).
    private mutating func append(_ p: Part) {
        guard !p.text.isEmpty || p.isComment else { return }
        if let last = parts.last, last.kind == p.kind, !p.isComment, !last.undoes, !p.undoes {
            if p.inserts, last.at <= p.at, p.at <= last.end {
                parts[parts.count - 1].text.insert(contentsOf: p.text, at: p.at - last.at)
                return
            }
            if !p.inserts, p.at <= last.at, last.at <= p.end {
                parts[parts.count - 1] = Part(at: p.at, text: p.text[..<(last.at - p.at)] + last.text + p.text[(last.at - p.at)...], inserts: false)
                return
            }
        }
        parts.append(p)
    }

    /// The change that takes this one back.
    var inverse: TextOp {
        var op = TextOp()
        op.parts = parts.reversed().filter { !$0.isComment }.map { Part(at: $0.at, text: $0.text, inserts: !$0.inserts) }
        return op
    }

    /// The inverse, for Undo. What a replacement took out goes in right behind what it put there, before that is
    /// deleted: so it lands between what others have since written before and after it.
    var undoing: TextOp {
        var op = inverse
        for i in op.parts.indices.dropLast() {
            let a = op.parts[i], b = op.parts[i + 1]
            let (new, old) = a.inserts ? (a, b) : (b, a)
            guard new.inserts, !old.inserts, b.at == (a.inserts ? a.end : a.at) else { continue }
            op.parts[i] = Part(at: a.at + old.text.count, text: new.text, inserts: true)
            op.parts[i + 1] = Part(at: a.at, text: old.text, inserts: false)
        }
        return op
    }

    /// Whether each deletion finds in `text` what it deletes, each comment what it is on, and nothing reaches past the end.
    func fits(_ text: NSString) -> Bool {
        let copy = parts.count > 1 ? NSMutableString(string: text as String) : nil          // later parts are on what earlier ones leave
        for p in parts {
            let now = copy ?? text
            guard p.at >= 0, (p.inserts ? p.at : p.end) <= now.length,
                  p.inserts || now.substring(with: NSRange(p.at..<p.end)).utf16.elementsEqual(p.text) else { return false }
            if let copy { p.make(in: copy) }
        }
        return true
    }

    func apply(to text: NSMutableString) { for p in parts { p.make(in: text) } }

    /// Where a caret at `place` is afterwards. An insertion right there comes after it, unless `pushed`.
    func moved(_ place: Int, pushed: Bool = false) -> Int { parts.reduce(place) { $1.moved($0, pushed: pushed) } }

    // MARK: Fitting two changes round each other

    static func transform(_ mine: TextOp, _ theirs: TextOp) -> (mine: TextOp, theirs: TextOp) {
        let (a, b) = transform(mine.parts[...], theirs.parts)
        return (a, b)
    }

    private static func transform(_ left: ArraySlice<Part>, _ right: [Part]) -> (TextOp, TextOp) {
        var left = left, newRight = TextOp()
        for part in right {
            var newLeft = TextOp(), r: Part? = part, rest = left
            while let now = r, let l = rest.popFirst() {
                fit(l, round: now, first: true, into: &newLeft)
                var next = TextOp()
                fit(now, round: l, first: false, into: &next)
                if next.parts.count == 1 { r = next.parts[0]; continue }
                // Gone, or in two pieces, each to go past the rest.
                let (l2, r2) = next.isEmpty ? (TextOp(rest), TextOp()) : transform(rest, next.parts)
                newLeft.append(l2)
                newRight.append(r2)
                r = nil
            }
            if let r { newRight.append(r) }
            left = newLeft.parts[...]
        }
        return (TextOp(left), newRight)
    }

    fileprivate init(_ parts: ArraySlice<Part>) { self.parts = Array(parts) }

    /// `p` as it is to be done after `other`; `first`: it goes before an insertion at the same place.
    private static func fit(_ p: Part, round other: Part, first: Bool, into op: inout TextOp) {
        func add(_ at: Int, _ text: some Collection<UInt16>) { op.append(Part(at: at, text: Array(text), kind: p.kind, undoes: p.undoes)) }
        if other.isComment { return op.append(p) }
        if p.inserts { return add(other.moved(p.at, pushed: !first), p.text) }
        if other.inserts {
            let before = max(0, min(other.at - p.at, p.text.count))
            if p.isComment {                                // what is inserted within it belongs to it
                let isWithin = p.at < other.at && other.at < p.end
                var text = p.text
                if isWithin { text.insert(contentsOf: other.text, at: before) }
                return add(isWithin ? p.at : other.moved(p.at, pushed: true), text)
            }
            add(p.at, p.text[..<before])             // what is inserted within the deletion stays
            add(p.at + other.text.count, p.text[before...])
        } else {                                            // what both delete is gone already
            let from = max(0, min(other.at - p.at, p.text.count)), to = max(0, min(other.end - p.at, p.text.count))
            add(other.moved(p.at, pushed: false), p.text[..<from] + p.text[to...])
        }
    }
}

extension TextOp.Part {
    var range: NSRange { NSRange(location: at, length: inserts ? 0 : text.count) }
    var new: String { inserts ? String(decoding: text, as: UTF16.self) : "" }

    fileprivate func make(in s: NSMutableString) { if !isComment { s.replaceCharacters(in: range, with: new) } }

    fileprivate func moved(_ place: Int, pushed: Bool) -> Int {
        if isComment { return place }
        if inserts { return at < place || (at == place && pushed) ? place + text.count : place }
        return place <= at ? place : place <= end ? at : place - text.count
    }
}

extension NSRange {
    /// Where this piece of a text is after a change. What is inserted at either end doesn't belong to it.
    func moved(by op: TextOp) -> NSRange {
        let from = op.moved(location, pushed: true)
        return NSRange(location: from, length: max(0, op.moved(NSMaxRange(self)) - from))
    }
}

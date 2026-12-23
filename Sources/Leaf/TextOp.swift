import Foundation

/// A change to a text on Overleaf, in one of the two forms its documents have: `TextOp` or `HistoryOp`.
protocol LiveOp: Equatable {
    init()
    var isEmpty: Bool { get }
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
/// the text the ones before it leave.
///
/// This is ShareJS's "text" type, which Overleaf runs. Two people's changes to the same text, a and b,
/// are fitted round each other by T(a, b) = (a′, b′) such that a then b′ gives the same text as b then a′.
/// The server and every editor work T out for themselves, so all must agree to the letter: which of two
/// insertions at one place comes first, and what becomes of an insertion inside a deletion. So
/// `transform` follows ShareJS step by step (Ellis and Gibbs, SIGMOD 1989, is where T comes from).
struct TextOp: LiveOp {
    struct Part: Equatable {
        var at: Int
        var text: [UInt16]
        var inserts: Bool
        var end: Int { at + text.count }
    }

    private(set) var parts: [Part] = []
    var isEmpty: Bool { parts.isEmpty }

    init() {}

    /// The replacement of `old`, at `place`, by `new`.
    init(at place: Int, old: String, new: String) {
        append(Part(at: place, text: Array(old.utf16), inserts: false))
        append(Part(at: place, text: Array(new.utf16), inserts: true))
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
    /// Comments ({c, p, t}) don't change the text and are left out.
    init?(json: Any?) {
        guard let list = json as? [[String: Any]] else { return nil }
        for c in list {
            guard let at = c["p"] as? Int, at >= 0 else { return nil }
            if let text = c["i"] as? String { append(Part(at: at, text: Array(text.utf16), inserts: true)) }
            else if let text = c["d"] as? String { append(Part(at: at, text: Array(text.utf16), inserts: false)) }
            else if c["c"] == nil { return nil }
        }
    }

    static func read(_ json: Any?) -> [TextOp]? { TextOp(json: json).map { [$0] } }

    var json: [Any] {
        parts.map { [$0.inserts ? "i" : "d": String(decoding: $0.text, as: UTF16.self), "p": $0.at] }
    }

    // MARK: Making it

    /// Do `next` after this.
    mutating func append(_ next: TextOp) { for p in next.parts { append(p) } }

    /// One part more, joined to the last one where they touch (as ShareJS joins them).
    private mutating func append(_ p: Part) {
        guard !p.text.isEmpty else { return }
        if let last = parts.last, last.inserts == p.inserts {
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
        op.parts = parts.reversed().map { Part(at: $0.at, text: $0.text, inserts: !$0.inserts) }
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

    /// Whether each deletion finds in `text` what it deletes, and nothing reaches past the end.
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

    private init(_ parts: ArraySlice<Part>) { self.parts = Array(parts) }

    /// `p` as it is to be done after `other`; `first`: it goes before an insertion at the same place.
    private static func fit(_ p: Part, round other: Part, first: Bool, into op: inout TextOp) {
        if p.inserts { return op.append(Part(at: other.moved(p.at, pushed: !first), text: p.text, inserts: true)) }
        if other.inserts {                                  // what is inserted within the deletion stays
            let before = max(0, min(other.at - p.at, p.text.count))
            op.append(Part(at: p.at, text: Array(p.text[..<before]), inserts: false))
            op.append(Part(at: p.at + other.text.count, text: Array(p.text[before...]), inserts: false))
        } else {                                            // what both delete is gone already
            let from = max(0, min(other.at - p.at, p.text.count)), to = max(0, min(other.end - p.at, p.text.count))
            op.append(Part(at: other.moved(p.at, pushed: false), text: Array(p.text[..<from] + p.text[to...]), inserts: false))
        }
    }
}

extension TextOp.Part {
    var range: NSRange { NSRange(location: at, length: inserts ? 0 : text.count) }
    var new: String { inserts ? String(decoding: text, as: UTF16.self) : "" }

    fileprivate func make(in s: NSMutableString) { s.replaceCharacters(in: range, with: new) }

    fileprivate func moved(_ place: Int, pushed: Bool) -> Int {
        if inserts { return at < place || (at == place && pushed) ? place + text.count : place }
        return place <= at ? place : place <= end ? at : place - text.count
    }
}

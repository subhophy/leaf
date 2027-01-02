import Foundation

/// What a text's tracked changes and comments are, at their places in it.
struct Review: Equatable {
    /// Text put in, which is there, or text taken out, which isn't: `at` is where it was.
    struct Change: Equatable, Identifiable {
        var id: String
        var at: Int
        var text: [UInt16]
        let inserts: Bool
        var user: String
        var date: Date?

        var range: NSRange { NSRange(location: at, length: inserts ? text.count : 0) }
        var words: String { String(decoding: text, as: UTF16.self) }
        fileprivate var end: Int { at + text.count }
    }

    /// The text a comment is on; `thread` is the discussion about it (`CommentThread`).
    struct Comment: Equatable {
        let thread: String
        var range: NSRange
    }

    var changes: [Change] = [], comments: [Comment] = []
    var isEmpty: Bool { changes.isEmpty && comments.isEmpty }
}

extension TextOp {
    /// Rejects tracked changes, given in the order of their places: what was put in goes, what was taken out is back.
    init(rejecting changes: [Review.Change]) {
        self.init()
        for c in changes.reversed() { append(TextOp(at: c.at, old: c.inserts ? c.words : "", new: c.inserts ? "" : c.words, undoes: true)) }
    }
}

/// Who makes a change, and the start of the ids that the changes tracked for it get.
struct Signature: Equatable {
    let seed: String, user: String
    var date = Date()

    /// An id of the kind Overleaf gives: eight hexadecimal digits of the time, ten random.
    static func seed() -> String {
        String(format: "%08x%06x%04x", Int(Date().timeIntervalSince1970), Int.random(in: 0..<1 << 24), Int.random(in: 0..<1 << 15))
    }

    /// An id for a new comment.
    static func id() -> String { seed() + "000001" }
}

/// Tracked changes and comments of a document of Overleaf's older form, which keeps them beside the text.
///
/// Every change to the text moves them, joins or splits them, and with Track Changes on becomes one itself. The
/// server and every editor work that out for themselves, so as with `TextOp` all must agree, down to the ids:
/// this follows Overleaf's `RangesTracker` step by step. With Track Changes on
///   • text put in where text was taken out goes before that;
///   • taking out text that was put in just takes it out, and leaves no mark;
///   • taking out the text round something taken out makes that one change;
///   • two people's insertions stay apart.
struct TrackedRanges: Equatable {
    private(set) var review = Review()
    /// An id here was made up, and the server will have made up another: what it has must be read again.
    private(set) var isUnsure = false

    private typealias Change = Review.Change

    init() {}

    /// As the server sends them: {changes: [{id, op, metadata: {user_id, ts}}], comments: [{id, op: {c, p, t}}]}, with
    /// the text in UTF-8 bytes if `isEncoded` (`OverleafDoc.decodeSocketLine`).
    init(json: Any?, isEncoded: Bool) {
        guard let json = json as? [String: Any] else { return }
        func text(_ s: String) -> [UInt16] { Array((isEncoded ? OverleafDoc.decodeSocketLine(s) : s).utf16) }
        for c in json["changes"] as? [[String: Any]] ?? [] {
            guard let id = c["id"] as? String, let op = c["op"] as? [String: Any], let at = op["p"] as? Int,
                  let words = (op["i"] ?? op["d"]) as? String else { continue }
            let by = c["metadata"] as? [String: Any]
            review.changes.append(Change(id: id, at: at, text: text(words), inserts: op["i"] != nil,
                                         user: by?["user_id"] as? String ?? "", date: OverleafDate.read(by?["ts"])))
        }
        for c in json["comments"] as? [[String: Any]] ?? [] {
            guard let op = c["op"] as? [String: Any], let at = op["p"] as? Int, let words = op["c"] as? String,
                  let id = (op["t"] ?? c["id"]) as? String else { continue }
            review.comments.append(.init(thread: id, range: NSRange(location: at, length: text(words).count)))
        }
    }

    mutating func remove(changes ids: Set<String>) { review.changes.removeAll { ids.contains($0.id) } }

    /// Follow `op`. `tracked`: for whom, if it is tracked.
    mutating func make(_ op: TextOp, tracked: Signature?) {
        var ids = Ids(seed: tracked?.seed)
        for part in op.parts {
            switch part.kind {
            case .insert:
                insert(part, tracked, &ids)
                for i in review.comments.indices {
                    let r = review.comments[i].range
                    if part.at <= r.location { review.comments[i].range.location += part.text.count }
                    else if part.at < NSMaxRange(r) { review.comments[i].range.length += part.text.count }
                }
            case .delete:
                delete(part, tracked, &ids)
                for i in review.comments.indices {
                    let r = review.comments[i].range
                    func place(_ at: Int) -> Int { at <= part.at ? at : max(part.at, at - part.text.count) }
                    review.comments[i].range = NSRange(place(r.location)..<place(NSMaxRange(r)))
                }
            case .comment(let id):
                let range = NSRange(location: part.at, length: part.text.count)
                if let i = review.comments.firstIndex(where: { $0.thread == id }) { review.comments[i].range = range }
                else { review.comments.append(.init(thread: id, range: range)) }
            }
        }
        if ids.isMadeUp { isUnsure = true }
    }

    private struct Ids {
        let seed: String?
        private var count = 0
        var isMadeUp: Bool { seed == nil && count > 0 }
        init(seed: String?) { self.seed = seed }
        mutating func next() -> String {
            count += 1
            return (seed ?? Signature.seed()) + String(format: "%06x", count)
        }
    }

    private mutating func insert(_ part: TextOp.Part, _ tracked: Signature?, _ ids: inout Ids) {
        let n = part.text.count, changes = review.changes
        var merged = false, gone: Set<String> = [], split: [Change] = [], passed: [Int] = []
        for i in changes.indices {
            let c = changes[i]
            if !c.inserts {
                if part.at < c.at { review.changes[i].at += n; continue }
                guard part.at == c.at else { continue }
                if !merged, part.undoes, c.text.starts(with: part.text) {      // it is put back
                    review.changes[i].text.removeFirst(n)
                    review.changes[i].at += n
                    if review.changes[i].text.isEmpty { gone.insert(c.id) }
                    merged = true
                    for j in passed { review.changes[j].at -= n }              // those before it stay before it
                } else {
                    review.changes[i].at += n
                    if !merged { passed.append(i) }
                }
                continue
            }
            let next = i + 1 < changes.count ? review.changes[i + 1] : nil
            let isPuttingBack = part.undoes && next.map { !$0.inserts && part.at == c.end && $0.at == part.at && $0.text.starts(with: part.text) } == true
            let isPastDeletion = i > 0 && !review.changes[i - 1].inserts && review.changes[i - 1].at == part.at + n
            if let tracked, c.at <= part.at, part.at <= c.end, !isPastDeletion, !merged, !isPuttingBack, tracked.user == c.user {
                review.changes[i].text.insert(contentsOf: part.text, at: part.at - c.at)
                review.changes[i].date = [c.date, tracked.date].compactMap { $0 }.min()
                merged = true
            } else if part.at <= c.at {
                review.changes[i].at += n
            } else if tracked?.user != c.user, part.at < c.end {               // someone else's, within it
                let before = part.at - c.at
                review.changes[i].text = Array(c.text[..<before])
                split.append(Change(id: "", at: part.at + n, text: Array(c.text[before...]), inserts: true, user: c.user, date: c.date))
            }
        }
        if let tracked, !merged { add(Change(id: "", at: part.at, text: part.text, inserts: true, user: tracked.user, date: tracked.date), &ids) }
        for c in split { add(c, &ids) }
        review.changes.removeAll { gone.contains($0.id) }
    }

    private mutating func delete(_ part: TextOp.Part, _ tracked: Signature?, _ ids: inout Ids) {
        let n = part.text.count, end = part.end
        var gone: [Change] = []
        /// What the deletion is once changes are taken into account: text put in goes from it, text taken out comes to it.
        var less: [(at: Int, count: Int)] = [], more: [(at: Int, text: [UInt16])] = []
        for i in review.changes.indices {
            let c = review.changes[i]
            if c.inserts {
                if end <= c.at { review.changes[i].at -= n; continue }
                guard part.at < c.end else { continue }
                let from = max(part.at, c.at), to = min(end, c.end)
                let rest = c.text[..<(from - c.at)] + c.text[(to - c.at)...]
                if rest.isEmpty { gone.append(c) } else {
                    review.changes[i].text = Array(rest)
                    review.changes[i].at = min(c.at, part.at)
                }
                if to > from { less.append((from - part.at, to - from)) }
            } else if end < c.at || (tracked == nil && end == c.at) {
                review.changes[i].at -= n
            } else if part.at <= c.at {
                if tracked != nil { more.append((c.at - part.at, c.text)); gone.append(c) } else { review.changes[i].at = part.at }
            }
        }
        var text = part.text
        // From the last to the first; at one place what goes before what comes, and of several that come the first first.
        let steps = less.map { ($0.at, $0.count, [UInt16]()) } + more.map { ($0.at, 0, $0.text) }
        for (at, count, new) in steps.enumerated().sorted(by: { a, b in
            a.element.0 != b.element.0 ? a.element.0 > b.element.0 : (a.element.1 > 0) != (b.element.1 > 0) ? a.element.1 > 0 : a.offset < b.offset
        }).map(\.element) { text.replaceSubrange(at..<(at + count), with: new) }

        for c in gone {
            if let tracked, !text.isEmpty, !c.inserts, part.at <= c.at, c.at <= part.at + text.count,
               let i = review.changes.firstIndex(where: { $0.id == c.id }) {
                review.changes[i] = Change(id: c.id, at: part.at, text: text, inserts: false, user: tracked.user, date: tracked.date)
                text = []
            } else {
                review.changes.removeAll { $0.id == c.id }
            }
        }
        if let tracked, !text.isEmpty {
            add(Change(id: "", at: part.at, text: text, inserts: false, user: tracked.user, date: tracked.date), &ids)
        } else { joinNeighbours() }
    }

    private mutating func add(_ change: Change, _ ids: inout Ids) {
        var change = change
        change.id = ids.next()
        review.changes.append(change)
        review.changes = review.changes.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            return x.at != y.at ? x.at < y.at : x.inserts != y.inserts ? y.inserts : a.offset < b.offset
        }.map(\.element)
    }

    /// What was between two changes of one kind is gone: they are one.
    private mutating func joinNeighbours() {
        var joined: [Change] = [], last: Int?
        for c in review.changes {
            if let i = last, case let l = joined[i], l.inserts, c.inserts {
                // (One that isn't joined, like Overleaf's, leaves the next to be compared with the same one before.)
                guard l.end == c.at, l.user == c.user else { joined.append(c); continue }
                joined[i].text += c.text
                joined[i].date = [l.date, c.date].compactMap { $0 }.min()
            } else if let i = last, !joined[i].inserts, !c.inserts, joined[i].at == c.at {
                joined[i].text += c.text
            } else {
                joined.append(c)
                last = joined.count - 1
            }
        }
        review.changes = joined
    }
}

/// A time as Overleaf gives it: milliseconds, or text of ISO 8601.
enum OverleafDate {
    static func read(_ json: Any?) -> Date? {
        if let ms = json as? Double { return Date(timeIntervalSince1970: ms / 1000) }
        guard let text = json as? String else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

import Foundation

/// A change to a document of Overleaf's newer form ("history-ot"): one walk through the whole text, that keeps,
/// inserts and removes. What it keeps or inserts it may mark as a tracked change; a tracked deletion so only marks.
///
/// `transform` and `append` follow Overleaf's own code step by step (TextOperation in overleaf-editor-core), as
/// `TextOp` does for the older form.
struct HistoryOp: LiveOp {
    /// Whose tracked change it is, and since when.
    struct Mark: Equatable {
        enum Kind: String { case insert, delete, none }           // none: takes a mark off
        let kind: Kind
        var user = "", time = ""

        init(_ kind: Kind, by user: String = "") { self.kind = kind; self.user = user; time = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Date()) }

        init?(json: Any?) {
            guard let json = json as? [String: Any], let kind = (json["type"] as? String).flatMap(Kind.init) else { return nil }
            self.kind = kind
            user = json["userId"] as? String ?? ""
            time = json["ts"] as? String ?? ""
        }

        var json: [String: String] { kind == .none ? ["type": "none"] : ["type": kind.rawValue, "userId": user, "ts": time] }

        static func == (a: Mark, b: Mark) -> Bool { a.kind == b.kind && a.user == b.user }
    }

    enum Step: Equatable {
        case keep(Int, Mark?)
        /// `comments`: the ones the text belongs to.
        case put([UInt16], Mark?, comments: [String])
        case drop(Int)
    }

    /// A comment put on ranges of the text; nil: taken off it. Such a change has no steps.
    struct Comment: Equatable {
        let id: String
        var ranges: [Range<Int>]?

        /// The same once the text has changed by `op`: what is put within a range splits it, unless it came with this comment.
        func after(_ op: HistoryOp) -> Comment {
            guard var ranges else { return self }
            var at = 0
            for step in op.steps {
                switch step {
                case .keep(let n, _): at += n
                case .put(let text, _, let comments):
                    let n = text.count, belongs = comments.contains(id), touches = { (r: Range<Int>) in belongs && r.lowerBound <= at && at <= r.upperBound }
                    let isApart = belongs && !ranges.contains(where: touches)
                    ranges = ranges.flatMap { r -> [Range<Int>] in
                        if touches(r) { return [r.lowerBound..<(r.upperBound + n)] }
                        if at <= r.lowerBound { return [(r.lowerBound + n)..<(r.upperBound + n)] }
                        return at < r.upperBound ? [r.lowerBound..<at, (at + n)..<(r.upperBound + n)] : [r]
                    }
                    if isApart { ranges.append(at..<(at + n)) }
                    at += n
                case .drop(let n):
                    func place(_ p: Int) -> Int { p <= at ? p : max(at, p - n) }
                    ranges = ranges.map { place($0.lowerBound)..<place($0.upperBound) }
                }
            }
            let joined = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: [Range<Int>]()) { all, r in
                if let last = all.last, last.upperBound >= r.lowerBound { all[all.count - 1] = last.lowerBound..<r.upperBound } else { all.append(r) }
            }
            return Comment(id: id, ranges: joined)
        }
    }

    private(set) var steps: [Step] = []
    private(set) var comment: Comment?

    init() {}
    init(_ comment: Comment) { self.comment = comment }

    var isComment: Bool { comment != nil }
    var isEmpty: Bool {
        comment == nil && steps.allSatisfy { if case .keep(_, nil) = $0 { true } else { false } }
    }

    /// The length of the texts it can be done to; nil: of any.
    var length: Int? {
        steps.isEmpty ? nil : steps.reduce(0) { sum, s in
            switch s { case .keep(let n, _), .drop(let n): sum + n; case .put: sum }
        }
    }

    /// How many units it inserts, removes and marks.
    var size: Int {
        steps.reduce(0) { sum, s in
            switch s { case .keep(_, nil): sum; case .keep(let n, _), .drop(let n): sum + n; case .put(let text, _, _): sum + text.count }
        }
    }

    // MARK: As Overleaf sends it

    /// The changes in one update; nil if one is of a kind not known here.
    static func read(_ json: Any?) -> [HistoryOp]? {
        guard let list = json as? [[String: Any]] else { return nil }
        let ops = list.map { HistoryOp(json: $0) }
        return ops.contains { $0 == nil } ? nil : ops.compactMap { $0 }
    }

    private init?(json: [String: Any]) {
        if let list = json["textOperation"] as? [Any] {
            for s in list {
                if let n = s as? Int { if n < 0 { drop(-n) } else { keep(n) } }
                else if let text = s as? String { put(Array(text.utf16)) }
                else if let s = s as? [String: Any], let text = s["i"] as? String {
                    put(Array(text.utf16), Mark(json: s["tracking"]), comments: s["commentIds"] as? [String] ?? [])
                } else if let s = s as? [String: Any], let n = s["r"] as? Int { keep(n, Mark(json: s["tracking"])) }
                else { return nil }
            }
        } else if let id = json["commentId"] as? String {
            guard let ranges = json["ranges"] as? [[String: Any]] else { return }                 // it was settled, or reopened
            comment = Comment(id: id, ranges: ranges.compactMap(HistoryText.range))
        } else if let id = json["deleteComment"] as? String {
            comment = Comment(id: id, ranges: nil)
        } else if json["noOp"] == nil { return nil }
    }

    var json: [Any] {
        if let comment {
            guard let ranges = comment.ranges else { return [["deleteComment": comment.id]] }
            return [["commentId": comment.id, "ranges": ranges.map { ["pos": $0.lowerBound, "length": $0.count] }] as [String: Any]]
        }
        return [["textOperation": steps.map { s -> Any in
            switch s {
            case .keep(let n, nil): return n
            case .keep(let n, let mark?): return ["r": n, "tracking": mark.json] as [String: Any]
            case .drop(let n): return -n
            case .put(let text, let mark, let comments):
                let text = String(decoding: text, as: UTF16.self)
                if mark == nil, comments.isEmpty { return text }
                var put: [String: Any] = ["i": text]
                if let mark { put["tracking"] = mark.json }
                if !comments.isEmpty { put["commentIds"] = comments }
                return put
            }
        }]]
    }

    // MARK: Making it

    mutating func keep(_ n: Int, _ mark: Mark? = nil) {
        guard n > 0 else { return }
        if case .keep(let last, mark)? = steps.last { steps[steps.count - 1] = .keep(last + n, mark) } else { steps.append(.keep(n, mark)) }
    }

    mutating func drop(_ n: Int) {
        guard n > 0 else { return }
        if case .drop(let last)? = steps.last { steps[steps.count - 1] = .drop(last + n) } else { steps.append(.drop(n)) }
    }

    /// An insertion where something is removed always goes before that.
    mutating func put(_ text: [UInt16], _ mark: Mark? = nil, comments: [String] = []) {
        guard !text.isEmpty else { return }
        var at = steps.count
        if case .drop? = steps.last { at -= 1 }
        if at > 0, case .put(let last, mark, comments) = steps[at - 1] { steps[at - 1] = .put(last + text, mark, comments: comments) }
        else { steps.insert(.put(text, mark, comments: comments), at: at) }
    }

    /// Steps taken from the front, whole or in part.
    private struct Reader {
        private var rest: ArraySlice<Step>
        init(_ op: HistoryOp) { rest = op.steps[...] }
        var next: Step? { rest.first }
        /// How much of the text before it the next step covers, or, of what an insertion puts there.
        var count: Int { switch next { case .keep(let n, _)?, .drop(let n)?: n; case .put(let text, _, _)?: text.count; case nil: 0 } }

        mutating func skip(_ n: Int) {
            guard let step = rest.popFirst() else { return }
            switch step {
            case .keep(let all, let mark): if all > n { rest = [.keep(all - n, mark)] + rest }
            case .drop(let all): if all > n { rest = [.drop(all - n)] + rest }
            case .put(let text, let mark, let comments): if text.count > n { rest = [.put(Array(text[n...]), mark, comments: comments)] + rest }
            }
        }
    }

    /// Do `next` after this. Neither is about a comment.
    mutating func append(_ next: HistoryOp) {
        if next.steps.isEmpty { return }
        if steps.isEmpty { self = next; return }
        var op = HistoryOp(), a = Reader(self), b = Reader(next)
        while a.next != nil || b.next != nil {
            if case .drop(let n)? = a.next { op.drop(n); a.skip(n); continue }
            if case .put(let text, let mark, let comments)? = b.next { op.put(text, mark, comments: comments); b.skip(text.count); continue }
            let n = min(a.count, b.count)
            guard n > 0 else { return assertionFailure("changes that don't follow each other") }
            switch (a.next!, b.next!) {
            case (.keep(_, let first), .keep(_, let then)): op.keep(n, then ?? first)
            case (.keep, .drop): op.drop(n)
            case (.put(let text, let first, let comments), .keep(_, let then)):
                op.put(Array(text[..<n]), then == nil ? first : then!.kind == .none ? nil : then, comments: comments)
            default: break                                        // put, then dropped
            }
            a.skip(n)
            b.skip(n)
        }
        self = op
    }

    static func transform(_ mine: HistoryOp, _ theirs: HistoryOp) -> (mine: HistoryOp, theirs: HistoryOp) {
        switch (mine.comment, theirs.comment) {
        case (let a?, let b?) where a.id == b.id:                     // taking it off wins, then what comes later
            return (a.ranges == nil && b.ranges != nil ? mine : HistoryOp(), a.ranges == nil ? HistoryOp() : theirs)
        case (_?, _?): return (mine, theirs)
        case (let a?, nil): return (HistoryOp(a.after(theirs)), theirs)
        case (nil, let b?): return (mine, HistoryOp(b.after(mine)))
        case (nil, nil): break
        }
        if mine.steps.isEmpty || theirs.steps.isEmpty { return (mine, theirs) }
        var a = Reader(mine), b = Reader(theirs), mine = HistoryOp(), theirs = HistoryOp()
        while a.next != nil || b.next != nil {
            if case .put(let text, let mark, let comments)? = a.next {
                mine.put(text, mark, comments: comments); theirs.keep(text.count); a.skip(text.count); continue
            }
            if case .put(let text, let mark, let comments)? = b.next {
                mine.keep(text.count); theirs.put(text, mark, comments: comments); b.skip(text.count); continue
            }
            let n = min(a.count, b.count)
            guard n > 0 else { assertionFailure("changes to different texts"); break }
            switch (a.next!, b.next!) {
            case (.keep(_, let first), .keep(_, let second)): mine.keep(n, first); theirs.keep(n, first == nil ? second : nil)
            case (.drop, .keep): mine.drop(n)
            case (.keep, .drop): theirs.drop(n)
            default: break                                        // both removed it
            }
            a.skip(n)
            b.skip(n)
        }
        return (mine, theirs)
    }

    /// Where a caret at `place` is afterwards. An insertion right there comes after it, unless `pushed`.
    func moved(_ place: Int, pushed: Bool = false) -> Int {
        var before = 0, after = 0                                 // in the text as it was, and as it will be
        for s in steps {
            switch s {
            case .keep(let n, _):
                if place < before + n || (place == before + n && !pushed) { return after + place - before }
                before += n; after += n
            case .put(let text, _, _):
                if place == before && !pushed { return after }
                after += text.count
            case .drop(let n):
                if place < before + n { return after }
                before += n
            }
        }
        return after + max(0, place - before)
    }
}

/// The text of a document of the newer form. It still holds what is deleted as a tracked change, which nobody
/// is shown, and Leaf neither: so every place in it has two offsets, in the whole text and in what is shown.
struct HistoryText: LiveServerText, LiveHere {
    typealias Op = HistoryOp

    /// A piece of the text all of one kind.
    private struct Run: Equatable {
        var length: Int
        /// Tracked as inserted, or as deleted.
        var mark: HistoryOp.Mark?
        var comments: Set<String> = []
        var isShown: Bool { mark?.kind != .delete }
    }

    private let whole: NSMutableString
    private var runs: [Run]

    /// {content, comments: [{id, ranges}], trackedChanges: [{range, tracking}]}, with UTF-16 offsets.
    init?(json: Any?) {
        guard let json = json as? [String: Any], let content = json["content"] as? String else { return nil }
        whole = NSMutableString(string: content)
        runs = whole.length > 0 ? [Run(length: whole.length)] : []
        for change in json["trackedChanges"] as? [[String: Any]] ?? [] {
            guard let range = Self.range(change["range"]), let mark = HistoryOp.Mark(json: change["tracking"]) else { continue }
            mend(range) { $0.mark = mark }
        }
        for comment in json["comments"] as? [[String: Any]] ?? [] {
            guard let id = comment["id"] as? String else { continue }
            for r in (comment["ranges"] as? [Any] ?? []).compactMap(Self.range) { mend(r) { $0.comments.insert(id) } }
        }
    }

    init?(_ doc: OverleafDoc) { guard let text = doc.history else { return nil }; self = text.copy }

    /// `whole` is shared by copies made in passing, so whoever changes one needs its own.
    var copy: HistoryText { HistoryText(whole: whole.mutableCopy() as! NSMutableString, runs: runs) }
    var here: HistoryText { copy }

    private init(whole: NSMutableString, runs: [Run]) { self.whole = whole; self.runs = runs }

    static func range(_ json: Any?) -> Range<Int>? {
        guard let json = json as? [String: Any], let at = json["pos"] as? Int, let length = json["length"] as? Int, at >= 0, length >= 0 else { return nil }
        return at..<(at + length)
    }

    /// Change the kind of a piece of the text.
    private mutating func mend(_ range: Range<Int>, _ change: (inout Run) -> Void) {
        var new: [Run] = [], at = 0
        for run in runs {
            let from = max(0, min(run.length, range.lowerBound - at)), to = max(from, min(run.length, range.upperBound - at))
            var inside = run
            change(&inside)
            for (n, kind) in [(from, run), (to - from, inside), (run.length - to, run)] { Self.add(n, kind, to: &new) }
            at += run.length
        }
        runs = new
    }

    private static func add(_ n: Int, _ kind: Run, to runs: inout [Run]) {
        guard n > 0 else { return }
        if let last = runs.last, last.mark == kind.mark, last.comments == kind.comments { runs[runs.count - 1].length += n }
        else { var run = kind; run.length = n; runs.append(run) }
    }

    var shown: NSString {
        if runs.allSatisfy(\.isShown) { return whole }
        let text = NSMutableString(string: "")
        var at = 0
        for run in runs {
            if run.isShown { text.append(whole.substring(with: NSRange(location: at, length: run.length))) }
            at += run.length
        }
        return text
    }

    /// Where the place `at` of what is shown is in the whole text: before what is hidden there, as in Overleaf's editor.
    func inWhole(_ at: Int) -> Int {
        var left = at, place = 0
        for run in runs {
            if left == 0 { break }
            if run.isShown { let n = min(left, run.length); left -= n; place += n } else { place += run.length }
        }
        return place
    }

    func inShown(_ at: Int) -> Int {
        var left = at, place = 0
        for run in runs {
            if left == 0 { break }
            let n = min(left, run.length)
            left -= n
            if run.isShown { place += n }
        }
        return place
    }

    func fits(_ ops: [HistoryOp]) -> Bool {
        var length = whole.length
        for op in ops {
            guard op.length == nil || op.length == length else { return false }
            for s in op.steps { if case .put(let text, _, _) = s { length += text.count } else if case .drop(let n) = s { length -= n } }
        }
        return true
    }

    mutating func make(_ batch: Batch) { _ = take(batch.op) }                // its marks are in the change itself

    /// Make a change. Answers with what it changes in what is shown.
    mutating func take(_ op: HistoryOp) -> TextOp {
        if let comment = op.comment {
            mend(0..<whole.length) { $0.comments.remove(comment.id) }
            for r in comment.ranges ?? [] { mend(r) { $0.comments.insert(comment.id) } }
        }
        guard !op.steps.isEmpty else { return TextOp() }
        var effect = TextOp(), old = runs[...], new: [Run] = [], at = 0, seen = 0
        func text(_ n: Int) -> String { whole.substring(with: NSRange(location: at, length: n)) }
        /// The next `n` units of the text as it was, piece by piece.
        func each(_ n: Int, _ body: (Run) -> Void) {
            var left = n
            while left > 0, var run = old.popFirst() {
                if run.length > left { var rest = run; rest.length -= left; run.length = left; old = [rest] + old }
                left -= run.length
                body(run)
            }
        }
        for step in op.steps {
            switch step {
            case .keep(let n, let mark):
                each(n) { run in
                    var now = run
                    if let mark { now.mark = mark.kind == .none ? nil : mark }
                    if run.isShown != now.isShown {
                        effect.append(TextOp(at: seen, old: run.isShown ? text(run.length) : "", new: now.isShown ? text(run.length) : ""))
                    }
                    if now.isShown { seen += run.length }
                    at += run.length
                    Self.add(run.length, now, to: &new)
                }
            case .put(let units, let mark, let comments):
                let string = String(decoding: units, as: UTF16.self)
                whole.insert(string, at: at)
                let run = Run(length: units.count, mark: mark.flatMap { $0.kind == .none ? nil : $0 }, comments: Set(comments))
                if run.isShown { effect.append(TextOp(at: seen, old: "", new: string)); seen += units.count }
                at += units.count
                Self.add(units.count, run, to: &new)
            case .drop(let n):
                each(n) { run in
                    if run.isShown { effect.append(TextOp(at: seen, old: text(run.length), new: "")) }
                    whole.deleteCharacters(in: NSRange(location: at, length: run.length))
                }
            }
        }
        for run in old { Self.add(run.length, run, to: &new) }
        runs = new
        return effect
    }

    /// Make `edit`, of what is shown, as a tracked change if `tracker` says whose. Answers with the change it is to the whole.
    mutating func edit(_ edit: TextOp, _ tracker: Tracker?) -> HistoryOp {
        var all = HistoryOp()
        for part in edit.parts {
            // A reviewer may only add to what is tracked, not take anything from it.
            var part = part
            if tracker?.isReviewer == true { part.undoes = false }
            let op = part.inserts ? restoration(part) ?? insertion(part, tracker) : deletion(part, tracker)
            _ = take(op)
            all.append(op)
        }
        return all
    }

    private func insertion(_ part: TextOp.Part, _ tracker: Tracker?) -> HistoryOp {
        let place = inWhole(part.at)
        // Within a comment, it belongs to that too.
        var at = 0, before: Set<String> = [], after: Set<String> = []
        for run in runs {
            if at < place, place <= at + run.length { before = run.comments }
            if at <= place, place < at + run.length { after = run.comments }
            at += run.length
        }
        var op = HistoryOp()
        op.keep(place)
        op.put(part.text, tracker.map { .init(.insert, by: $0.user) }, comments: before.intersection(after).sorted())
        op.keep(whole.length - place)
        return op
    }

    /// The text put back, if it is hidden right there: then it only loses its mark.
    private func restoration(_ part: TextOp.Part) -> HistoryOp? {
        guard part.undoes else { return nil }
        var at = 0, hidden: [(user: String, at: Int, unit: UInt16)] = []
        let place = inWhole(part.at)
        for run in runs {
            if at + run.length > place {
                guard let mark = run.mark, !run.isShown else { break }
                hidden += (at..<(at + run.length)).map { (mark.user, $0, whole.character(at: $0)) }
            }
            at += run.length
        }
        for user in Set(hidden.map(\.user)).sorted() {
            let theirs = hidden.filter { $0.user == user }, n = part.text.count
            guard let from = theirs.indices.first(where: { theirs[$0...].prefix(n).map(\.unit) == part.text }) else { continue }
            var op = HistoryOp(), at = 0
            for unit in theirs[from..<(from + n)] { op.keep(unit.at - at); op.keep(1, .init(.none)); at = unit.at + 1 }
            op.keep(whole.length - at)
            return op
        }
        return nil
    }

    private func deletion(_ part: TextOp.Part, _ tracker: Tracker?) -> HistoryOp {
        var op = HistoryOp(), seen = 0
        for run in runs {
            guard run.isShown else { op.keep(run.length); continue }              // stays, for whoever decides on it
            let from = max(0, min(run.length, part.at - seen)), to = max(from, min(run.length, part.end - seen))
            op.keep(from)
            let takesBack = part.undoes && run.mark?.kind == .insert
            if let tracker, !takesBack { op.keep(to - from, .init(.delete, by: tracker.user)) } else { op.drop(to - from) }
            op.keep(run.length - to)
            seen += run.length
        }
        return op
    }

    /// The change that makes this text `other`, but for comments.
    func difference(to other: HistoryText) -> HistoryOp {
        var op = HistoryOp()
        let old = whole as String, units = Array(old.utf16)
        var at = 0
        for e in LineEdit.byWord(old, other.whole as String).map({ $0.trimmed(in: units) }) {
            op.keep(e.old.lowerBound - at)
            op.put(Array(e.new.utf16))
            op.drop(e.old.count)
            at = e.old.upperBound
        }
        op.keep(units.count - at)
        var between = copy, marks = HistoryOp()
        _ = between.take(op)
        var mine = between.runs[...], theirs = other.runs[...]
        while var a = mine.popFirst(), var b = theirs.popFirst() {
            let n = min(a.length, b.length)
            marks.keep(n, a.mark == b.mark ? nil : b.mark ?? .init(.none))
            a.length -= n; b.length -= n
            if a.length > 0 { mine = [a] + mine }
            if b.length > 0 { theirs = [b] + theirs }
        }
        op.append(marks)
        return op
    }

    // MARK: Tracked changes and comments

    func review(after mine: [Batch], _ here: HistoryText) -> Review { here.review }
    mutating func adopt(_ doc: OverleafDoc) { if let text = HistoryText(doc) { self = text } }
    func has(_ changes: Set<String>) -> Bool { false }                        // accepting them is a change to the text there
    mutating func accepted(_ changes: Set<String>) {}
    var isUnsure: Bool { false }

    var review: Review {
        var review = Review(changes: changes.map(\.change)), at = 0
        for run in runs {
            for id in run.comments.sorted() {
                let range = NSRange(location: at, length: run.isShown ? run.length : 0)
                if let i = review.comments.firstIndex(where: { $0.thread == id }) { review.comments[i].range.formUnion(range) }
                else { review.comments.append(.init(thread: id, range: range)) }
            }
            if run.isShown { at += run.length }
        }
        return review
    }

    /// The tracked changes, and where each is in the whole text. They have no ids there: here each is known by what
    /// it is, whose, and which of those.
    private var changes: [(change: Review.Change, at: Range<Int>)] {
        var all: [(change: Review.Change, at: Range<Int>)] = [], seen = 0, at = 0, last: HistoryOp.Mark?, count: [String: Int] = [:]
        for run in runs {
            let range = at..<(at + run.length)
            if let mark = run.mark {
                var text = [UInt16](repeating: 0, count: run.length)
                whole.getCharacters(&text, range: NSRange(range))
                if mark == last {
                    all[all.count - 1].change.text += text
                    all[all.count - 1].at = all[all.count - 1].at.lowerBound..<range.upperBound
                } else {
                    let name = "\(mark.kind) \(mark.user)"
                    count[name, default: 0] += 1
                    all.append((.init(id: "\(name) \(count[name]!)", at: seen, text: text, inserts: mark.kind == .insert, user: mark.user,
                                      date: OverleafDate.read(mark.time)), range))
                }
            }
            last = run.mark
            if run.isShown { seen += run.length }
            at = range.upperBound
        }
        return all
    }

    mutating func accept(_ ids: Set<String>) -> HistoryOp? {
        var op = HistoryOp(), at = 0
        for (change, range) in changes where ids.contains(change.id) {
            op.keep(range.lowerBound - at)
            if change.inserts { op.keep(range.count, .init(.none)) } else { op.drop(range.count) }
            at = range.upperBound
        }
        op.keep(whole.length - at)
        _ = take(op)
        return op
    }

    mutating func comment(_ id: String, on words: String, at place: Int) -> HistoryOp {
        let op = HistoryOp(.init(id: id, ranges: [(inWhole(place + 1) - 1)..<inWhole(place + words.utf16.count)]))
        _ = take(op)
        return op
    }
}

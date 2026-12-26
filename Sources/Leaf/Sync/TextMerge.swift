import Foundation

/// A replacement of whole lines: `old`, a range of UTF-16 offsets in the text it starts from, by `new`.
struct LineEdit: Equatable {
    var old: Range<Int>
    var new: String

    /// The edits that turn `a` into `b`, first to last, by line (Myers' greedy difference). Texts
    /// with more than `limit` lines changed count as one edit from the first change to the last.
    static func between(_ a: String, _ b: String, limit: Int = 1000) -> [LineEdit] {
        let a = Array(a.utf16), b = Array(b.utf16)
        // What both start and end with, in whole lines.
        var start = 0
        while start < min(a.count, b.count), a[start] == b[start] { start += 1 }
        if start == a.count, start == b.count { return [] }
        while start > 0, a[start - 1] != newline { start -= 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        func startsLine(_ text: [UInt16], _ i: Int) -> Bool { i == 0 || text[i - 1] == newline }
        while endA < a.count, !(startsLine(a, endA) && startsLine(b, endB)) { endA += 1; endB += 1 }

        // The lines between, as numbers: equal lines have equal numbers.
        var numbers: [ArraySlice<UInt16>: Int] = [:]
        func lines(_ text: [UInt16], _ end: Int) -> (ids: [Int], starts: [Int]) {
            var ids: [Int] = [], starts = [start], i = start
            while i < end {
                let stop = (text[i..<end].firstIndex(of: newline) ?? end - 1) + 1
                let number = numbers[text[i..<stop]] ?? numbers.count
                numbers[text[i..<stop]] = number
                ids.append(number)
                starts.append(stop)
                i = stop
            }
            return (ids, starts)
        }
        let old = lines(a, endA), new = lines(b, endB)
        return changes(old.ids, new.ids, limit: limit).map { change in
            LineEdit(old: old.starts[change.old.lowerBound]..<old.starts[change.old.upperBound],
                     new: String(decoding: b[new.starts[change.new.lowerBound]..<new.starts[change.new.upperBound]], as: UTF16.self))
        }
    }

    private static let newline: UInt16 = 10

    /// The ranges of `a` and `b` that differ, first to last.
    private static func changes(_ a: [Int], _ b: [Int], limit: Int) -> [(old: Range<Int>, new: Range<Int>)] {
        let whole = [(old: 0..<a.count, new: 0..<b.count)]
        if a.isEmpty || b.isEmpty { return whole }
        // reach[k] is how far into `a` a path of d steps gets on diagonal k = x − y; `steps` keeps
        // the reaches before each step, to walk the shortest path back.
        let most = min(limit, a.count + b.count)
        var reach = [Int](repeating: 0, count: 2 * most + 3), steps: [[Int]] = []
        func down(_ k: Int, _ d: Int, _ at: (Int) -> Int) -> Bool { k == -d || (k != d && at(k - 1) < at(k + 1)) }
        for d in 0...most {
            steps.append(Array(reach[(most + 1 - d)...(most + 1 + d)]))            // diagonals −d…d
            for k in stride(from: -d, through: d, by: 2) {
                var x = d == 0 ? 0 : down(k, d, { reach[most + 1 + $0] }) ? reach[most + 2 + k] : reach[most + k] + 1
                while x < a.count, x - k < b.count, a[x] == b[x - k] { x += 1 }
                reach[most + 1 + k] = x
                guard x >= a.count, x - k >= b.count else { continue }
                // Back along the path: each step is a line of `a` left out or one of `b` put in.
                var found: [(old: Range<Int>, new: Range<Int>)] = []
                var (endX, endY) = (a.count, b.count)
                for d in stride(from: d, to: 0, by: -1) {
                    let before = steps[d], k = endX - endY
                    let from = down(k, d, { before[d + $0] }) ? k + 1 : k - 1
                    let px = before[d + from], py = px - from
                    let step = from > k ? (old: px..<px, new: py..<(py + 1)) : (old: px..<(px + 1), new: py..<py)
                    if let last = found.last, last.old.lowerBound == step.old.upperBound, last.new.lowerBound == step.new.upperBound {
                        found[found.count - 1] = (step.old.lowerBound..<last.old.upperBound, step.new.lowerBound..<last.new.upperBound)
                    } else {
                        found.append(step)
                    }
                    (endX, endY) = (px, py)
                }
                return found.reversed()
            }
        }
        return whole
    }

    /// The edits that turn `a` into `b`, by word.
    static func byWord(_ a: String, _ b: String) -> [LineEdit] {
        let old = Array(a.utf16)
        return between(a, b).flatMap { $0.trimmed(in: old).split(in: old) }
    }

    /// The same edit without what `old` and `new` start and end with alike, in the text `text`.
    func trimmed(in text: [UInt16]) -> LineEdit {
        let a = text[old], b = Array(new.utf16), most = min(a.count, b.count)
        var start = 0, end = 0
        while start < most, a[a.startIndex + start] == b[start] { start += 1 }
        if start > 0, UTF16.isLeadSurrogate(b[start - 1]) { start -= 1 }                  // never half a character
        while end < most - start, a[a.endIndex - 1 - end] == b[b.count - 1 - end] { end += 1 }
        if end > 0, UTF16.isTrailSurrogate(b[b.count - end]) { end -= 1 }
        return LineEdit(old: (old.lowerBound + start)..<(old.upperBound - end), new: String(decoding: b[start..<(b.count - end)], as: UTF16.self))
    }

    /// The same edit word by word, in the text `text`; what is no letter or digit counts alone, as does
    /// a character outside Unicode's first plane.
    func split(in text: [UInt16]) -> [LineEdit] {
        var numbers: [String: Int] = [:]
        func words(_ s: String) -> (ids: [Int], starts: [Int]) {
            var ids: [Int] = [], starts = [0], word = ""
            func end() {
                guard !word.isEmpty else { return }
                let number = numbers[word] ?? numbers.count
                numbers[word] = number
                ids.append(number)
                starts.append(starts.last! + word.utf16.count)
                word = ""
            }
            for c in s.unicodeScalars {
                let joins = c.value < 0x10000 && c.properties.isAlphabetic || (48...57).contains(c.value)
                if !joins { end() }
                word.unicodeScalars.append(c)
                if !joins { end() }
            }
            end()
            return (ids, starts)
        }
        let a = words(String(decoding: text[old], as: UTF16.self)), b = words(new)
        let units = Array(new.utf16)
        return Self.changes(a.ids, b.ids, limit: 1000).map { change in
            LineEdit(old: (old.lowerBound + a.starts[change.old.lowerBound])..<(old.lowerBound + a.starts[change.old.upperBound]),
                     new: String(decoding: units[b.starts[change.new.lowerBound]..<b.starts[change.new.upperBound]], as: UTF16.self))
        }
    }
}

/// Three-way merge of text.
enum Merge3 {
    /// By line: `base` with the changes of both sides, or nil when they changed the same lines or lines next
    /// to each other (as `diff3` and git judge it).
    static func merge(mine: String, base: String, theirs: String) -> String? {
        if mine == base || mine == theirs { return theirs }
        if theirs == base { return mine }
        var edits = LineEdit.between(base, mine)
        for e in LineEdit.between(base, theirs) where !edits.contains(e) {
            if edits.contains(where: { $0.old.lowerBound <= e.old.upperBound && e.old.lowerBound <= $0.old.upperBound }) { return nil }
            edits.append(e)
        }
        let merged = NSMutableString(string: base)
        for e in edits.sorted(by: { $0.old.lowerBound > $1.old.lowerBound }) {
            merged.replaceCharacters(in: NSRange(e.old), with: e.new)
        }
        return merged as String
    }

    /// By word, as live editing fits changes together (see `TextOp`): what both changed in one line is all kept.
    static func fit(mine: String, base: String, theirs: String) -> String {
        let old = Array(base.utf16), here = LineEdit.byWord(base, mine)
        let there = LineEdit.byWord(base, theirs).filter { !here.contains($0) }
        let text = NSMutableString(string: mine)
        TextOp.transform(TextOp(here, in: old), TextOp(there, in: old)).theirs.apply(to: text)
        return text as String
    }
}

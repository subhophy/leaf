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

    /// Where offset `i` of the old text is once `edits` are made: it moves with the text round it,
    /// and in a replaced line it stays as far in as the new text goes.
    static func moved(_ i: Int, by edits: [LineEdit]) -> Int {
        var shift = 0
        for e in edits {
            if i < e.old.lowerBound || (i == e.old.lowerBound && !e.old.isEmpty) { break }
            let length = e.new.utf16.count
            if i < e.old.upperBound { return e.old.lowerBound + shift + min(i - e.old.lowerBound, length) }
            shift += length - e.old.count
        }
        return i + shift
    }
}

/// Three-way merge of text, by line.
enum Merge3 {
    /// `base` with the changes of both sides, or nil when they changed the same lines or lines next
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
}

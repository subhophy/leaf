import Foundation

/// One row of a line diff between your version and Overleaf's.
struct DiffRow: Identifiable {
    enum Kind { case same, mine, theirs, gap }
    let id: Int
    let kind: Kind
    let text: String
    let mineLine: Int?
    let theirsLine: Int?
}

enum LineDiff {
    /// The lines of `a` that `b` no longer has, and those of `b` that are new, counted from 0.
    private static func changes(from a: [String], to b: [String]) -> (removed: Set<Int>, inserted: Set<Int>) {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        return (removed, inserted)
    }

    /// Where line `line` (from 1) of the text `a` is in `b`, another version of it. A line that was
    /// changed is the one of those changed with it that shares most of its words, else the one at the
    /// same place among them; for one that is gone, what follows it. Of the parts of a line that was
    /// split, it is the one with most of `near`: the word meant, and those beside it.
    static func line(_ line: Int, from a: [String], to b: [String], near: [String] = []) -> Int {
        // Most of a text is as it was: compare only what lies between the first and last change.
        let last = max(b.count, 1), start = zip(a, b).prefix { $0 == $1 }.count
        if line <= start { return line }
        let end = zip(a[start...].reversed(), b[start...].reversed()).prefix { $0 == $1 }.count
        if line > a.count - end { return line + b.count - a.count }
        let a = Array(a[start..<(a.count - end)]), b = Array(b[start..<(b.count - end)]), wanted = line - 1 - start
        // A text written anew throughout (indented or spaced out, say) has no lines to go by, and takes long to compare.
        if Set(a).symmetricDifference(b).count + abs(a.count - b.count) > 5000 { return start + wanted * b.count / a.count + 1 }
        let (removed, inserted) = changes(from: a, to: b)
        var i = 0, j = 0
        while true {
            // The lines changed here, out of `a` and into `b`; then one that both have.
            var out = 0, new = 0
            while removed.contains(i + out) { out += 1 }
            while inserted.contains(j + new) { new += 1 }
            if wanted < i + out {
                let said = words(a[wanted]), meant = near.map(words), place = min(wanted - i, max(new - 1, 0))
                let likeness = b[j..<(j + new)].map { line -> (meant: Int, all: Double) in
                    let other = words(line), shared = said.intersection(other).count
                    let has = meant.indices.filter { !meant[$0].isDisjoint(with: other) }.reduce(0) { $0 + ($1 == 0 ? 2 : 1) }
                    return (2 * shared > other.count ? has : 0, Double(2 * shared) / Double(max(said.count + other.count, 1)))
                }
                let best = likeness.indices.max { (likeness[$0].meant, likeness[$0].all, -abs($0 - place)) < (likeness[$1].meant, likeness[$1].all, -abs($1 - place)) }
                return min(start + j + (best ?? 0) + 1, last)
            }
            i += out; j += new
            if wanted == i { return start + j + 1 }
            i += 1; j += 1
        }
    }

    private static func words(_ line: String) -> Set<Substring> { Set(line.split { !$0.isLetter && !$0.isNumber }) }

    /// Line diff (Myers, via `CollectionDifference`), with unchanged runs longer than
    /// 2·`context` folded into a gap row.
    static func rows(mine: String, theirs: String, context: Int = 3) -> [DiffRow] {
        let a = mine.isEmpty ? [] : mine.components(separatedBy: "\n")
        let b = theirs.isEmpty ? [] : theirs.components(separatedBy: "\n")
        let (removed, inserted) = changes(from: a, to: b)
        // Walk both sides; lines in neither set are the common subsequence, in order.
        var full: [(DiffRow.Kind, String, Int?, Int?)] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { full.append((.mine, a[i], i + 1, nil)); i += 1 }
            else if j < b.count, inserted.contains(j) { full.append((.theirs, b[j], nil, j + 1)); j += 1 }
            else if i < a.count, j < b.count { full.append((.same, a[i], i + 1, j + 1)); i += 1; j += 1 }
            else { break }                                   // unreachable for a valid difference
        }
        // Keep `context` unchanged lines around each change.
        var keep = [Bool](repeating: false, count: full.count)
        for (k, r) in full.enumerated() where r.0 != .same {
            for q in max(0, k - context)...min(full.count - 1, k + context) { keep[q] = true }
        }
        var out: [DiffRow] = []
        var k = 0
        while k < full.count {
            if keep[k] {
                let r = full[k]
                out.append(DiffRow(id: out.count, kind: r.0, text: r.1, mineLine: r.2, theirsLine: r.3))
                k += 1
            } else {
                var e = k
                while e < full.count, !keep[e] { e += 1 }
                out.append(DiffRow(id: out.count, kind: .gap,
                                   text: "\(e - k) unchanged line\(e - k == 1 ? "" : "s")",
                                   mineLine: nil, theirsLine: nil))
                k = e
            }
        }
        return out
    }
}

import Foundation

/// The fixes of several references as one change, and a copy of the project to show that together
/// they do what they say, and touch no other reference.
struct BibRepairs {
    /// The files that change, as they are and as they become.
    private(set) var old: [String: String] = [:], new: [String: String] = [:]
    private(set) var made: [CompileIssue] = []
    /// Those left as they are: a fix that didn't work, or that changes what another one does.
    private(set) var left: [CompileIssue] = []

    private enum Verdict {
        /// Nothing is worse, some fixes are to blame, or it can't be told which.
        case good, bad([CompileIssue]), unclear
    }

    /// The first fix of each of `issues`, in the files of `root`. Nil if the task was cancelled or TeX couldn't run.
    static func tried(_ issues: [CompileIssue], root: URL, main: String, engine: TeXEngine) async -> BibRepairs? {
        let paths = Set(issues.flatMap { i in i.fixes.first?.first.map { [$0.file ?? i.file] } ?? [] })
        let texts = Dictionary(uniqueKeysWithValues: paths.compactMap { p in String(textFile: root.appendingPathComponent(p)).map { (p, $0) } })
        // A document's own files change too: its citations are then to be read again.
        let references: Compiler.References = paths.allSatisfy { $0.hasSuffix(".bib") } ? .written : .citedAnew
        guard let before = await Trial.run([:], root: root, main: main, engine: engine, references: references) else { return nil }
        let known = Set(before.issues.map(Self.mark))

        let errors = { (t: Trial) in t.issues.filter { $0.severity == .error }.count }

        /// Nil if it couldn't be tried.
        func verdict(on all: BibRepairs) async -> Verdict? {
            guard let after = await Trial.run(all.new, root: root, main: main, engine: engine, references: references) else { return nil }
            let touched = Set(all.made.compactMap { $0.reference?.key }), marks = Set(after.issues.map(Self.mark))
            let news = after.issues.filter { i in i.severity != .layout && i.reference?.rank != .untidy && !known.contains(Self.mark(i)) }
            // Its own problem is still there, or its entry has another.
            let bad = all.made.filter { i in marks.contains(Self.mark(i)) || i.severity != .error && news.contains { $0.reference?.key == i.reference?.key && i.reference?.key != "" } }
            if !bad.isEmpty { return .bad(bad) }
            let isKept = references != .written || before.references.allSatisfy { touched.contains($0.key) || after.references[$0.key] == $0.value }
            // With an error gone, TeX may find more behind it.
            return isKept && (errors(before) == 0 ? news.isEmpty : errors(after) <= errors(before)) ? .good : .unclear
        }
        func most(of issues: [CompileIssue]) async -> [CompileIssue]? {
            var issues = issues
            while !issues.isEmpty {
                switch await verdict(on: BibRepairs(issues, in: texts)) {
                case nil: return nil
                case .good: return issues
                case .bad(let bad): issues.removeAll { i in bad.contains { $0.id == i.id } }
                case .unclear:
                    guard issues.count > 1 else { return [] }
                    let half = issues.count / 2
                    guard let a = await most(of: Array(issues[..<half])), let b = await most(of: Array(issues[half...])) else { return nil }
                    guard !a.isEmpty, !b.isEmpty else { return a + b }
                    guard let both = await verdict(on: BibRepairs(a + b, in: texts)) else { return nil }
                    if case .good = both { return a + b }
                    return a.count < b.count ? b : a
                }
            }
            return []
        }
        let whole = BibRepairs(issues, in: texts)
        guard let good = await most(of: whole.made) else { return nil }
        var out = BibRepairs(good, in: texts)
        let done = Set(out.made.map(\.id))
        out.left = issues.filter { !done.contains($0.id) }
        return out
    }

    /// An issue wherever its line has gone.
    private static func mark(_ i: CompileIssue) -> String { "\(i.file)|\(i.reference?.key ?? "")|\(i.message)" }

    /// The fixes that fit together, made in `texts`: of two that change the same words, the first, as a worse problem comes first.
    init(_ issues: [CompileIssue], in texts: [String: String]) {
        var edits: [String: [TextEdit]] = [:]
        let lines = texts.mapValues { LineIndex($0 as NSString) }
        for issue in issues.sorted(by: { ($0.reference?.rank ?? .breaks) < ($1.reference?.rank ?? .breaks) }) {
            guard let fix = issue.fixes.first?.first, case let file = fix.file ?? issue.file, let text = texts[file],
                  let own = fix.changes(in: text as NSString, lines[file]!) else { left.append(issue); continue }
            let there = edits[file, default: []], fresh = own.filter { !there.contains($0) }
            guard !fresh.contains(where: { e in there.contains { $0.overlaps(e) } }) else { left.append(issue); continue }
            edits[file] = there + fresh
            made.append(issue)
        }
        for (file, all) in edits {
            let changed = NSMutableString(string: texts[file]!)
            // From the end; what is put in at one place, in the order it was asked for.
            for e in all.enumerated().sorted(by: { ($0.element.range.location, $0.element.range.length, $0.offset) > ($1.element.range.location, $1.element.range.length, $1.offset) }).map(\.element) { changed.replaceCharacters(in: e.range, with: e.new) }
            (old[file], new[file]) = (texts[file]!, changed as String)
        }
    }
}

private extension TextEdit {
    func overlaps(_ other: TextEdit) -> Bool {
        if range.length == 0 || other.range.length == 0 {
            let (point, r) = range.length == 0 ? (range.location, other.range) : (other.range.location, range)
            return r.location < point && point < NSMaxRange(r)
        }
        return NSIntersectionRange(range, other.range).length > 0
    }
}

private extension IssueFix {
    /// What it changes in `text`; nil if its lines aren't there any more.
    func changes(in text: NSString, _ lines: LineIndex) -> [TextEdit]? {
        guard let first = lines.range(ofLine: number), let last = lines.range(ofLine: number + count - 1), case let all = NSUnionRange(first, last), case let now = text.substring(with: all), was == nil || was == now else { return nil }
        if let edits { return edits.map { TextEdit(range: NSRange(location: all.location + $0.range.location, length: $0.range.length), new: $0.new) } }
        let a = Array(now.utf16), b = Array(line.utf16), head = zip(a, b).prefix { $0 == $1 }.count
        let tail = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count) - head)
        return [TextEdit(range: NSRange(location: all.location + head, length: a.count - head - tail), new: String(decoding: b[head..<(b.count - tail)], as: UTF16.self))]
    }
}

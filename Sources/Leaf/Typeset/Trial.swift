import Foundation

/// A quick pass of TeX over a copy of the project with some of its files changed, to see what a
/// change does before it is made. The project itself, and its build folder, are never touched.
/// APFS clones the copy, so it costs little room or time; trials can run side by side, at low
/// priority, and cancelling the task stops TeX.
struct Trial {
    /// Everything TeX said, pinned to the changed sources.
    let issues: [CompileIssue]
    /// What each reference prints, by its key.
    let references: [String: String]

    /// `edits`: the new text of each file that changes, by its path. `main` is relative to `root`.
    /// `references`: which BibTeX or Biber is to write anew.
    /// Nil if the copy can't be made, or the task was cancelled.
    static func run(_ edits: [String: String], root: URL, main: String, engine: TeXEngine, references: Compiler.References = .asTheyAre) async -> Trial? {
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appendingPathComponent("leaf-trial-" + UUID().uuidString)
        defer { try? fm.removeItem(at: copy) }
        guard (try? fm.copyItem(at: root, to: copy)) != nil else { return nil }
        for (file, text) in edits {
            guard file.staysInside, (try? text.write(textFile: copy.appendingPathComponent(file))) != nil else { return nil }
        }
        guard !Task.isCancelled else { return nil }
        let file = copy.appendingPathComponent(main)
        let issues = await Compiler.check(main: file, root: copy, engine: engine, references: references)
        let build = Compiler.pdf(for: file, in: copy).deletingPathExtension(), read = { String(texOutput: build.appendingPathExtension($0)) ?? "" }
        return Task.isCancelled ? nil : Trial(issues: issues, references: references != .asTheyAre ? BibPrinted(read("bbl"), aux: read("aux")).comparable : [:])
    }

    /// The `candidates` that TeX confirms clear `issue` and make nothing worse: the first that
    /// works of each kind, up to `limit`. A few are tried at a time, in order, until there are enough.
    static func confirmed(_ candidates: [[IssueFix]], for issue: CompileIssue, limit: Int = 3,
                          root: URL, main: String, engine: TeXEngine) async -> [IssueFix] {
        let all = candidates.enumerated().flatMap { kind, fixes in fixes.map { (kind: kind, fix: $0) } }
        guard !all.isEmpty else { return [] }
        // Fixes that are ready are the bibliography's.
        let edited = issue.fixes.isEmpty ? [] : all.map { $0.fix.file ?? issue.file }
        let references: Compiler.References = edited.isEmpty ? .asTheyAre : edited.allSatisfy { $0.hasSuffix(".bib") } ? .written : .citedAnew
        async let untouched = run([:], root: root, main: main, engine: engine, references: references)
        var found: [Int: IssueFix] = [:], next = 0
        let width = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        while next < all.count, found.count < limit, !Task.isCancelled {
            var batch: [(kind: Int, fix: IssueFix)] = []
            while next < all.count, batch.count < width {
                if found[all[next].kind] == nil { batch.append(all[next]) }
                next += 1
            }
            let trials = await withTaskGroup(of: (Int, Trial?).self) { group in
                for (k, one) in batch.enumerated() {
                    let file = one.fix.file ?? issue.file
                    guard let old = String(textFile: root.appendingPathComponent(file)), let new = one.fix.applied(to: old) else { continue }
                    group.addTask { (k, await run([file: new], root: root, main: main, engine: engine, references: references)) }
                }
                var trials: [Int: Trial] = [:]
                for await (k, trial) in group { trials[k] = trial }
                return trials
            }
            guard let old = await untouched else { return [] }
            let before = old.issues
            for (k, one) in batch.enumerated() where found[one.kind] == nil {
                guard let trial = trials[k], trial.keepsReferences(of: old), case let after = trial.issues, let others = FixCheck.cleared(issue, by: one.fix, before: before, after: after) else { continue }
                var fix = one.fix
                fix.others = others
                found[one.kind] = fix
            }
        }
        return Task.isCancelled ? [] : found.sorted { $0.key < $1.key }.prefix(limit).map(\.value)
    }

    /// Whether at most one reference reads otherwise than in `before`, and none but one is gone.
    func keepsReferences(of before: Trial) -> Bool {
        before.references.filter { references[$0.key] != $0.value }.count <= 1
    }
}

/// Whether a fix worked, from what TeX says without it and with it.
enum FixCheck {
    /// How many other issues of its kind went with `issue`; nil if the fix didn't clear it, or
    /// made something worse.
    static func cleared(_ issue: CompileIssue, by fix: IssueFix, before: [CompileIssue], after: [CompileIssue]) -> Int? {
        // The issue's lines, and where they are once the fix has added its own.
        let place = (from: issue.line - (issue.box?.above ?? 0), to: issue.line + (issue.box?.rows ?? 0))
        let inside = fix.file == nil || fix.file == issue.file
        let new = fix.line.components(separatedBy: "\n").count, end = fix.number + fix.count - 1
        func moved(_ l: Int, last: Bool) -> Int { !inside || l < fix.number ? l : l > end ? l + new - fix.count : last ? fix.number + new - 1 : fix.number }
        let then = (from: moved(place.from, last: false), to: moved(place.to, last: true))
        /// What an issue says, whichever entry shows how others do it: `“Smith, J.” is “Smith, Jane” in “key”`.
        func gist(_ i: CompileIssue) -> String { i.message.replacingOccurrences(of: #" in “[^”]*”$"#, with: "", options: .regularExpression) }
        let was = gist(issue), same = { (i: CompileIssue) in gist(i) == was && i.file == issue.file && (i.line == 0 || (then.from...then.to).contains(i.line)) }
        if issue.severity == .error {
            // An error after the fix may be new: one that TeX, thrown off by the mistake, never reached.
            let known = Set(before.filter { $0.severity == .error }.map(\.id))
            return after.allSatisfy { $0.severity != .error || !same($0) && (known.contains($0.id) || $0.file != issue.file || $0.line >= fix.number + fix.count) } ? 0 : nil
        }
        let errors = { (all: [CompileIssue]) in all.filter { $0.severity == .error }.count }
        guard errors(after) <= errors(before) else { return nil }
        if let box = issue.box { return cleared(issue, box, at: place, then, before: before, after: after) }

        // A warning: gone from its place, and none that wasn't there before.
        let old = before.filter { $0.severity == .warning }, left = after.filter { $0.severity == .warning }
        let known = Set(old.map(gist))
        guard left.count <= old.count, left.allSatisfy({ known.contains(gist($0)) }),
              !left.contains(where: same)
        else { return nil }
        return max(0, old.count - left.count - 1)
    }

    /// For a box: the text there no longer sticks out (or is no longer loose), nothing else
    /// sticks out more, and no more lines or pages are loose.
    private static func cleared(_ issue: CompileIssue, _ box: Box, at place: (from: Int, to: Int), _ then: (from: Int, to: Int),
                                before: [CompileIssue], after: [CompileIssue]) -> Int? {
        func measure(_ all: [CompileIssue], _ from: Int, _ to: Int) -> (here: (out: Double, loose: Int), out: Double, loose: Int, count: Int) {
            var m = (here: (out: 0.0, loose: 0), out: 0.0, loose: 0, count: 0)
            for i in all {
                guard let box = i.box else { continue }
                let here = i.file == issue.file && i.line - box.above <= to && i.line + box.rows >= from
                m.count += 1
                if box.over { m.out += box.amount; if here { m.here.out += box.amount } } else { m.loose += 1; if here { m.here.loose += 1 } }
            }
            return m
        }
        let was = measure(before, place.from, place.to), now = measure(after, then.from, then.to), slack = 0.5
        guard now.loose <= was.loose, now.out - now.here.out <= was.out - was.here.out + slack,
              box.over ? now.here.out <= was.here.out - box.amount + slack : now.here.loose < was.here.loose && now.here.out <= was.here.out + slack
        else { return nil }
        return max(0, was.count - now.count - 1)
    }
}

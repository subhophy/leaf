import Foundation

// What lets a typeset skip work that an earlier one already did, without changing the PDF:
// the preamble kept as a TeX format, and latexmk left out when one pass of TeX is all it would run.

/// A file's size and modification time: whether it changed, told as cheaply as `make` tells it.
/// A missing file has no stamp.
struct FileStamp: Codable, Equatable {
    let size: Int
    let modified: Double

    init?(_ url: URL) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = a[.size] as? Int, let date = a[.modificationDate] as? Date else { return nil }
        self.size = size
        modified = date.timeIntervalSince1970
    }

    /// The stamps of `paths` (relative to `root`, or absolute).
    static func of(_ paths: some Sequence<String>, in root: URL) -> [String: FileStamp?] {
        Dictionary(paths.map { ($0, FileStamp(root.resolving($0))) }, uniquingKeysWith: { a, _ in a })
    }

    /// Whether every file in `stamps` is as stamped.
    static func unchanged(_ stamps: [String: FileStamp?], in root: URL) -> Bool {
        stamps.allSatisfy { FileStamp(root.resolving($0.key)) == $0.value }
    }
}

extension URL {
    /// `path` as TeX wrote it in a run here: absolute, or relative to this folder.
    func resolving(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : appendingPathComponent(path)
    }
}

/// What a TeX run recorded (`-recorder`) in its `.fls`: the files it read (`INPUT`) or wrote (`OUTPUT`).
enum Recorded: String {
    case input = "INPUT ", output = "OUTPUT "

    func paths(_ fls: String) -> [String] {
        var seen = Set<String>()
        return fls.split(separator: "\n").compactMap { line in
            guard line.hasPrefix(rawValue) else { return nil }
            let path = String(line.dropFirst(rawValue.count))
            return seen.insert(path).inserted ? path : nil
        }
    }
}

// MARK: - The preamble as a format

/// The main file's preamble, read once and saved as a TeX format with mylatexformat, so that a
/// typeset starts with every package already loaded. For a paper that is a third to a half of a
/// typeset; the body is typeset exactly as before. The format also brings the figure cache
/// (`FigureCache`).
///
/// A format is used only while the preamble and every file it read are as when it was made, and
/// only if making it wrote nothing but the format: a preamble that opens a file (`\makeindex`)
/// has to run in each typeset to write it. Only pdfTeX can keep a preamble: XeTeX can't save
/// system fonts in a format, and LuaTeX doesn't save the Lua code its font loader runs.
actor PreambleFormat {
    static let shared = PreambleFormat()

    /// Where formats are made and found, as TeX's `TEXFORMATS` path: Leaf's own, then TeX's.
    static let folder = Compiler.buildDirName + "/preamble"
    static func environment(_ root: URL) -> [String: String] {
        ["TEXFORMATS": root.appendingPathComponent(folder).path + ":"]
    }

    private struct Record: Codable {
        var preamble: String
        var hook: String
        var inputs: [String: FileStamp?]
        var usable: Bool
    }

    private static func recordName(_ main: URL) -> String {
        "build/preamble/" + main.deletingPathExtension().lastPathComponent + ".json"
    }

    /// The record of the format made from the project as it is now, usable or not.
    private static func record(main: URL, root: URL) -> Record? {
        guard let r = LeafFolder.load(Record.self, recordName(main), root: root),
              r.preamble == preamble(of: main), r.hook == FigureCache.hook, FileStamp.unchanged(r.inputs, in: root)
        else { return nil }
        return r
    }

    /// The format to typeset `main` with (its `-fmt` name), if one is ready for its preamble.
    static func current(main: URL, engine: TeXEngine, root: URL) -> String? {
        guard engine == .pdflatex, !ProjectRecipe.applies(root), record(main: main, root: root)?.usable == true else { return nil }
        return main.deletingPathExtension().lastPathComponent
    }

    /// The main file up to `\begin{document}` (or mylatexformat's `\endofdump`), where a format stops.
    static func preamble(of main: URL) -> String {
        let text = String(textFile: main) ?? ""
        let plain = TeXChar.uncommented(text) as NSString
        let end = ["\\begin{document}", "\\endofdump"].map { plain.range(of: $0).location }.min() ?? NSNotFound
        return end == NSNotFound ? text : (text as NSString).substring(to: end)
    }

    /// Make the format for `main`'s preamble, if there isn't one yet (usable or not), at low priority.
    func prepare(main: URL, engine: TeXEngine, root: URL) async {
        // One is made at a time, here or in another copy of Leaf.
        guard engine == .pdflatex, !ProjectRecipe.applies(root), let rel = main.path(inside: root), let turn = FileLock("preamble", root: root) else { return }
        defer { turn.release() }
        guard Self.record(main: main, root: root) == nil else { return }
        let stem = main.deletingPathExtension().lastPathComponent
        let dir = root.appendingPathComponent(Self.folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let preamble = Self.preamble(of: main), started = Date().timeIntervalSince1970
        // What is known of the format it replaces goes first, or taking an edit back would find it, and the wrong format.
        LeafFolder.remove(Self.recordName(main), root: root)
        // The format is made from the main file with the figure cache's hook before it.
        FigureCache.clear(root: root)
        let source = dir.appendingPathComponent(stem + "-leaf.tex")
        try? (FigureCache.hook + "\n\\input{\(rel)}\n").write(to: source, atomically: true, encoding: .utf8)
        let run = await Shell.run("pdflatex", ["-ini", "-interaction=batchmode", "-recorder", "-jobname=\(stem)",
                                               "-output-directory=\(Self.folder)", "&pdflatex", "mylatexformat.ltx",
                                               Self.folder + "/" + source.lastPathComponent],
                                  cwd: root, background: true)
        // Edited meanwhile, it may be the format of either preamble: the next typeset has another made.
        guard Self.preamble(of: main) == preamble else { return }
        let fls = String(textFile: dir.appendingPathComponent(stem + ".fls")) ?? ""
        let own = [main, source].map(\.standardizedFileURL)
        let inputs = FileStamp.of(Recorded.input.paths(fls).filter { !own.contains(root.resolving($0).standardizedFileURL) },
                                  in: root)
        let wroteOnlyFormat = Recorded.output.paths(fls).allSatisfy { $0.hasSuffix(".fmt") || $0.hasSuffix(".log") }
        // A file changed while it was read leaves a format of neither version.
        let read = inputs.values.allSatisfy { ($0?.modified ?? 0) < started }
        let usable = run.ok && wroteOnlyFormat && read && !inputs.isEmpty
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent(stem + ".fmt").path)
        LeafFolder.save(Record(preamble: preamble, hook: FigureCache.hook, inputs: inputs, usable: usable),
                        Self.recordName(main), root: root)
    }
}

// MARK: - One pass without latexmk

/// latexmk's job is to run TeX, BibTeX, Biber, makeindex… until nothing they read changes. After an
/// edit that is usually one pass of TeX, and latexmk's own reading and checking of every file the
/// project uses (images included) then costs a sizeable part of the typeset. So Leaf runs that pass
/// itself when it can tell that it is all latexmk would run, and hands over to latexmk otherwise.
///
/// The build folder is at latexmk's fixed point after latexmk succeeds. A pass of TeX keeps it there
/// exactly when no file the pass writes (`.aux`, `.toc`, `.bcf`, `.idx`…, which TeX or a tool reads)
/// comes out different, and no file only a tool reads (`.bib`, `.bst`…) changed since latexmk ran.
enum SinglePass {
    private struct Record: Codable {
        var engine: String
        var toolInputs: [String: FileStamp?]
    }

    private static func recordName(_ main: URL) -> String {
        "build/" + main.deletingPathExtension().lastPathComponent + ".tools.json"
    }

    /// After latexmk: remember what the tools it ran read, from its database, if it got to the end.
    static func latexmkFinished(main: URL, engine: TeXEngine, root: URL, succeeded: Bool) {
        let fdb = root.appendingPathComponent(Compiler.buildDirName)
            .appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".fdb_latexmk")
        guard succeeded, let db = String(textFile: fdb) else { return LeafFolder.remove(recordName(main), root: root) }
        LeafFolder.save(Record(engine: engine.rawValue, toolInputs: FileStamp.of(toolInputs(db), in: root)),
                        recordName(main), root: root)
    }

    /// The files that latexmk's rules other than TeX itself read and that no rule makes: in its
    /// database, a rule starts `["name"] …`, and each source line is `"path" time size md5 "made by"`.
    static func toolInputs(_ fdb: String) -> [String] {
        var rule = "", paths: [String] = []
        for line in fdb.split(separator: "\n") {
            let quoted = line.split(separator: "\"", omittingEmptySubsequences: false).enumerated()
                .filter { $0.offset % 2 == 1 }.map { String($0.element) }
            if line.hasPrefix("[\"") { rule = quoted.first ?? ""; continue }
            guard line.hasPrefix("  \""), quoted.count == 2, quoted[1].isEmpty,
                  !TeXEngine.allCases.contains(where: { rule == $0.rawValue }) else { continue }
            paths.append(quoted[0])
        }
        return paths
    }

    /// Run one pass of `engine` (with `arguments`, ending with the main file) if it may be all that's
    /// needed. Nil if latexmk has to typeset: before the pass, or after it, when the pass changed
    /// something that TeX or a tool reads.
    static func run(main: URL, engine: TeXEngine, root: URL, env: [String: String],
                    arguments: [String]) async -> ShellResult? {
        let build = root.appendingPathComponent(Compiler.buildDirName)
        let fls = build.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".fls")
        guard !ProjectRecipe.applies(root),
              let record = LeafFolder.load(Record.self, recordName(main), root: root), record.engine == engine.rawValue,
              FileStamp.unchanged(record.toolInputs, in: root), let before = String(textFile: fls) else { return nil }
        let snapshot = written(before, root: root)
        let result = await Shell.run(engine.rawValue, arguments, cwd: root, env: env)
        if written(String(textFile: fls) ?? "", root: root) == snapshot { return result }
        LeafFolder.remove(recordName(main), root: root)
        return nil
    }

    /// What a pass wrote that anything reads again: all but the PDF, SyncTeX's file, the log, and the
    /// figure cache, which changes how a page is made but never what is on it.
    private static func written(_ fls: String, root: URL) -> [String: Data] {
        let ignored = FigureCache.extensions.union(["pdf", "gz", "log", "fls", "xdv"])
        return Dictionary(Recorded.output.paths(fls).filter { !ignored.contains(URL(fileURLWithPath: $0).pathExtension) }
            .map { ($0, (try? Data(contentsOf: root.resolving($0))) ?? Data()) }, uniquingKeysWith: { a, _ in a })
    }
}

// MARK: - Figures, typeset once

/// TikZ and PGF pictures typeset once and reused, as PDF, until their code changes: in a paper or
/// book drawn with TikZ they take most of a typeset. The memoize package does it, loaded by the
/// preamble's format at `\begin{document}` (so only with pdfLaTeX), when the document draws with PGF
/// and doesn't load memoize itself; its cache stays in the build folder.
///
/// A typeset that draws a new or changed picture puts its page into the PDF and lists it in
/// `<main>.mmz`. Leaf then copies each such page out with memoize's own TeX script and typesets once
/// more, so the PDF it shows never has those pages.
///
/// Memoize keeps a picture's size plus a padding around it, an inch by default. A picture may draw
/// far beyond its size, though: an overlay (a page grid, a background, a watermark) has no size at
/// all. Whatever shows on the page lies within a page's width and height of the picture, so the
/// padding is the larger of the two and a cached picture keeps all it draws on the page.
///
/// Memoize takes a picture's code up to an `\end{tikzpicture}` in the text, so one that another
/// environment begins and ends (tcolorbox's frames, a document's own) is left out: its `\begin` is on
/// the very line of that environment's. Some correct pictures still can't be taken that way (one with
/// \verb in a node, say), so errors that a typeset with the cache brings up are tried without it, and
/// the cache stays off for a document that has fewer then (`suspect`, `turnOff`, `settle`).
enum FigureCache {
    static let hook = #"\makeatletter\AddToHook{begindocument/before}{\IfFileExists{\#(off)}{}{\IfPackageLoadedTF{pgfcore}{\IfPackageLoadedTF{memoize}{}"#
        + #"{\IfFileExists{memoize.sty}{\RequirePackage[extract=no]{memoize}\mmzset{mkdir=false,prefix=\#(folder)/,"#
        + #"padding=\ifdim\paperwidth>\paperheight\paperwidth\else\paperheight\fi}"#
        + #"\def\LeafWhole{\edef\LeafLine{\on@line}\ifx\LeafLine\@currenvline\else\mmz@auto@rc@if@memoization@possible\fi}"#
        + #"\IfPackageLoadedTF{tikz}{\mmzset{auto={tikzpicture}{run conditions=\LeafWhole}}}{}}{}}}{}}}\makeatother"#

    /// The cache, in the build folder; Leaf makes it, as memoize may not run programs.
    static let folder = "figures"

    /// The file that keeps the cache off, until there is a new preamble.
    private static let off = folder + "/off.tex"

    /// The files of the cache (memos and pictures, in `folder`) and memoize's record of new pictures.
    static let extensions: Set<String> = ["memo", "mmz"]

    /// Start the cache afresh: for a new preamble, since a picture may use what it defines.
    static func clear(root: URL) {
        let dir = root.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(folder)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    // MARK: Documents that don't bear it

    private static func isOff(_ root: URL) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(off).path)
    }

    /// The errors last seen to be the document's own.
    private static func ownName(_ main: URL) -> String {
        "build/" + main.deletingPathExtension().lastPathComponent + ".errors.json"
    }

    private static func errors(_ issues: [CompileIssue]) -> [String] { issues.filter { $0.severity == .error }.map(\.message) }

    /// Whether the cache may have caused one of the errors of a typeset begun at `started`: it was in
    /// use, and they aren't all known to be the document's own.
    static func suspect(_ issues: [CompileIssue], main: URL, root: URL, since started: Date) -> Bool {
        let found = errors(issues)
        guard !found.isEmpty, !isOff(root), let used = record(main, root).modificationDate, used >= started.addingTimeInterval(-1) else { return false }
        return !Set(found).isSubset(of: LeafFolder.load(Set<String>.self, ownName(main), root: root) ?? [])
    }

    static func turnOff(main: URL, root: URL) {
        try? FileManager.default.removeItem(at: record(main, root))
        try? Data("\\relax\n".utf8).write(to: root.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(off))
    }

    /// After a typeset with the cache and one without: it stays off if it caused errors.
    static func settle(cached: [CompileIssue], uncached: [CompileIssue], main: URL, root: URL) {
        guard errors(uncached).count >= errors(cached).count else { return }
        LeafFolder.save(Set(errors(cached)), ownName(main), root: root)
        try? FileManager.default.removeItem(at: root.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(off))
    }

    /// Memoize's record of the pictures in the last typeset of `main`.
    private static func record(_ main: URL, _ root: URL) -> URL {
        root.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".mmz")
    }

    // MARK: Its pictures

    private static let newPicture = try! NSRegularExpression(
        pattern: #"\\mmzNewExtern\s*\{([^}]*)\.pdf\}\{(\d+)\}\{([^}]*)\}\{([^}]*)\}"#)

    /// Copy out the pages of new pictures from the last typeset of `main`; whether any was.
    static func extract(main: URL, root: URL) async -> Bool {
        await extract(main.deletingPathExtension().lastPathComponent, in: root.appendingPathComponent(Compiler.buildDirName))
    }

    /// Copy out the pages of new pictures from `<stem>.pdf` in `build`, each in its own run of TeX,
    /// as many at once as there are processor cores, with a fixed date and none of the document's
    /// details, so that the same picture always gives the same file.
    private static func extract(_ stem: String, in build: URL, background: Bool = false) async -> Bool {
        guard let record = String(textFile: build.appendingPathComponent(stem + ".mmz")) else { return false }
        let pictures = newPicture.matches(in: record, range: NSRange(record.startIndex..., in: record)).map { m in
            (1...4).map { (record as NSString).substring(with: m.range(at: $0)) }
        }.filter { !FileManager.default.fileExists(atPath: build.appendingPathComponent($0[0] + ".pdf").path) }
        guard !pictures.isEmpty else { return false }
        let width = ProcessInfo.processInfo.activeProcessorCount
        var copied = false
        await withTaskGroup(of: Bool.self) { group in
            for (k, p) in pictures.enumerated() {
                if k >= width, let ok = await group.next() { copied = copied || ok }
                group.addTask {
                    await Shell.run("pdftex", ["-halt-on-error", "-interaction=batchmode", "-jobname=\(p[0])",
                                               #"\pdfsuppressptexinfo=-1\def\fromdocument{\#(stem).pdf}\def\pagenumber{\#(p[1])}"#
                                               + #"\def\expectedwidth{\#(p[2])}\def\expectedheight{\#(p[3])}\input memoize-extract-one"#],
                                    cwd: build, env: ["SOURCE_DATE_EPOCH": "0"], background: background).ok
                }
            }
            for await ok in group { copied = copied || ok }
        }
        return copied
    }

    /// Make sure no cached picture is out of date: one that shows something set elsewhere in the
    /// document (a counter, a macro) keeps its old look when only that changes, as memoize keys a
    /// picture by its own code. So, at low priority, typeset the document afresh in a scratch build
    /// folder with an empty cache, and put each picture that came out different into the cache.
    /// Whether any did: then a typeset shows them.
    static func check(main: URL, root: URL, engine: TeXEngine) async -> Bool {
        let fm = FileManager.default
        let build = root.appendingPathComponent(Compiler.buildDirName), cache = build.appendingPathComponent(folder)
        guard !isOff(root), let format = PreambleFormat.current(main: main, engine: engine, root: root), let rel = main.path(inside: root),
              let cached = try? fm.contentsOfDirectory(atPath: cache.path), cached.contains(where: { $0.hasSuffix(".pdf") })
        else { return false }
        guard let turn = FileLock("figure-check", root: root) else { return false }     // another copy of Leaf is at it
        defer { turn.release() }
        let scratchName = "figure-check", scratch = build.appendingPathComponent(scratchName)
        try? fm.removeItem(at: scratch)
        defer { try? fm.removeItem(at: scratch) }
        try? fm.createDirectory(at: scratch.appendingPathComponent(folder), withIntermediateDirectories: true)
        // What the last typeset left for cross-references and the bibliography, without its cache.
        for name in (try? fm.contentsOfDirectory(atPath: build.path)) ?? []
        where !["pdf", "gz", "log", "fls", "fdb_latexmk"].contains(URL(fileURLWithPath: name).pathExtension) {
            var isFolder: ObjCBool = false
            if fm.fileExists(atPath: build.appendingPathComponent(name).path, isDirectory: &isFolder), !isFolder.boolValue {
                try? fm.copyItem(at: build.appendingPathComponent(name), to: scratch.appendingPathComponent(name))
            }
        }
        let stem = main.deletingPathExtension().lastPathComponent
        _ = await Shell.run(engine.rawValue, ["-fmt=\(format)", "-interaction=batchmode",
                                              "-output-directory=\(Compiler.buildDirName)/\(scratchName)", rel],
                            cwd: root, env: TeXLog.environment.merging(PreambleFormat.environment(root)) { $1 }, background: true)
        guard !Task.isCancelled, await extract(stem, in: scratch, background: true), !Task.isCancelled else { return false }
        let fresh = scratch.appendingPathComponent(folder)
        var changed = false
        for name in (try? fm.contentsOfDirectory(atPath: fresh.path)) ?? [] where name.hasSuffix(".pdf") && !Task.isCancelled {
            let old = cache.appendingPathComponent(name), new = fresh.appendingPathComponent(name)
            guard fm.fileExists(atPath: old.path), (try? Data(contentsOf: old)) != (try? Data(contentsOf: new)) else { continue }
            for file in [name, (name as NSString).deletingPathExtension + ".memo"] {
                try? fm.removeItem(at: cache.appendingPathComponent(file))
                try? fm.moveItem(at: fresh.appendingPathComponent(file), to: cache.appendingPathComponent(file))
            }
            changed = true
        }
        return changed
    }
}

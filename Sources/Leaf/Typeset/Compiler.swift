import Foundation

enum TeXEngine: String, CaseIterable, Identifiable {
    case pdflatex, xelatex, lualatex
    var id: String { rawValue }
    var latexmkFlag: String {
        switch self {
        case .pdflatex: return "-pdf"
        case .xelatex:  return "-xelatex"
        case .lualatex: return "-lualatex"
        }
    }
}

/// Thin wrapper around `latexmk`. Build products go to `.leaf/build/` so they never
/// pollute the Overleaf project; only the PDF is copied out, as a `BuildOutputs` file.
enum Compiler {
    static let buildDirName = ".leaf/build"

    /// The program typesetting with `engine` needs that isn't on this Mac, if any.
    static func missingTool(for engine: TeXEngine) -> String? {
        ["latexmk", engine.rawValue].first { Shell.which($0) == nil }
    }

    /// Where `compile` leaves the PDF of `main` inside `root`.
    static func pdf(for main: URL, in root: URL) -> URL {
        root.appendingPathComponent(buildDirName)
            .appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
    }

    /// Where the project keeps a copy of it, which sync sends to Overleaf: beside `main`.
    static func pdfCopy(for main: URL) -> URL { main.deletingPathExtension().appendingPathExtension("pdf") }

    struct Output {
        /// The PDF, if this typeset wrote one (TeX writes it despite most errors).
        let pdf: URL?
        /// Whether the project's copy of it (`pdfCopy`) changed.
        let copied: Bool
        let issues: [CompileIssue]
        let log: String
        let succeeded: Bool
    }

    /// Guess the root document: `main.tex` if it has \documentclass, else the first
    /// top-level .tex file that does.
    static func detectMainFile(in root: URL) -> URL? {
        let fm = FileManager.default
        let tex = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "tex" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let main = tex.first(where: { $0.lastPathComponent == "main.tex" }), isDocument(main) { return main }
        return tex.first(where: isDocument) ?? tex.first
    }

    /// Whether `file` can be typeset by itself, rather than read in by another.
    static func isDocument(_ file: URL) -> Bool { String(textFile: file)?.contains("\\documentclass") ?? false }

    /// Typeset `main`: one pass of TeX when that is all it takes (`SinglePass`), else latexmk; with
    /// the preamble's format when there is one, and making it, for next time, when there isn't.
    static func compile(main: URL, root: URL, engine: TeXEngine) async -> Output {
        // Copies of Leaf with this folder open share its build folder: one typesets at a time.
        let turn = await FileLock.wait("build", root: root)
        defer { turn?.release() }
        let started = Date()
        let outDir = root.appendingPathComponent(buildDirName)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let relMain = main.path(inside: root) ?? main.path
        async let sources = Manuscript.sources(root: root, main: relMain)
        let format = PreambleFormat.current(main: main, engine: engine, root: root)
        let env = TeXLog.environment.merging(PreambleFormat.environment(root)) { $1 }
        let fmt = format.map { ["-fmt=\($0)"] } ?? []
        let flags = ["-interaction=nonstopmode", "-file-line-error", "-synctex=1"]
        let passArguments = fmt + flags + ["-recorder", "-output-directory=\(buildDirName)", relMain]
        let stampName = "build/" + main.deletingPathExtension().lastPathComponent + ".setup.json"
        /// `afresh`: every pass latexmk makes, whatever it thinks is done.
        func typeset(afresh: Bool = false) async -> (result: ShellResult, byLatexmk: Bool) {
            if !afresh, let pass = await SinglePass.run(main: main, engine: engine, root: root, env: env, arguments: passArguments) {
                return (await withNewPictures(pass), false)
            }
            _ = await FigureCache.extract(main: main, root: root)       // so latexmk's passes reuse them
            let setup = latexmkSetup(root) + flags
            // latexmk doesn't rerun a tool that failed until the tool's sources change. A failure
            // under another setup (an older Leaf's, say) says nothing about this one: run them all.
            let stamp = (setup + env.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "\n")
            let force = afresh || LeafFolder.load(String.self, stampName, root: root) != stamp
            let result = await Shell.run("latexmk", [engine.latexmkFlag] + (force ? ["-g"] : [])
                + (format == nil ? [] : ["-\(engine.rawValue)=\(([engine.rawValue] + fmt).joined(separator: " ")) %O %S"])
                + setup + [relMain], cwd: root, env: env)
            LeafFolder.save(stamp, stampName, root: root)
            SinglePass.latexmkFinished(main: main, engine: engine, root: root, succeeded: result.ok)
            return (await withNewPictures(result), true)
        }
        /// One more pass, if that typeset drew pictures for the cache.
        func withNewPictures(_ result: ShellResult) async -> ShellResult {
            guard await FigureCache.extract(main: main, root: root) else { return result }
            return await Shell.run(engine.rawValue, passArguments, cwd: root, env: env)
        }
        let build = outDir.appendingPathComponent(main.deletingPathExtension().lastPathComponent)
        func read(_ result: ShellResult) -> (log: String, issues: [CompileIssue]) {
            let log = String(texOutput: build.appendingPathExtension("log")) ?? result.combined
            return (log, TeXLog.issues(in: log))
        }

        var (result, byLatexmk) = await typeset()
        var (log, issues) = read(result)
        // Errors can come from what Leaf keeps of earlier typesets: when they change, try again without it.
        let known = KnownErrors.load(main: main, root: root)
        var own = KnownErrors.of(issues)
        let leftover = KnownErrors.of(issues.filter(BuildLeftovers.isSource))
        if own != known, !leftover.isEmpty {
            BuildLeftovers.remove(root: root)
            (result, byLatexmk) = await typeset(afresh: true)
            (log, issues) = read(result)
            own = KnownErrors.of(issues)
        }
        if !own.isSubset(of: known), format != nil, FigureCache.isInUse(main: main, root: root, since: started) {
            FigureCache.turnOff(main: main, root: root)
            (result, byLatexmk) = await typeset(afresh: true)
            (log, issues) = read(result)
            let left = KnownErrors.of(issues)
            // One error can hide others, so it is not their number that tells.
            if own.isSubset(of: left) { FigureCache.turnOn(root: root) }
            own = left
        } else if own.isEmpty, !known.isEmpty {
            // Now that the document's own errors are gone, the cache can show whether it was at fault.
            FigureCache.turnOn(root: root)
        }
        // An error of the document's own (in a heading, say) comes back in these files by itself.
        if !own.isEmpty { own.formUnion(leftover) }
        if own != known { KnownErrors.save(own, main: main, root: root) }
        if format == nil {
            Task.detached(priority: .utility) { await PreambleFormat.shared.prepare(main: main, engine: engine, root: root) }
        }

        let pdf = Self.pdf(for: main, in: root)
        // TeX looks in the project folder before the build folder, so a leftover <main>.bbl
        // next to the .tex silently replaces the bibliography Leaf just built.
        let strayBbl = main.deletingPathExtension().appendingPathExtension("bbl")
        if FileManager.default.fileExists(atPath: strayBbl.path) {
            issues.append(CompileIssue(severity: .warning, file: strayBbl.path(inside: root) ?? strayBbl.lastPathComponent,
                                       line: 0, message: "An old \(strayBbl.lastPathComponent) next to your .tex overrides "
                                           + "the bibliography Leaf builds. Rename or delete it to see your references"))
        }
        issues = await located(issues, build: build, root: root, main: relMain)
        // Biber's part still to do at the end means it couldn't run. latexmk tries a failed tool again only when made to.
        if byLatexmk, !issues.contains(where: { $0.severity == .error }), issues.contains(where: { $0.message.contains("(re)run Biber") }) {
            issues.append(CompileIssue(severity: .error, file: "", line: 0, message: "Biber, which makes the bibliography, didn't run, "
                                           + "so citations are missing. Updating it in TeX Live usually helps: sudo tlmgr update --self biber"))
            LeafFolder.remove(stampName, root: root)
        }
        // Written just now (with a second's slack for coarse file times), or left by latexmk as nothing has changed.
        let written = pdf.modificationDate.map { $0 >= started.addingTimeInterval(-1) || byLatexmk && result.ok } ?? false
        let texts = await sources
        if written { Manuscript.keep(texts, for: pdf) }
        // The copy is of the last typeset without errors, made before another can write the PDF.
        let copied = written && !issues.contains { $0.severity == .error }
            && pdfCopy(for: main).path(inside: root).map { BuildOutputs.place(pdf, at: $0, root: root) } ?? false
        return Output(pdf: written ? pdf : nil, copied: copied,
                      issues: CompileIssue.Severity.allCases.flatMap { s in issues.filter { $0.severity == s } },
                      log: result.ok ? log : result.combined + "\n\n" + log,
                      succeeded: result.ok)
    }

    /// How latexmk builds the project in `root`, into its build folder.
    static func latexmkSetup(_ root: URL) -> [String] {
        ProjectRecipe.flags(root) + [
            "-outdir=\(buildDirName)",
            // Run bibtex from the project folder, not from inside the build folder, so that
            // relative paths such as \bibliography{../references} resolve as on Overleaf.
            "-e", "$bibtex_fudge=0",
            // TeX Live lets no program but TeX itself write into a hidden folder such as .leaf
            // (openout_any=p). BibTeX and makeindex write only their own output, beside the .aux
            // and .idx, so they are let through.
            "-e", "$bibtex='env openout_any=a bibtex %O %S'; $makeindex='env openout_any=a makeindex %O -o %D %S'",
        ]
    }

    /// `issues`, TeX's, each at its place in the project, with the bibliography's.
    private static func located(_ issues: [CompileIssue], build: URL, root: URL, main: String) async -> [CompileIssue] {
        let sources = ProjectSources(root: root, main: main), tex = TeXLog.locate(issues, in: sources)
        let bibliography = await Bibliography(build: build, sources: sources) { name in
            let found = await Shell.run("kpsewhich", [name], cwd: root).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return found.isEmpty ? nil : String(textFile: URL(fileURLWithPath: found, relativeTo: root))
        }
        return bibliography?.issues(with: tex) ?? tex
    }

    /// Before a document gets its references another way (`WrittenBibliography`): drop what TeX noted of
    /// them, which the next typeset would trip over. The PDF stays.
    static func forgetReferences(main: URL, root: URL) {
        let build = pdf(for: main, in: root).deletingPathExtension()
        for ext in ["aux", "bbl", "bcf", "blg", "fdb_latexmk", "out", "run.xml"] { try? FileManager.default.removeItem(at: build.appendingPathExtension(ext)) }
    }

    /// How much of the references a `check` has written anew: none, what the `.bib` files say, or
    /// which are cited too.
    enum References { case asTheyAre, written, citedAnew }

    /// What TeX says in one quick pass over `main`, writing no PDF, with what the last typeset
    /// left in the build folder (cross-references, the bibliography). `references`: what to write anew first.
    static func check(main: URL, root: URL, engine: TeXEngine, references: References = .asTheyAre) async -> [CompileIssue] {
        let rel = main.path(inside: root) ?? main.path
        let build = root.appendingPathComponent(buildDirName).appendingPathComponent(main.deletingPathExtension().lastPathComponent)
        let pass = {
            _ = await Shell.run(engine.rawValue, [engine == .xelatex ? "-no-pdf" : "-draftmode", "-interaction=nonstopmode",
                                                  "-file-line-error", "-output-directory=\(buildDirName)", rel],
                                cwd: root, env: TeXLog.environment, background: true)
        }
        if references == .citedAnew { await pass() }                // which lists the citations and the files
        if references != .asTheyAre { await writeBibliography(build: build, root: root) }
        await pass()
        let log = String(texOutput: build.appendingPathExtension("log")) ?? ""
        return await located(TeXLog.issues(in: log), build: build, root: root, main: rel)
    }

    /// Run BibTeX, or Biber for biblatex, on what the last typeset cited.
    private static func writeBibliography(build: URL, root: URL) async {
        let rel = buildDirName + "/" + build.lastPathComponent
        for ext in ["bbl", "bcf"] {                                // which latexmk puts aside after an error
            try? FileManager.default.moveItem(at: build.appendingPathExtension(ext + "-SAVE-ERROR"), to: build.appendingPathExtension(ext))
        }
        let isBiber = String(textFile: build.appendingPathExtension("aux")).map(BibPrinted.isBiblatex) == true
        // REVTeX keeps its notes in a .bib of its own in the build folder.
        let env = TeXLog.environment.merging(["openout_any": "a", "BIBINPUTS": buildDirName + ":"]) { $1 }
        _ = await Shell.run(isBiber ? "biber" : "bibtex", [rel], cwd: root, env: env, background: true)
    }

    /// The page around margin notes (see `NoteMargins`): TeX runs `main`'s preamble once more, and
    /// stops as the document begins.
    static func noteMargins(main: URL, root: URL, engine: TeXEngine) async -> NoteMargins? {
        await probe(NoteMargins.probe + "\\input{\(main.path(inside: root) ?? main.path)}", as: "margins", of: main, root: root, engine: engine).flatMap(NoteMargins.init(log:))
    }

    /// The log of `tex`, run on its own in the project for what TeX says of it, under a job name beside `main`'s.
    static func probe(_ tex: String, as name: String, of main: URL, root: URL, engine: TeXEngine) async -> String? {
        let turn = await FileLock.wait(name, root: root)
        defer { turn?.release() }
        let job = main.deletingPathExtension().lastPathComponent + "-" + name, file = root.appendingPathComponent(buildDirName).appendingPathComponent(job)
        let log = file.appendingPathExtension("log"), source = file.appendingPathExtension("tex")
        try? FileManager.default.removeItem(at: log)
        guard (try? tex.write(textFile: source)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: source) }
        _ = await Shell.run(engine.rawValue, [engine == .xelatex ? "-no-pdf" : "-draftmode", "-interaction=nonstopmode",
                                              "-output-directory=\(buildDirName)", "-jobname=\(job)", buildDirName + "/" + job + ".tex"],
                            cwd: root, env: TeXLog.environment, background: true)
        return String(texOutput: log)
    }
}

/// The errors last seen to be a document's own, not from what Leaf keeps of earlier typesets.
private enum KnownErrors {
    static func of(_ issues: [CompileIssue]) -> Set<String> {
        Set(issues.filter { $0.severity == .error }.map { $0.file + ": " + $0.message })
    }

    private static func name(_ main: URL) -> String { "build/" + main.deletingPathExtension().lastPathComponent + ".errors.json" }
    static func load(main: URL, root: URL) -> Set<String> { LeafFolder.load(Set<String>.self, name(main), root: root) ?? [] }
    static func save(_ errors: Set<String>, main: URL, root: URL) {
        if errors.isEmpty { LeafFolder.remove(name(main), root: root) } else { LeafFolder.save(errors, name(main), root: root) }
    }
}

/// What TeX and its tools wrote for the next pass to read (`.aux`, `.toc`, `.bbl`…). A package that is
/// gone since (biblatex, say) can leave commands there that nothing defines any more, and as TeX stops
/// before it writes them anew, every typeset would fail.
private enum BuildLeftovers {
    static func isSource(of issue: CompileIssue) -> Bool {
        FileNode.buildEndings.contains { issue.file.hasSuffix($0) }
    }

    static func remove(root: URL) {
        let build = root.appendingPathComponent(Compiler.buildDirName)
        guard let files = FileManager.default.enumerator(at: build, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in files {
            if [PreambleFormat.folder, Compiler.buildDirName + "/" + FigureCache.folder].contains(where: { file.path.hasSuffix("/" + $0) }) {
                files.skipDescendants()
            } else if FileNode.isHidden(file) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}

/// The project's own `latexmkrc`, which latexmk runs as a program: it can do anything you can on this
/// Mac, and may come from a coauthor or a download. So it is left out until you have said yes to it,
/// and again whenever it changes.
enum ProjectRecipe {
    private static let key = "trustedLatexmkrc"

    /// What latexmk would run, as a hash; nil if the project has none.
    private static func hash(_ root: URL) -> String? {
        let found = [".latexmkrc", "latexmkrc"].compactMap { try? Data(contentsOf: root.appendingPathComponent($0)) }
        return found.isEmpty ? nil : Snapshot.hash(Data(found.joined()))
    }

    /// The recipe still waiting for your yes, if there is one.
    static func untrusted(_ root: URL) -> String? {
        hash(root).flatMap { (UserDefaults.standard.stringArray(forKey: key) ?? []).contains($0) ? nil : $0 }
    }

    static func trust(_ recipe: String) {
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []) + [recipe], forKey: key)
    }

    /// Your own recipe, for every project, if you have one.
    private static var own: String? {
        [".config/latexmk/latexmkrc", ".latexmkrc"].map { NSHomeDirectory() + "/" + $0 }.first { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whether latexmk follows a recipe here. It may set how TeX runs (its options, where it finds files),
    /// so then latexmk makes every pass: none of Leaf's own (`TypesetCache`).
    static func applies(_ root: URL) -> Bool { own != nil || (hash(root) != nil && untrusted(root) == nil) }

    /// What tells latexmk to leave out an untrusted recipe: read no recipes but your own.
    static func flags(_ root: URL) -> [String] {
        untrusted(root) == nil ? [] : ["-norc"] + (own.map { ["-r", $0] } ?? [])
    }
}

/// Files Leaf itself writes into the project folder: the typeset PDF beside the main .tex, as
/// other TeX editors keep it. Their paths are listed in `.leaf/outputs.json`.
///
/// Sync sends them one way: the copy here is uploaded and always wins; Overleaf's copy is never
/// downloaded, and neither side's is ever deleted by sync (see `SyncEngine`).
enum BuildOutputs {
    private static let file = "outputs.json"

    static func paths(_ root: URL) -> Set<String> { Set((LeafFolder.load([String].self, file, root: root) ?? []).filter(\.staysInside)) }

    /// Treat `rel` as build output from now on.
    static func claim(_ rel: String, root: URL) {
        LeafFolder.exclusively(root) {
            var claimed = paths(root)
            if claimed.insert(rel).inserted { LeafFolder.save(claimed.sorted(), file, root: root) }
        }
    }

    /// Copy `source` to `rel` in `root`, a claimed path, over the last copy, and remove the copies
    /// left at the other claimed paths by typesets of another main file, so the folder holds one PDF:
    /// the latest. A file there that isn't such a copy is left alone. The paths stay claimed, so sync
    /// doesn't bring back a PDF that Overleaf may hold there. Returns whether the copy changed.
    @discardableResult
    static func place(_ source: URL, at rel: String, root: URL) -> Bool {
        claim(rel, root: root)
        guard let data = try? Data(contentsOf: source) else { return false }
        let dest = root.appendingPathComponent(rel)
        let changed = (try? Data(contentsOf: dest)) != data
        if changed { try? data.write(to: dest, options: .atomic) }
        for old in paths(root) where old != rel {
            let copy = root.appendingPathComponent(old)
            guard let kept = try? Data(contentsOf: copy),
                  kept == (try? Data(contentsOf: Compiler.pdf(for: copy, in: root))) else { continue }
            try? FileManager.default.removeItem(at: copy)
        }
        return changed
    }
}

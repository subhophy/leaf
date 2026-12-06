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

    /// Where `compile` leaves the PDF of `main` inside `root`.
    static func pdf(for main: URL, in root: URL) -> URL {
        root.appendingPathComponent(buildDirName)
            .appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
    }

    struct Output {
        let pdf: URL?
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
        func isRoot(_ u: URL) -> Bool {
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { return false }
            return s.contains("\\documentclass")
        }
        if let main = tex.first(where: { $0.lastPathComponent == "main.tex" }), isRoot(main) { return main }
        return tex.first(where: isRoot) ?? tex.first
    }

    static func compile(main: URL, root: URL, engine: TeXEngine) async -> Output {
        let outDir = root.appendingPathComponent(buildDirName)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let relMain = main.path(inside: root) ?? main.path
        let result = await Shell.run("latexmk", [
            engine.latexmkFlag,
            "-interaction=nonstopmode",
            "-file-line-error",
            "-synctex=1",
            "-outdir=\(buildDirName)",
            // Run bibtex from the project folder, not from inside the build folder, so that
            // relative paths such as \bibliography{../references} resolve as on Overleaf.
            "-e", "$bibtex_fudge=0",
            relMain,
        ], cwd: root, env: TeXLog.environment)

        let pdf = Self.pdf(for: main, in: root)
        let build = outDir.appendingPathComponent(main.deletingPathExtension().lastPathComponent)
        let log = read(build.appendingPathExtension("log")) ?? result.combined
        var issues = TeXLog.issues(in: log)
            + (read(build.appendingPathExtension("blg")).map(TeXLog.bibliographyIssues) ?? [])
        // TeX looks in the project folder before the build folder, so a leftover <main>.bbl
        // next to the .tex silently replaces the bibliography Leaf just built.
        let strayBbl = main.deletingPathExtension().appendingPathExtension("bbl")
        if FileManager.default.fileExists(atPath: strayBbl.path) {
            issues.append(CompileIssue(severity: .warning, file: strayBbl.path(inside: root) ?? strayBbl.lastPathComponent,
                                       line: 0, message: "An old \(strayBbl.lastPathComponent) next to your .tex overrides "
                                           + "the bibliography Leaf builds. Rename or delete it to see your references"))
        }
        issues = locate(issues, root: root, main: relMain)
        return Output(pdf: FileManager.default.fileExists(atPath: pdf.path) ? pdf : nil,
                      issues: CompileIssue.Severity.allCases.flatMap { s in issues.filter { $0.severity == s } },
                      log: result.ok ? log : result.combined + "\n\n" + log,
                      succeeded: result.ok)
    }

    /// The errors of one quick pass of TeX over `main`, writing no PDF, with what the last
    /// typeset left in the build folder (cross-references, the bibliography).
    static func errors(main: URL, root: URL, engine: TeXEngine) async -> [CompileIssue] {
        let rel = main.path(inside: root) ?? main.path
        _ = await Shell.run(engine.rawValue, [engine == .xelatex ? "-no-pdf" : "-draftmode", "-interaction=nonstopmode",
                                              "-file-line-error", "-output-directory=\(buildDirName)", rel],
                            cwd: root, env: TeXLog.environment, background: true)
        let log = read(root.appendingPathComponent(buildDirName)
            .appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".log")) ?? ""
        return locate(TeXLog.issues(in: log).filter { $0.severity == .error }, root: root, main: rel)
    }

    private static func read(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
    }

    /// Pin each issue to the characters it is about, in its file as it is now. A path TeX printed
    /// in full that lies in the project becomes relative to it; a runaway argument with no open
    /// file ran to the end of the main one.
    private static func locate(_ issues: [CompileIssue], root: URL, main: String) -> [CompileIssue] {
        var texts: [String: String] = [:]
        return issues.map { issue in
            var issue = issue
            if issue.file.hasPrefix("/"), let rel = URL(fileURLWithPath: issue.file).path(inside: root) { issue.file = rel }
            if issue.file.isEmpty, issue.runaway != nil { issue.file = main }
            guard !issue.file.isEmpty, !issue.file.hasPrefix("/") else { return issue }
            if texts[issue.file] == nil { texts[issue.file] = read(root.appendingPathComponent(issue.file)) }
            return texts[issue.file].map { TeXLog.locate(issue, in: $0) } ?? issue
        }
    }
}

/// Files Leaf itself writes into the project folder: the typeset PDF beside the main .tex, as
/// other TeX editors keep it. Their paths are listed in `.leaf/outputs.json`.
///
/// They are build output, not the project's files: sync never uploads, downloads or deletes them,
/// here or on Overleaf, whatever either side holds at that path.
enum BuildOutputs {
    private static func url(_ root: URL) -> URL { root.appendingPathComponent(".leaf/outputs.json") }

    static func paths(_ root: URL) -> Set<String> {
        guard let d = try? Data(contentsOf: url(root)) else { return [] }
        return Set((try? JSONDecoder().decode([String].self, from: d)) ?? [])
    }

    private static func save(_ paths: Set<String>, _ root: URL) {
        try? FileManager.default.createDirectory(at: url(root).deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(paths.sorted()).write(to: url(root), options: .atomic)
    }

    /// Keep `rel` out of sync from now on.
    static func claim(_ rel: String, root: URL) {
        var claimed = paths(root)
        if claimed.insert(rel).inserted { save(claimed, root) }
    }

    /// Copy `source` to `rel` in `root`, a claimed path.
    static func place(_ source: URL, at rel: String, root: URL) {
        claim(rel, root: root)
        guard let data = try? Data(contentsOf: source) else { return }
        let dest = root.appendingPathComponent(rel)
        if (try? Data(contentsOf: dest)) != data { try? data.write(to: dest, options: .atomic) }
    }
}

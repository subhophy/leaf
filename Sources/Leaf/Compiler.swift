import Foundation

struct CompileIssue: Identifiable, Hashable {
    let id = UUID()
    let file: String
    let line: Int
    let message: String
}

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
        ], cwd: root)

        let pdf = Self.pdf(for: main, in: root)
        let logURL = outDir.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".log")
        let log = (try? String(contentsOf: logURL, encoding: .utf8))
            ?? (try? String(contentsOf: logURL, encoding: .isoLatin1))
            ?? result.combined

        let pdfExists = FileManager.default.fileExists(atPath: pdf.path)
        var issues = parseIssues(log)
        // TeX looks in the project folder before the build folder, so a leftover <main>.bbl
        // next to the .tex silently replaces the bibliography Leaf just built.
        let strayBbl = main.deletingPathExtension().appendingPathExtension("bbl")
        if FileManager.default.fileExists(atPath: strayBbl.path) {
            issues.insert(CompileIssue(file: strayBbl.path(inside: root) ?? strayBbl.lastPathComponent, line: 0,
                                       message: "An old \(strayBbl.lastPathComponent) next to your .tex overrides "
                                              + "the bibliography Leaf builds. Rename or delete it to see your references."),
                          at: 0)
        }
        return Output(pdf: pdfExists ? pdf : nil,
                      issues: issues,
                      log: result.ok ? log : result.combined + "\n\n" + log,
                      succeeded: result.ok)
    }

    /// Parse `-file-line-error` style messages: `./chapter1.tex:42: Undefined control sequence.`
    static func parseIssues(_ log: String) -> [CompileIssue] {
        let re = try! NSRegularExpression(pattern: #"^(.+?\.(?:tex|sty|cls|bib)):(\d+): (.+)$"#,
                                          options: [.anchorsMatchLines])
        let ns = log as NSString
        var seen = Set<String>()
        return re.matches(in: log, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let file = ns.substring(with: m.range(at: 1))
            let line = Int(ns.substring(with: m.range(at: 2))) ?? 0
            let msg = ns.substring(with: m.range(at: 3))
            let key = "\(file):\(line):\(msg)"
            guard seen.insert(key).inserted else { return nil }
            return CompileIssue(file: file.hasPrefix("./") ? String(file.dropFirst(2)) : file,
                                line: line, message: msg)
        }
    }
}

/// Files Leaf itself writes into the project folder: the typeset PDF beside the main .tex, as
/// other TeX editors keep it. Their paths are listed in `.leaf/outputs.json`.
///
/// Leaf only claims a path that is free, so it never replaces a file of yours. A claimed path is
/// not one of the project's files: sync neither uploads nor deletes it. If Overleaf ever has a
/// file at that path, the claim ends and the two are compared like any other file.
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

    /// Copy `source` to `rel` in `root`, unless `rel` holds a file that isn't Leaf's. Returns
    /// false when it was left alone. `taken` is true for paths the project already shares with
    /// Overleaf (even if the file is missing here), which Leaf must not claim either.
    static func place(_ source: URL, at rel: String, root: URL, taken: Bool) -> Bool {
        var claimed = paths(root)
        let dest = root.appendingPathComponent(rel)
        if !claimed.contains(rel) {
            guard !taken, !FileManager.default.fileExists(atPath: dest.path) else { return false }
            claimed.insert(rel)
            save(claimed, root)
        }
        guard let data = try? Data(contentsOf: source) else { return false }
        if (try? Data(contentsOf: dest)) == data { return true }
        return (try? data.write(to: dest, options: .atomic)) != nil
    }

    /// End Leaf's claim on these paths: the files there are now the project's own.
    static func release(_ rels: Set<String>, root: URL) {
        let claimed = paths(root)
        if !claimed.isDisjoint(with: rels) { save(claimed.subtracting(rels), root) }
    }
}

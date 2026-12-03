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
/// pollute the Overleaf repository.
enum Compiler {
    static let buildDirName = ".leaf/build"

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

        let relMain = main.path.replacingOccurrences(of: root.path + "/", with: "")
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

        let pdf = outDir.appendingPathComponent(main.deletingPathExtension().lastPathComponent + ".pdf")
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
            issues.insert(CompileIssue(file: strayBbl.path.replacingOccurrences(of: root.path + "/", with: ""), line: 0,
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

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
/// typeset; the body is typeset exactly as before.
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
        var inputs: [String: FileStamp?]
        var usable: Bool
    }

    private static func recordName(_ main: URL) -> String {
        "build/preamble/" + main.deletingPathExtension().lastPathComponent + ".json"
    }

    /// The record of the format made from the project as it is now, usable or not.
    private static func record(main: URL, root: URL) -> Record? {
        guard let r = LeafFolder.load(Record.self, recordName(main), root: root),
              r.preamble == preamble(of: main), FileStamp.unchanged(r.inputs, in: root) else { return nil }
        return r
    }

    /// The format to typeset `main` with (its `-fmt` name), if one is ready for its preamble.
    static func current(main: URL, engine: TeXEngine, root: URL) -> String? {
        guard engine == .pdflatex, record(main: main, root: root)?.usable == true else { return nil }
        return main.deletingPathExtension().lastPathComponent
    }

    /// The main file up to `\begin{document}` (or mylatexformat's `\endofdump`), where a format stops.
    static func preamble(of main: URL) -> String {
        let text = String(textFile: main) ?? ""
        let plain = TeXChar.uncommented(text) as NSString
        let end = ["\\begin{document}", "\\endofdump"].map { plain.range(of: $0).location }.min() ?? NSNotFound
        return end == NSNotFound ? text : (text as NSString).substring(to: end)
    }

    private var making: Set<URL> = []

    /// Make the format for `main`'s preamble, if there isn't one yet (usable or not), at low priority.
    func prepare(main: URL, engine: TeXEngine, root: URL) async {
        guard engine == .pdflatex, Self.record(main: main, root: root) == nil,
              let rel = main.path(inside: root), making.insert(main).inserted else { return }
        defer { making.remove(main) }
        let stem = main.deletingPathExtension().lastPathComponent
        let dir = root.appendingPathComponent(Self.folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let preamble = Self.preamble(of: main), started = Date().timeIntervalSince1970
        let run = await Shell.run("pdflatex", ["-ini", "-interaction=batchmode", "-recorder", "-jobname=\(stem)",
                                               "-output-directory=\(Self.folder)", "&pdflatex", "mylatexformat.ltx", rel],
                                  cwd: root, background: true)
        let fls = String(textFile: dir.appendingPathComponent(stem + ".fls")) ?? ""
        let inputs = FileStamp.of(Recorded.input.paths(fls).filter { root.resolving($0).standardizedFileURL != main.standardizedFileURL },
                                  in: root)
        let wroteOnlyFormat = Recorded.output.paths(fls).allSatisfy { $0.hasSuffix(".fmt") || $0.hasSuffix(".log") }
        // A file changed while it was read leaves a format of neither version.
        let read = inputs.values.allSatisfy { ($0?.modified ?? 0) < started }
        let usable = run.ok && wroteOnlyFormat && read && !inputs.isEmpty
            && FileManager.default.fileExists(atPath: dir.appendingPathComponent(stem + ".fmt").path)
        LeafFolder.save(Record(preamble: preamble, inputs: inputs, usable: usable), Self.recordName(main), root: root)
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
        guard let record = LeafFolder.load(Record.self, recordName(main), root: root), record.engine == engine.rawValue,
              FileStamp.unchanged(record.toolInputs, in: root), let before = String(textFile: fls) else { return nil }
        let snapshot = written(before, root: root)
        let result = await Shell.run(engine.rawValue, arguments, cwd: root, env: env)
        if written(String(textFile: fls) ?? "", root: root) == snapshot { return result }
        LeafFolder.remove(recordName(main), root: root)
        return nil
    }

    /// What a pass wrote that anything reads again: all but the PDF, SyncTeX's file and the log.
    private static func written(_ fls: String, root: URL) -> [String: Data] {
        let ignored: Set<String> = ["pdf", "gz", "log", "fls", "xdv"]
        return Dictionary(Recorded.output.paths(fls).filter { !ignored.contains(URL(fileURLWithPath: $0).pathExtension) }
            .map { ($0, (try? Data(contentsOf: root.resolving($0))) ?? Data()) }, uniquingKeysWith: { a, _ in a })
    }
}

import Foundation

/// A file or folder of the project moved from one path to another: into another folder, or renamed.
struct FileMove: Codable, Equatable, Sendable {
    let from: String, to: String

    /// Whether it stays in its folder and takes another name.
    var isRename: Bool { (from as NSString).deletingLastPathComponent == (to as NSString).deletingLastPathComponent }

    /// Whether something else of `root` is in its new place. On most Macs `a.tex` and `A.tex` are one file,
    /// so one that only changes the case of its name finds itself there.
    func isTaken(in root: URL) -> Bool {
        func item(_ path: String) -> [FileAttributeKey: Any]? { try? FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path) }
        guard let there = item(to) else { return false }
        guard let mine = item(from) else { return true }
        return [.systemFileNumber, .systemNumber].contains { there[$0] as? NSNumber != mine[$0] as? NSNumber }
    }

    /// Where `path` is after the move, if it moved: it is what moved, or is in it.
    func moved(_ path: String) -> String? {
        path == from ? to : path.hasPrefix(from + "/") ? to + path.dropFirst(from.count) : nil
    }
}

extension [FileMove] {
    /// The moves that give the files `mine` the case that `theirs` have in their names, where nothing else differs.
    init(respelling mine: [String], as theirs: [String]) {
        self = []
        let same = Set(theirs), names = Dictionary(grouping: theirs) { $0.lowercased() }
        for path in mine where !same.contains(path) {
            guard let there = names[path.lowercased()], there.count == 1 else { continue }
            let new = there[0].components(separatedBy: "/")
            // Folder by folder: the files after it in a folder have moved with it.
            for i in new.indices {
                let old = moved(path).components(separatedBy: "/")
                guard old.count == new.count, old[i] != new[i] else { continue }
                append(FileMove(from: old[...i].joined(separator: "/"), to: new[...i].joined(separator: "/")))
            }
        }
    }

    /// Where `path` is after all the moves.
    func moved(_ path: String) -> String { reduce(path) { $1.moved($0) ?? $0 } }

    // The last moves made in a project, in `.leaf/`, whichever copy of Leaf made them: a copy that has
    // a moved file open finds it by them.
    private static var file: String { "moved.json" }
    static func recent(_ root: URL) -> [FileMove] { (LeafFolder.load(Self.self, file, root: root) ?? []).filter { $0.from.staysInside && $0.to.staysInside } }
    func record(_ root: URL) { LeafFolder.save((Self.recent(root) + self).suffix(50), Self.file, root: root) }
}

/// The places in LaTeX sources that name a file (`\input`, `\includegraphics`, …), and how they read
/// once files have moved.
enum FileReferences {
    /// `old` at `range` of `file` becomes `new`.
    struct Edit { let file: String, range: NSRange, old: String, new: String }

    /// The commands whose argument names files, separated by commas, and the endings TeX adds to a name
    /// without one.
    private static let endings: [String: [String]] = {
        let tex = ["tex"], picture = ["pdf", "png", "jpg", "jpeg", "eps", "svg"], bib = ["bib"]
        return ["input": tex, "include": tex, "includeonly": tex, "subfile": tex, "subfileinclude": tex,
                "includegraphics": picture, "includesvg": picture, "includepdf": picture,
                "bibliography": bib, "nobibliography": bib, "addbibresource": bib, "bibliographystyle": ["bst"],
                "usepackage": ["sty"], "RequirePackage": ["sty"], "documentclass": ["cls"], "LoadClass": ["cls"],
                "lstinputlisting": [], "verbatiminput": [], "VerbatimInput": [], "inputminted": []]
    }()
    /// `\name`, its options, for `\inputminted` the language, and the argument.
    private static let command = try! NSRegularExpression(
        pattern: #"\\(?:(inputminted)\s*(?:\[[^\]]*\]\s*)?\{[^{}]*\}|([A-Za-z]+)\*?)\s*(?:\[[^\]]*\]\s*)*\{([^{}]*)\}"#)
    private static let graphicsPath = try! NSRegularExpression(pattern: #"\\graphicspath\s*\{((?:\s*\{[^{}]*\})*)\s*\}"#)

    /// The edits that make `sources` (texts by path, as the files were named before) name the moved files
    /// where they are now. `files` are the project's files before the moves and `main` its main file.
    /// Names count from the project's folder, or from the main file's, and stay as they are where they
    /// still lead to the file.
    static func edits(for moves: [FileMove], in sources: [String: String], files: Set<String>, main: String?) -> [Edit] {
        let mainFolder = main.map(folder) ?? ""
        let plain = sources.mapValues { TeXChar.uncommented($0) as NSString }
        let pictures = plain.values.flatMap { text in
            graphicsPath.matches(in: text as String, range: NSRange(location: 0, length: text.length)).flatMap { m in
                text.substring(with: m.range(at: 1)).split(whereSeparator: { "{}".contains($0) || $0.isWhitespace }).map(String.init)
            }
        }
        return plain.sorted { $0.key < $1.key }.flatMap { file, text in
            command.matches(in: text as String, range: NSRange(location: 0, length: text.length)).flatMap { m -> [Edit] in
                let nameRange = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                guard let endings = endings[text.substring(with: nameRange)] else { return [] }
                // Where a name may count from, before the moves and after.
                var bases = [("", "")]
                if !mainFolder.isEmpty { bases.append((mainFolder, folder(moves.moved(main!)))) }
                let searched = endings.contains("pdf") ? bases.flatMap { b in pictures.map { (join(b.0, $0), join(b.1, $0)) } } : []
                return names(in: m.range(at: 3), of: text).compactMap { range in
                    let name = text.substring(with: range)
                    for (base, newBase) in bases + searched {
                        let path = join(base, name)
                        guard let ending = ([""] + endings.map { "." + $0 }).first(where: { files.contains(path + $0) }) else { continue }
                        let new = moves.moved(path + ending)
                        // An ending TeX adds stays left out, unless the file has one now that it doesn't add.
                        let kept = !ending.isEmpty && endings.contains((new as NSString).pathExtension) ? (new as NSString).deletingPathExtension : new
                        if ([(base, newBase)] + searched).contains(where: { join($0.1, name) + ending == new }) { return nil }     // still leads there
                        // From a folder of \graphicspath, a file is named by where it is in the project.
                        let from = base == mainFolder ? newBase : ""
                        let edit = Edit(file: moves.moved(file), range: range, old: name, new: relative(kept, to: from))
                        return edit.new == name ? nil : edit
                    }
                    return nil
                }
            }
        }
    }

    /// The names, separated by commas, in `range`, without the space around them.
    private static func names(in range: NSRange, of text: NSString) -> [NSRange] {
        var out: [NSRange] = [], start = range.location
        for part in text.substring(with: range).components(separatedBy: ",") {
            let name = part.trimmingCharacters(in: .whitespacesAndNewlines), at = (part as NSString).range(of: name)
            if !name.isEmpty { out.append(NSRange(location: start + at.location, length: at.length)) }
            start += (part as NSString).length + 1
        }
        return out
    }

    private static func folder(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }

    /// `path` from the folder `base`, without `.` and `..`; one that leaves the project keeps its `..`.
    private static func join(_ base: String, _ path: String) -> String {
        var parts: [Substring] = []
        for p in (base + "/" + path).split(separator: "/") where p != "." {
            if p == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(p) }
        }
        return parts.joined(separator: "/")
    }

    private static func relative(_ path: String, to base: String) -> String {
        let to = path.split(separator: "/"), from = base.split(separator: "/")
        let shared = zip(to.dropLast(), from).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: from.count - shared) + to.dropFirst(shared)).joined(separator: "/")
    }
}

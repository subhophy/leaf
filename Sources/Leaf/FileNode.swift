import Foundation

/// A node in the project's file tree. Directories have `children`, files have `nil`.
struct FileNode: Identifiable, Hashable {
    let url: URL
    var children: [FileNode]?

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isDirectory: Bool { children != nil }

    var iconName: String {
        if isDirectory { return "folder" }
        switch url.pathExtension.lowercased() {
        case "tex", "sty", "cls": return "doc.text"
        case "bib": return "books.vertical"
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "eps", "svg": return "photo"
        default: return "doc"
        }
    }

    /// Files we hide from the tree: VCS internals, our own state, and LaTeX build debris.
    static let hiddenNames: Set<String> = [".git", ".leaf", ".DS_Store"]
    static let hiddenExtensions: Set<String> = [
        "aux", "log", "fls", "fdb_latexmk", "synctex.gz", "out", "toc",
        "bbl", "blg", "bcf", "run.xml", "xdv", "nav", "snm",
    ]

    static func isHidden(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if hiddenNames.contains(name) { return true }
        if name.hasSuffix(".synctex.gz") || name.hasSuffix(".run.xml") { return true }
        return hiddenExtensions.contains(url.pathExtension.lowercased())
    }

    /// Recursively scan `url`. Directories first, then files, each alphabetical.
    static func scan(_ url: URL) -> FileNode {
        guard url.isFolderOnDisk == true else { return FileNode(url: url, children: nil) }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        let kids = items
            .filter { !isHidden($0) }
            .map { scan($0) }
            .sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        return FileNode(url: url, children: kids)
    }
}

extension URL {
    /// What is on disk here: nil if nothing, else whether it is a folder.
    var isFolderOnDisk: Bool? {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) ? dir.boolValue : nil
    }

    /// This file's "/"-separated path inside `root`, or nil if it lies outside. Both sides are
    /// compared with symlinks resolved, so a project opened as /tmp/p and a file listed as
    /// /private/tmp/p/main.tex still match. A file that doesn't exist yet is placed by its folder.
    func path(inside root: URL) -> String? {
        func real(_ u: URL) -> [String] { u.standardizedFileURL.resolvingSymlinksInPath().pathComponents }
        let base = real(root)
        let me = FileManager.default.fileExists(atPath: path) ? real(self)
            : real(deletingLastPathComponent()) + [lastPathComponent]
        guard me.count > base.count, Array(me.prefix(base.count)) == base else { return nil }
        return me.dropFirst(base.count).joined(separator: "/")
    }
}

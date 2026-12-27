import CoreServices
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

    /// Files kept out of the tree and out of sync: VCS internals, Leaf's own state, and what TeX
    /// and its tools write beside a document, known by the endings they give it (as in the usual
    /// TeX .gitignore) and by minted's cache folders. No file a person writes ends so: figures
    /// (PDF, EPS, PNG) and style files stay.
    static let hiddenNames: Set<String> = [".git", ".leaf", ".DS_Store"]
    static let buildEndings = [
        ".aux", ".log", ".out", ".fls", ".fdb_latexmk", ".xdv", ".dvi", ".auxlock", ".figlist", ".dpth", ".md5",
        ".synctex", ".synctex.gz", ".synctex(busy)", ".synctex.gz(busy)",
        ".toc", ".lof", ".lot", ".loa", ".lol", ".nav", ".snm", ".vrb", ".thm", ".brf", ".tdo",
        ".bbl", ".blg", ".bcf", ".run.xml", "-blx.bib",
        ".idx", ".ilg", ".ind", ".glo", ".gls", ".glg", ".acn", ".acr", ".alg", ".nlo", ".nls", ".nlg",
        ".pyg", ".pytxcode", ".pdfsync", ".lom", ".maf", ".mtc", ".stc", ".ptc",
    ]

    /// Numbered endings count as their family (minitoc writes .mtc1, .mtc2, … one per chapter).
    static func isHidden(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let family = String(name.reversed().drop(while: \.isNumber).reversed())
        return hiddenNames.contains(url.lastPathComponent) || name.hasPrefix("_minted")
            || buildEndings.contains { name.hasSuffix($0) || family.hasSuffix($0) }
    }

    /// Why a file or folder of a project can't be called `name`, if so: by what Leaf hides and what Overleaf
    /// takes (its `SafePath`, and less than 150 characters).
    static func problem(withName name: String) -> String? {
        if name.hasPrefix(".") || isHidden(URL(fileURLWithPath: "/" + name)) { return "Leaf doesn't show or sync files with such a name." }
        if name.contains(where: { "/\\*".contains($0) }) || name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return "Overleaf doesn't allow /, \\ or * in a name."
        }
        return name.utf16.count < 150 ? nil : "It is too long for Overleaf."
    }

    /// Whether TeX made the build file `url` from one of `documents` (names without `.tex`): it is
    /// named after it (`paper.aux`, `paper-figure0.md5`), or is minted's. Another program's `.log` isn't.
    private static func isOutput(_ url: URL, of documents: Set<String>) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix("_minted") || documents.contains {
            name.hasPrefix($0) && name.dropFirst($0.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
        }
    }

    /// Recursively scan `url`. Directories first, then files, each alphabetical. Build files are
    /// left out, and those of the project's documents flagged hidden on disk too, so Finder shows
    /// the folder as the sidebar does. (Leaf's own TeX runs write into `.leaf/build`; this catches
    /// what other tools leave beside the sources, such as TikZ's externalized figures or another
    /// editor's typesets.) It reads every folder inside, so not on the main thread.
    static func scan(_ url: URL) -> FileNode {
        scan(url, at: url.resolvingSymlinksInPath().path, within: [], documents: [])
    }

    /// `path` is where `url` really is, `folders` the folders it is in, likewise, and `documents` theirs.
    private static func scan(_ url: URL, at path: String, within folders: [String], documents: Set<String>) -> FileNode {
        guard url.isFolderOnDisk == true, !folders.contains(path) else {     // a link back up would never end
            return FileNode(url: url, children: nil)
        }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
        let documents = documents.union(items.filter { $0.pathExtension.lowercased() == "tex" }
            .map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        let kids = items
            .filter { item in
                guard isHidden(item) else { return true }
                if isOutput(item, of: documents) {
                    var flag = URLResourceValues(); flag.isHidden = true
                    var hidden = item; try? hidden.setResourceValues(flag)
                }
                return false
            }
            .map { item in
                let isLink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
                // Named from `url`, as every path in the project is: listed through a link, `item` isn't.
                return scan(url.appendingPathComponent(item.lastPathComponent), at: isLink ? item.resolvingSymlinksInPath().path : path + "/" + item.lastPathComponent,
                            within: folders + [path], documents: documents)
            }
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

    /// When the file last changed; nil if there is none. Read from disk each time (a URL's
    /// resource values are cached).
    var modificationDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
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

extension String {
    /// Whether this relative path stays in the folder it is relative to. Leaf's files in `.leaf/` come
    /// with the project, from whoever made it: a path in them that leads out of it is not followed.
    var staysInside: Bool { !hasPrefix("/") && !split(separator: "/").contains("..") }
}

extension UndoManager {
    /// Write `replacement` over the text file `url`, as a step to undo, if it still reads `current`.
    @MainActor func swap(_ url: URL, from current: String, to replacement: String) {
        guard String(textFile: url) == current, (try? replacement.write(textFile: url)) != nil else { return }
        registerUndo(withTarget: self) { undo in
            MainActor.assumeIsolated { undo.swap(url, from: replacement, to: current) }
        }
    }
}

extension Data {
    /// Write to `url` in one step (never half written), making its folder first if need be.
    func write(creatingFolderTo url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(to: url, options: .atomic)
    }
}

extension FileManager {
    /// A new, empty folder for scratch work (`leaf-<purpose>-<unique>`); the caller removes it.
    /// Should it fail to be made, the first write into it says so.
    func scratchFolder(_ purpose: String) -> URL {
        let url = temporaryDirectory.appendingPathComponent("leaf-\(purpose)-\(UUID().uuidString)")
        try? createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Remove a file of the project for good reason, but not for good: it goes to the Trash (where
    /// a disk has none, it is deleted). Returns where it is now.
    @discardableResult
    func discard(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        if (try? trashItem(at: url, resultingItemURL: &trashed)) == nil { try removeItem(at: url) }
        return trashed as URL?
    }

    /// Remove `folder`, and those it is in as far as `root`, while nothing is left in them.
    func removeEmptyFolders(from folder: URL, below root: URL) {
        var folder = folder
        while folder.path(inside: root) != nil, let left = try? contentsOfDirectory(atPath: folder.path),
              left.allSatisfy({ $0 == ".DS_Store" }), (try? removeItem(at: folder)) != nil {
            folder.deleteLastPathComponent()
        }
    }

    /// Move a file or folder of `root`, making the folders it needs.
    func move(_ move: FileMove, in root: URL) throws {
        let item = root.appendingPathComponent(move.from), place = root.appendingPathComponent(move.to)
        try createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Another case of its own name is taken, to `moveItem`.
        if place.isFolderOnDisk != nil, !move.isTaken(in: root), rename(item.path, place.path) == 0 { return }
        try moveItem(at: item, to: place)
    }

    /// Whether `path` of `root` is there by just this name: on most Macs `a.tex` finds `A.tex` too.
    func holds(_ path: String, in root: URL) -> Bool {
        var folder = root
        for name in path.split(separator: "/").map(String.init) {
            guard (try? contentsOfDirectory(atPath: folder.path))?.contains(name) == true else { return false }
            folder.appendPathComponent(name)
        }
        return true
    }

    /// Copy the files `paths` (relative, "/"-separated) of `source` to the same places in `destination`.
    func copy(_ paths: [String], from source: URL, to destination: URL) throws {
        for p in paths {
            let dst = destination.appendingPathComponent(p)
            try createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try copyItem(at: source.appendingPathComponent(p), to: dst)
        }
    }
}

/// Leaf's own files in a project folder, under `.leaf/` (never synced): settings, sync state,
/// build output, the sync log.
enum LeafFolder {
    static func url(_ root: URL, _ name: String) -> URL { root.appendingPathComponent(".leaf").appendingPathComponent(name) }

    /// A JSON file's value; nil if it is missing or unreadable.
    static func load<T: Decodable>(_ type: T.Type, _ name: String, root: URL) -> T? {
        guard let d = try? Data(contentsOf: url(root, name)) else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }

    /// Save `value` as a JSON file (sorted and indented if `readable`).
    static func save<T: Encodable>(_ value: T, _ name: String, root: URL, readable: Bool = false) {
        let enc = JSONEncoder()
        if readable { enc.outputFormatting = [.prettyPrinted, .sortedKeys] }
        try? enc.encode(value).write(creatingFolderTo: url(root, name))
    }

    static func remove(_ name: String, root: URL) { try? FileManager.default.removeItem(at: url(root, name)) }
}

/// Reports changes in a folder, whoever makes them (FSEvents, coalesced), with the paths of the
/// folders they are in, each ending in "/".
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let callback: @MainActor ([String]) -> Void

    init(url: URL, onChange: @escaping @MainActor ([String]) -> Void) {
        callback = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let w = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            let names = UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count)
            let folders = names.map { String(cString: $0) }
            Task { @MainActor in w.callback(folders) }
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

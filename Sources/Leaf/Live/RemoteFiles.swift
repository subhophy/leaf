import Foundation

/// A project's file tree on Overleaf, as the real-time server hands it out on joining, and kept up to date
/// from what the server says of it afterwards.
struct RemoteFiles: Equatable {
    /// Named as in the addresses an entry is moved and deleted by.
    enum Kind: String { case doc, file, folder }

    struct Entry: Equatable {
        let id: String
        let kind: Kind
        var name: String
        /// The folder it is in; nil for the root folder.
        var folder: String?
        /// Of a file that isn't a doc: its git hash (`Snapshot.gitHash`).
        let hash: String
        /// What tells one upload of such a file from the next.
        var version: String { "\(id) \(hash)" }
    }

    private var entries: [String: Entry] = [:]
    /// The root folder's id.
    private(set) var root: String?

    init() {}

    init(_ project: [String: Any]) {
        guard let top = (project["rootFolder"] as? [[String: Any]])?.first else { return }
        root = top["_id"] as? String
        add(top, .folder, to: nil)
    }

    private mutating func add(_ entry: [String: Any]?, _ kind: Kind, to folder: String?) {
        guard let entry, let id = entry["_id"] as? String else { return }
        entries[id] = Entry(id: id, kind: kind, name: entry["name"] as? String ?? "", folder: folder, hash: entry["hash"] as? String ?? "")
        guard kind == .folder else { return }
        for (list, kind) in [("docs", Kind.doc), ("fileRefs", .file), ("folders", .folder)] {
            for e in entry[list] as? [[String: Any]] ?? [] { add(e, kind, to: id) }
        }
    }

    private func path(_ entry: Entry) -> String? {
        var parts: [String] = [], at = entry
        while let up = at.folder, parts.count < 100 {
            guard let folder = entries[up] else { return nil }        // in a folder that was removed
            parts.append(at.name)
            at = folder
        }
        return at.id == root ? parts.reversed().joined(separator: "/") : nil
    }

    /// The docs and other files, by path.
    var files: [String: Entry] {
        Dictionary(entries.values.compactMap { e in e.kind == .folder ? nil : path(e).map { ($0, e) } }, uniquingKeysWith: { a, _ in a })
            .filter(\.key.staysInside)
    }

    func path(_ id: String) -> String? { entries[id].flatMap(path) }

    func entry(at path: String) -> Entry? {
        guard let name = path.split(separator: "/").last else { return nil }
        return entries.values.first { $0.name == name && self.path($0) == path }
    }

    /// Whether the folder holds no doc or other file, however deep.
    func isEmpty(_ folder: String) -> Bool {
        entries.values.allSatisfy { $0.folder != folder || ($0.kind == .folder && isEmpty($0.id)) }
    }

    /// Follow what the server says; false if it isn't about the files.
    @discardableResult
    mutating func take(_ event: OverleafChannel.Event) -> Bool {
        let a = event.args, id = a.first as? String
        func arg<T>(_ i: Int, _: T.Type) -> T? { a.count > i ? a[i] as? T : nil }
        switch event.name {
        case "reciveNewDoc": add(arg(1, [String: Any].self), .doc, to: id)
        case "reciveNewFile": add(arg(1, [String: Any].self), .file, to: id)
        case "reciveNewFolder": add(arg(1, [String: Any].self), .folder, to: id)
        case "removeEntity": if let id { entries[id] = nil }
        case "reciveEntityRename": if let id, let name = arg(1, String.self) { entries[id]?.name = name }
        case "reciveEntityMove": if let id, let folder = arg(1, String.self) { entries[id]?.folder = folder }
        default: return false
        }
        return true
    }
}

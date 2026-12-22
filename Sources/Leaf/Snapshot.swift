import CryptoKit
import Foundation

/// File hashes of a project tree, keyed by "/"-separated relative path.
enum Snapshot {
    typealias Manifest = [String: String]   // path → SHA-256 hex

    /// Older builds saved Overleaf's side of a conflict as `name.overleaf-conflict.ext`; such
    /// leftover copies are still never uploaded.
    private static let conflictMarker = ".overleaf-conflict."

    static func listFiles(_ root: URL) -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        let prefix = root.standardizedFileURL.path + "/"           // the usual spelling: no syscalls
        for case let url as URL in e {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if FileNode.isHidden(url) { if values?.isDirectory == true { e.skipDescendants() }; continue }
            guard values?.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            guard let rel = p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : url.path(inside: root)
            else { continue }
            if rel.contains(conflictMarker) { continue }
            out.append(rel)
        }
        return out.sorted()
    }

    static func manifest(_ root: URL) -> Manifest {
        var m: Manifest = [:]
        for rel in listFiles(root) {
            if let d = try? Data(contentsOf: root.appendingPathComponent(rel)) { m[rel] = hash(d) }
        }
        return m
    }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// The hash Overleaf's real-time server gives a text: git's, but for counting its UTF-16 units.
    static func textHash(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data("blob \(s.utf16.count)\0".utf8) + Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The hash git gives a file's contents, which Overleaf lists for each file that isn't a text document.
    static func gitHash(_ d: Data) -> String {
        Insecure.SHA1.hash(data: Data("blob \(d.count)\0".utf8) + d).map { String(format: "%02x", $0) }.joined()
    }
}

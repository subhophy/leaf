import Foundation

/// The end of a project's history, as Overleaf's editor reads it to search the whole project: a snapshot,
/// and the changes made since then.
enum ProjectHistory {
    /// The git hash (`Snapshot.gitHash`) of each file, by path. One that was edited since its hash was taken
    /// is left out, and so is one with comments or tracked changes; nil if this isn't a history.
    static func hashes(_ data: Data) -> [String: String]? {
        let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let history = (answer?["chunk"] as? [String: Any])?["history"] as? [String: Any],
              let files = (history["snapshot"] as? [String: Any])?["files"] as? [String: Any],
              let changes = history["changes"] as? [[String: Any]] else { return nil }
        func hash(_ file: Any?) -> String? {
            guard let file = file as? [String: Any], file["rangesHash"] == nil, file["operations"] == nil else { return nil }
            return file["hash"] as? String
        }
        var found = files.compactMapValues(hash)
        for step in changes.flatMap({ $0["operations"] as? [[String: Any]] ?? [] }) {
            guard let path = step["pathname"] as? String else { continue }
            let old = found.removeValue(forKey: path)
            if let file = step["file"] { found[path] = hash(file) }
            else if let new = step["newPathname"] as? String, !new.isEmpty { found[new] = old }    // "": deleted
        }
        return found
    }
}

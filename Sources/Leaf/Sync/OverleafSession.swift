import Foundation

/// The Overleaf session cookie, kept in a file that only your macOS account can read, and left out
/// of backups. It is not in the Keychain because macOS ties a Keychain item to one exact build of
/// an app that has no Apple developer team, so every rebuild of Leaf would ask for your password.
enum OverleafSession {
    /// The Overleaf server, and the domain its pages and cookies belong to.
    static let server = URL(string: "https://www.overleaf.com")!
    static let domain = "overleaf.com"
    /// The session cookie's name there.
    static let cookieName = "overleaf_session2"

    /// Whether `host` (or a cookie's domain) is Overleaf's: overleaf.com or a name under it, not one that only ends alike.
    static func isOverleaf(host: String) -> Bool { ("." + host.lowercased()).hasSuffix("." + domain) }

    /// Whether `url` is a page of Overleaf's, over a secure connection. Every step of the sign-in asks this.
    static func isOverleaf(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" && isOverleaf(host: url.host ?? "") }

    private static let file = PrivateFile(name: "overleaf-session")

    /// The saved cookie; nil when signed out.
    static func load() -> String? { file.load() }
    static func save(_ cookie: String) { file.save(cookie) }
    static func delete() { file.delete() }
}

/// The token for Overleaf's Git integration, kept as the session cookie is. Overleaf ends one after a year.
enum OverleafGitToken {
    /// Where tokens are made.
    static let page = OverleafSession.server.appendingPathComponent("user/settings")
    private static let file = PrivateFile(name: "overleaf-git-token")

    static func load() -> String? { file.load() }
    static func save(_ token: String) { file.save(token) }
}

/// A secret in a file of this copy of Leaf that only your macOS account can read, left out of backups.
private struct PrivateFile {
    let name: String
    private var url: URL { AppCopy.folder.appendingPathComponent(name) }

    func load() -> String? {
        guard let secret = try? String(contentsOf: url, encoding: .utf8), !secret.isEmpty else { return nil }
        return secret
    }

    func save(_ secret: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: AppCopy.folder, withIntermediateDirectories: true)
        delete()                                            // so the file is always created private
        fm.createFile(atPath: url.path, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600])
        var values = URLResourceValues(), url = self.url
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    func delete() { try? FileManager.default.removeItem(at: url) }
}

/// Tells the app you use from other copies of Leaf, such as test builds, which have a bundle id of
/// their own (or none, under `swift run`).
enum AppCopy {
    /// Where this copy keeps its Overleaf sign-in: `Leaf` in Application Support for the app you
    /// use, a folder named after the bundle id for any other, so none can touch your sign-in.
    static let folder: URL = {
        let id = Bundle.main.bundleIdentifier ?? "no bundle"
        let name = id == "local.leaf.editor" ? "Leaf" : "Leaf (\(id))"      // the id in scripts/make-app.sh
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
    }()
}

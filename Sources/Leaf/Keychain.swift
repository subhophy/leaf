import Foundation
import Security

/// Tells the app you use from other copies of Leaf, such as test builds, which have a bundle id of
/// their own (or none, under `swift run`). What belongs to your Overleaf sign-in is named with
/// `suffix`, so other copies have a sign-in of their own and never read, replace or remove yours.
enum AppCopy {
    static let suffix: String = {
        let id = Bundle.main.bundleIdentifier ?? "no bundle"
        return id == "local.leaf.editor" ? "" : " (\(id))"        // as in scripts/make-app.sh
    }()
}

/// Minimal generic-password Keychain wrapper (holds the Overleaf session cookie).
///
/// Each read can make macOS ask for your password (until you choose "Always Allow" for a build
/// it recognises), so an item is read from the Keychain at most once per launch and then served
/// from memory; `save` updates both.
enum Keychain {
    static let service = "Leaf.Overleaf" + AppCopy.suffix

    private static let lock = NSLock()
    private static var cache: [String: String?] = [:]      // account → secret (nil: none or denied)

    static func save(_ secret: String, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(secret.utf8)
        SecItemAdd(add as CFDictionary, nil)
        lock.withLock { cache[account] = .some(secret) }
    }

    static func delete(account: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: service,
                       kSecAttrAccount as String: account] as CFDictionary)
        lock.withLock { cache[account] = .some(nil) }
    }

    static func load(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[account] { return hit }
        let value = read(account: account)
        cache[account] = .some(value)
        return value
    }

    private static func read(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

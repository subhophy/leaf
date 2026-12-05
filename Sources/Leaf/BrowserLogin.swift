import Foundation

/// Sign in to Overleaf with Google (or anything else) in a real Chromium browser, which Google
/// permits, then read just the `overleaf_session2` cookie through the browser's DevTools protocol.
///
/// Leaf starts the browser with a brand-new, temporary profile (`--user-data-dir` in a temp folder)
/// and a local DevTools port, so your normal browser profile, its cookies and history are never
/// touched. When Overleaf shows your project list, Leaf reads the one cookie, closes that window
/// and deletes the temporary profile.
@MainActor
enum BrowserLogin {
    struct Browser { let name: String; let executable: URL }

    static var availableBrowser: Browser? {
        let candidates: [(String, String)] = [
            ("Chrome", "Google Chrome.app/Contents/MacOS/Google Chrome"),
            ("Edge", "Microsoft Edge.app/Contents/MacOS/Microsoft Edge"),
            ("Brave", "Brave Browser.app/Contents/MacOS/Brave Browser"),
            ("Chromium", "Chromium.app/Contents/MacOS/Chromium"),
        ]
        let roots = ["/Applications", NSHomeDirectory() + "/Applications"]
        for (name, rel) in candidates {
            for root in roots {
                let exe = URL(fileURLWithPath: root).appendingPathComponent(rel)
                if FileManager.default.isExecutableFile(atPath: exe.path) { return Browser(name: name, executable: exe) }
            }
        }
        return nil
    }

    static func start(completion: @escaping (Bool) -> Void) {
        Task { completion(await run()) }
    }

    /// Returns true once the session cookie is in the Keychain.
    static func run(timeout: TimeInterval = 600) async -> Bool {
        guard let browser = availableBrowser else { return false }
        let fm = FileManager.default
        let profile = fm.temporaryDirectory.appendingPathComponent("leaf-login-\(UUID().uuidString)")
        let port = Int.random(in: 41000...48999)

        let p = Process()
        p.executableURL = browser.executable
        p.arguments = [
            "--user-data-dir=\(profile.path)",
            "--remote-debugging-port=\(port)",
            "--remote-allow-origins=http://127.0.0.1:\(port)",
            "--no-first-run", "--no-default-browser-check", "--disable-sync",
            "--new-window", OverleafLogin.loginURL.absoluteString,
        ]
        do { try p.run() } catch { return false }
        defer {
            if p.isRunning { p.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { try? FileManager.default.removeItem(at: profile) }
        }

        // 1. Wait for the DevTools endpoint.
        let session = URLSession(configuration: .ephemeral)
        var socketURL: URL?
        for _ in 0..<40 {
            if let (data, _) = try? await session.data(from: URL(string: "http://127.0.0.1:\(port)/json/version")!),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ws = json["webSocketDebuggerUrl"] as? String {
                socketURL = URL(string: ws); break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let socketURL else { return false }
        let socket = session.webSocketTask(with: socketURL)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }

        // 2. Poll: once a tab shows overleaf.com/project the login is complete; then take the cookie.
        var id = 0
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, p.isRunning {
            id += 1
            let targets = try? await call(socket, id: id, method: "Target.getTargets")
            let infos = (targets?["targetInfos"] as? [[String: Any]]) ?? []
            let loggedIn = infos.contains {
                guard let s = $0["url"] as? String, let u = URL(string: s) else { return false }
                return u.host?.hasSuffix("overleaf.com") == true && u.path.hasPrefix("/project")
            }
            if loggedIn {
                id += 1
                let result = try? await call(socket, id: id, method: "Storage.getCookies")
                let cookies = (result?["cookies"] as? [[String: Any]]) ?? []
                if let c = cookies.first(where: { ($0["name"] as? String) == ProjectConfig.cookieAccount
                                                  && (($0["domain"] as? String) ?? "").hasSuffix("overleaf.com") }),
                   let value = c["value"] as? String, !value.isEmpty {
                    Keychain.save(value, account: ProjectConfig.cookieAccount)
                    id += 1
                    _ = try? await call(socket, id: id, method: "Browser.close")
                    return true
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Send one DevTools command and wait for its reply (events are ignored).
    private static func call(_ socket: URLSessionWebSocketTask, id: Int, method: String) async throws -> [String: Any]? {
        let msg = #"{"id":\#(id),"method":"\#(method)"}"#
        try await socket.send(.string(msg))
        for _ in 0..<50 {
            let reply = try await socket.receive()
            let data: Data
            switch reply {
            case .string(let s): data = Data(s.utf8)
            case .data(let d): data = d
            @unknown default: continue
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["id"] as? Int == id else { continue }
            return json["result"] as? [String: Any]
        }
        return nil
    }
}

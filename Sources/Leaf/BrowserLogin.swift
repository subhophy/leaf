import AppKit

/// The one step of a sign-in that has to happen in a real browser.
///
/// Some identity providers refuse embedded web views (Google has, since 2021: "403
/// disallowed_useragent"). Leaf does not disguise its web view to get round that. Instead the
/// sign-in stays in Leaf's own window, and only the provider's pages are shown in a small,
/// chromeless window of an installed Chromium browser, with a profile of its own that only Leaf
/// uses.
/// When the provider sends the browser back to the site, Leaf stops that request before it
/// leaves the browser (DevTools `Fetch` domain), closes the window and hands the URL back, so
/// the site finishes the sign-in in Leaf's window. The browser never holds the site's session.
/// Its profile is kept so that Google can remember this Mac and passkey permissions stick, until
/// `forget()` (Disconnect) deletes it. Sync is left on, so a profile signed in to the browser
/// once can use passkeys kept in Google Password Manager as well as iCloud Keychain ones. Your
/// own browser profile is never touched.
@MainActor
enum BrowserLogin {
    struct Browser { let name: String; let executable: URL }

    /// Hosts that refuse embedded web views; their pages are shown in the browser instead.
    static let browserOnlyHosts = ["accounts.google.com"]

    static func needsBrowser(_ url: URL) -> Bool {
        guard let host = url.host else { return false }
        return browserOnlyHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The browser profile only Leaf's sign-in uses.
    private static let profile = AppCopy.folder.appendingPathComponent("Sign-in Browser", isDirectory: true)

    /// Signs Google out of Leaf's sign-in window by deleting its profile.
    static func forget() { try? FileManager.default.removeItem(at: profile) }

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

    /// Shows `url` in the browser, in a window placed over `frame`, until a page asks for a URL
    /// that `isReturn` accepts. Returns that URL, not loaded; nil if the window was closed, the
    /// task was cancelled or `timeout` passed.
    static func roundTrip(to url: URL, over frame: NSRect, timeout: TimeInterval = 600,
                          until isReturn: @escaping (URL) -> Bool) async -> URL? {
        guard let browser = availableBrowser else { return nil }
        let port = Int.random(in: 41000...48999)
        // Chromium places windows in top-left screen coordinates.
        let top = (NSScreen.screens.first?.frame.maxY ?? frame.maxY) - frame.maxY

        let p = Process()
        p.executableURL = browser.executable
        p.arguments = [
            "--user-data-dir=\(profile.path)",
            "--remote-debugging-port=\(port)",
            "--remote-allow-origins=http://127.0.0.1:\(port)",
            "--no-first-run", "--no-default-browser-check", "--hide-crash-restore-bubble",
            "--window-position=\(Int(frame.minX)),\(Int(top))",
            "--window-size=\(Int(frame.width)),\(Int(frame.height))",
            "--app=\(url.absoluteString)",
        ]
        do { try p.run() } catch { return nil }
        let timer = Task { try await Task.sleep(for: .seconds(timeout)); p.terminate() }
        defer {
            timer.cancel()
            if p.isRunning { p.terminate() }
        }
        return await withTaskCancellationHandler {
            guard let devTools = await DevTools.connect(port: port) else { return nil }
            return try? await devTools.catchNavigation(until: isReturn)
        } onCancel: { p.terminate() }       // closing the browser ends the DevTools socket, and so the wait
    }
}

/// Just enough of Chromium's DevTools protocol for `BrowserLogin`.
@MainActor
private final class DevTools {
    private let socket: URLSessionWebSocketTask
    private var lastId = 0
    private var events: [[String: Any]] = []        // arrived while waiting for a reply

    private init(socket: URLSessionWebSocketTask) { self.socket = socket }

    static func connect(port: Int) async -> DevTools? {
        let session = URLSession(configuration: .ephemeral)
        for _ in 0..<40 {
            if let (data, _) = try? await session.data(from: URL(string: "http://127.0.0.1:\(port)/json/version")!),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ws = (json["webSocketDebuggerUrl"] as? String).flatMap(URL.init(string:)) {
                let socket = session.webSocketTask(with: ws)
                socket.resume()
                return DevTools(socket: socket)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Pauses every page navigation; the first whose URL `isReturn` accepts is cancelled and
    /// returned, and the browser is closed. Other navigations go on as normal.
    func catchNavigation(until isReturn: (URL) -> Bool) async throws -> URL? {
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let targets = try await call("Target.getTargets")
        guard let page = (targets["targetInfos"] as? [[String: Any]])?.first(where: { $0["type"] as? String == "page" }),
              let targetId = page["targetId"] as? String else { return nil }
        let attached = try await call("Target.attachToTarget", ["targetId": targetId, "flatten": true])
        guard let session = attached["sessionId"] as? String else { return nil }
        _ = try await call("Fetch.enable", ["patterns": [["urlPattern": "*", "resourceType": "Document"]]], session: session)

        while true {
            let event = try await nextEvent()
            // Closing the window leaves Chromium running on macOS; the page's session ending says so.
            if event["method"] as? String == "Target.detachedFromTarget",
               (event["params"] as? [String: Any])?["sessionId"] as? String == session { return nil }
            guard event["method"] as? String == "Fetch.requestPaused",
                  let params = event["params"] as? [String: Any],
                  let requestId = params["requestId"] as? String,
                  let url = ((params["request"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
            else { continue }
            if isReturn(url) {
                _ = try await call("Fetch.failRequest", ["requestId": requestId, "errorReason": "Aborted"], session: session)
                _ = try? await call("Browser.close")
                return url
            }
            _ = try await call("Fetch.continueRequest", ["requestId": requestId], session: session)
        }
    }

    /// Sends one command and waits for its reply; events that arrive meanwhile are kept.
    private func call(_ method: String, _ params: [String: Any] = [:], session: String? = nil) async throws -> [String: Any] {
        lastId += 1
        var message: [String: Any] = ["id": lastId, "method": method, "params": params]
        message["sessionId"] = session
        let data = try JSONSerialization.data(withJSONObject: message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        while true {
            let json = try await receive()
            if json["id"] as? Int == lastId { return json["result"] as? [String: Any] ?? [:] }
            if json["method"] != nil { events.append(json) }
        }
    }

    private func nextEvent() async throws -> [String: Any] {
        if !events.isEmpty { return events.removeFirst() }
        while true {
            let json = try await receive()
            if json["method"] != nil { return json }
        }
    }

    private func receive() async throws -> [String: Any] {
        let data: Data
        switch try await socket.receive() {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: data = Data()
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

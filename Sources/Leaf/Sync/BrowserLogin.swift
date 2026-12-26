import AppKit

/// The one step of a sign-in that has to happen in a real browser.
///
/// Some identity providers refuse embedded web views (Google has, since 2021: "403
/// disallowed_useragent"). Leaf does not disguise its web view to get round that. Instead the
/// sign-in stays in Leaf's own window, and only the provider's pages are shown in a small pop-up
/// window of an installed Chromium browser (no tabs, a read-only address bar), with a profile of
/// its own that only Leaf uses. A pop-up rather than an `--app` window: Chromium offers no iCloud
/// Keychain passkeys in app windows (chrome_authenticator_request_delegate.cc, crbug.com/364926914).
/// When the provider sends the browser back to the site, Leaf stops that request before it
/// leaves the browser (DevTools `Fetch` domain), closes the window and hands the URL back, so
/// the site finishes the sign-in in Leaf's window. The browser never holds the site's session.
/// Its profile is kept so that Google can remember this Mac and passkey permissions stick, until
/// `forget()` (Disconnect) deletes it. Your own browser profile is never touched.
@MainActor
enum BrowserLogin {
    struct Browser { let name: String; let app: URL }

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
        let candidates = [("Chrome", "Google Chrome"), ("Edge", "Microsoft Edge"), ("Brave", "Brave Browser"), ("Chromium", "Chromium")]
        for (name, file) in candidates {
            for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
                let app = URL(fileURLWithPath: root).appendingPathComponent(file + ".app")
                if FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/" + file).path) {
                    return Browser(name: name, app: app)
                }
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

        // Opened by the system, as from the Dock, not as a process of Leaf's: macOS puts down to Leaf what that does,
        // and a browser that updates itself then has macOS say that Leaf was prevented from modifying apps.
        let start = NSWorkspace.OpenConfiguration()
        start.createsNewApplicationInstance = true          // beside your own, if that is open
        start.addsToRecentItems = false
        start.arguments = [
            "--user-data-dir=\(profile.path)",
            "--remote-debugging-port=\(port)",
            "--remote-allow-origins=http://127.0.0.1:\(port)",
            "--no-first-run", "--no-default-browser-check", "--disable-sync", "--hide-crash-restore-bubble",
            "--window-position=\(Int(frame.minX)),\(Int(top(of: frame)))",
            "--window-size=\(Int(frame.width)),\(Int(frame.height))",
            "about:blank",
        ]
        guard let pid = try? await NSWorkspace.shared.openApplication(at: browser.app, configuration: start).processIdentifier, pid > 0
        else { return nil }
        let timer = Task { try await Task.sleep(for: .seconds(timeout)); kill(pid, SIGTERM) }
        defer {
            timer.cancel()
            if NSRunningApplication(processIdentifier: pid) != nil { kill(pid, SIGTERM) }
        }
        return await withTaskCancellationHandler {
            guard let devTools = await DevTools.connect(port: port) else { return nil }
            return try? await devTools.catchNavigation(from: url, over: frame, until: isReturn)
        } onCancel: { kill(pid, SIGTERM) }       // closing the browser ends the DevTools socket, and so the wait
    }

    /// Chromium places windows in top-left screen coordinates.
    fileprivate static func top(of frame: NSRect) -> CGFloat {
        (NSScreen.screens.first?.frame.maxY ?? frame.maxY) - frame.maxY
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
        for _ in 0..<120 {                          // up to 30 s: a browser's first start can be slow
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

    /// Opens `url` in a pop-up placed over `frame` (the browser's first, blank window closes) and
    /// pauses every navigation in it; the first whose URL `isReturn` accepts is cancelled and
    /// returned, and the browser is closed. Other navigations go on as normal.
    func catchNavigation(from url: URL, over frame: NSRect, until isReturn: (URL) -> Bool) async throws -> URL? {
        defer { socket.cancel(with: .goingAway, reason: nil) }
        guard let blank = try await pages().first,
              let blankSession = try await attach(blank) else { return nil }
        // A pop-up the way sites open "Sign in with…" windows; the paused navigation starts once
        // Fetch is on, so not one request is missed.
        // Opened short at its place's top, then set to the full place below: it never covers
        // what lies above that place, even before its bounds are set.
        let features = "popup,left=\(Int(frame.minX)),top=\(Int(BrowserLogin.top(of: frame))),"
                     + "width=\(Int(frame.width)),height=\(Int(frame.height / 2))"
        _ = try await call("Runtime.evaluate", ["expression": "window.open('about:blank', '_blank', '\(features)'); 0",
                                                "userGesture": true], session: blankSession)
        var popup: String?
        for _ in 0..<40 where popup == nil {
            popup = try await pages().first { $0 != blank }
            if popup == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        guard let popup, let session = try await attach(popup) else { return nil }
        // window.open sizes the page; this sets the whole window, bars included, to `frame`.
        if let window = try await call("Browser.getWindowForTarget", ["targetId": popup])["windowId"] {
            _ = try await call("Browser.setWindowBounds", ["windowId": window, "bounds": [
                "left": Int(frame.minX), "top": Int(BrowserLogin.top(of: frame)),
                "width": Int(frame.width), "height": Int(frame.height)]])
        }
        _ = try await call("Target.closeTarget", ["targetId": blank])
        _ = try await call("Fetch.enable", ["patterns": [["urlPattern": "*", "resourceType": "Document"]]], session: session)
        // Not awaited: its reply comes only once the navigation commits, and Leaf pauses that below.
        try await send("Page.navigate", ["url": url.absoluteString], session: session)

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

    private func pages() async throws -> [String] {
        let infos = try await call("Target.getTargets")["targetInfos"] as? [[String: Any]] ?? []
        return infos.filter { $0["type"] as? String == "page" }.compactMap { $0["targetId"] as? String }
    }

    private func attach(_ target: String) async throws -> String? {
        try await call("Target.attachToTarget", ["targetId": target, "flatten": true])["sessionId"] as? String
    }

    /// Sends one command without waiting for its reply (which is then skipped).
    private func send(_ method: String, _ params: [String: Any] = [:], session: String? = nil) async throws {
        lastId += 1
        var message: [String: Any] = ["id": lastId, "method": method, "params": params]
        message["sessionId"] = session
        let data = try JSONSerialization.data(withJSONObject: message)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    /// Sends one command and waits for its reply; events that arrive meanwhile are kept.
    private func call(_ method: String, _ params: [String: Any] = [:], session: String? = nil) async throws -> [String: Any] {
        try await send(method, params, session: session)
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

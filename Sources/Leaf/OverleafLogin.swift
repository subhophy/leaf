import AppKit
import SwiftUI
import WebKit

/// Signs in on Overleaf's own login page (email/password, ORCID, institutional SSO) in a small
/// window, then keeps only the `overleaf_session2` cookie, in the Keychain. Leaf never sees your
/// password. The web view uses a throw-away data store.
///
/// Google has refused OAuth inside embedded web views since 2021 ("403 disallowed_useragent").
/// Leaf does not disguise itself to get round that. For Google accounts use `BrowserLogin`
/// (a real Chromium browser), or the alternatives in `GoogleBlockedBanner`.
@MainActor
final class OverleafLogin: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var current: OverleafLogin?      // keep alive while the window is open
    private let window: NSWindow
    private let web: WKWebView
    private let banner: NSHostingView<GoogleBlockedBanner>
    private let completion: (Bool) -> Void
    private var finished = false
    private var urlObservation: NSKeyValueObservation?

    static let loginURL = URL(string: "https://www.overleaf.com/login")!

    static func present(completion: @escaping (Bool) -> Void) {
        if let current { current.window.makeKeyAndOrderFront(nil); return }
        current = OverleafLogin(completion: completion)
    }

    private init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: cfg)
        banner = NSHostingView(rootView: GoogleBlockedBanner(useEmail: {}, useBrowser: nil))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()

        banner.rootView = GoogleBlockedBanner(
            useEmail: { [weak self] in
                self?.banner.isHidden = true
                self?.web.load(URLRequest(url: Self.loginURL))
            },
            useBrowser: BrowserLogin.availableBrowser == nil ? nil : { [weak self] in
                self?.finish(false)
                BrowserLogin.start(completion: completion)
            })
        banner.isHidden = true

        let stack = NSStackView(views: [banner, web])
        stack.orientation = .vertical
        stack.spacing = 0
        window.title = "Sign in to Overleaf"
        window.contentView = stack
        window.isReleasedWhenClosed = false
        window.center()

        web.navigationDelegate = self
        web.uiDelegate = self
        // Heading to Google: it will refuse this web view, so explain the alternatives up front.
        urlObservation = web.observe(\.url, options: [.new]) { [weak self] web, _ in
            let toGoogle = web.url?.host?.hasSuffix("accounts.google.com") == true
            Task { @MainActor in if toGoogle { self?.banner.isHidden = false } }
        }
        web.load(URLRequest(url: Self.loginURL))
        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                               queue: .main) { _ in
            Task { @MainActor in OverleafLogin.current?.finish(false) }
        }
    }

    // Sign-in providers open pop-ups (target=_blank / window.open); keep them in this view.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, let host = url.host,
              host.hasSuffix("overleaf.com"), url.path.hasPrefix("/project") else { return }
        // After a successful login Overleaf lands on /project; that's when the session is real.
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let c = cookies.first(where: { $0.name == ProjectConfig.cookieAccount
                                                 && $0.domain.hasSuffix("overleaf.com") }) else { return }
            Keychain.save(c.value, account: ProjectConfig.cookieAccount)
            Task { @MainActor in self?.finish(true) }
        }
    }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        Self.current = nil
        if window.isVisible { window.close() }
        completion(ok)
    }
}

/// Shown when the login page heads to Google.
struct GoogleBlockedBanner: View {
    var useEmail: () -> Void
    var useBrowser: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Google doesn't allow sign-in inside other apps", systemImage: "exclamationmark.triangle")
                .font(.headline)
            Text(useBrowser != nil
                 ? "Sign in with Google in a private \(BrowserLogin.availableBrowser?.name ?? "browser") window "
                   + "instead; Leaf picks up the Overleaf session when you're done and then deletes that window's data."
                 : "Use your Overleaf email and password instead. If you signed up with Google, Overleaf's "
                   + "“Forgot password” page lets you set one; Google sign-in keeps working on the web.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let useBrowser {
                    Button("Sign In with Google in \(BrowserLogin.availableBrowser?.name ?? "Browser")…", action: useBrowser)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Use Email and Password", action: useEmail)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.yellow.opacity(0.15))
    }
}

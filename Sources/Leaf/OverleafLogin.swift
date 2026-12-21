import AppKit
import SwiftUI
import WebKit

/// Leaf's sign-in window: Overleaf's own login page, so email and password (with Overleaf's own
/// checks, such as its captcha), ORCID and institutional sign-in all work here. Google refuses
/// embedded web views, so its pages alone are shown in a real browser over this window
/// (`BrowserLogin`); Google's answer comes back here and Overleaf finishes the sign-in in this
/// window. Leaf keeps only the `overleaf_session2` cookie, in the Keychain, and never sees a
/// password. The web view uses a throw-away data store.
///
/// While Leaf itself drives the sign-in (following a provider's button, waiting for the browser,
/// finishing on Overleaf), a plain progress cover hides the web pages; any page that needs you
/// is shown.
@MainActor
final class OverleafLogin: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var current: OverleafLogin?      // keep alive while the window is open
    private let window: NSWindow
    private let web: WKWebView
    private let cover = NSHostingView(rootView: SignInCover(state: .page))
    private let completion: (Bool) -> Void
    private var provider: String?                   // e.g. "google": follow its button on the login page
    private var finished = false
    private var browserStep: Task<Void, Never>?
    private let observers = Observers()

    static let loginURL = URL(string: "https://www.overleaf.com/login")!

    /// Opens the sign-in window; with a `provider` ("google", "orcid"…) it goes straight on
    /// through that provider's button on Overleaf's page.
    static func present(provider: String? = nil, completion: @escaping (Bool) -> Void) {
        if let current { current.window.makeKeyAndOrderFront(nil); return }
        current = OverleafLogin(provider: provider, completion: completion)
    }

    private init(provider: String?, completion: @escaping (Bool) -> Void) {
        self.provider = provider
        self.completion = completion
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: cfg)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 720),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()

        let content = NSView()
        for v in [web, cover] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                v.topAnchor.constraint(equalTo: content.topAnchor),
                v.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        window.title = "Sign in to Overleaf"
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.center()
        show(provider == nil ? .page : .working("Opening sign-in…"))

        web.navigationDelegate = self
        web.uiDelegate = self
        web.load(URLRequest(url: Self.loginURL))
        window.makeKeyAndOrderFront(nil)
        observers.observe(NSWindow.willCloseNotification, object: window) { _ in
            OverleafLogin.current?.finish(false)
        }
    }

    private func show(_ state: SignInCover.State) {
        cover.rootView = SignInCover(state: state, cancel: { [weak self] in self?.backToPage() })
        cover.isHidden = state == .page
    }

    /// Stops what Leaf was doing and shows Overleaf's login page, to sign in another way.
    private func backToPage() {
        browserStep?.cancel()
        browserStep = nil
        provider = nil
        show(.page)
        web.load(URLRequest(url: Self.loginURL))
    }

    // Sign-in providers open pop-ups (target=_blank / window.open); keep them in this view.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    /// A step to a provider that refuses web views goes to the browser; this window waits for the
    /// browser's first request back to Overleaf, then makes it itself.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.targetFrame?.isMainFrame != false,    // not an embedded frame of a page
              let url = navigationAction.request.url, BrowserLogin.needsBrowser(url) else {
            decisionHandler(.allow); return
        }
        decisionHandler(.cancel)
        guard let browser = BrowserLogin.availableBrowser else { show(.noBrowser); return }
        show(.working("Continue in the \(browser.name) window. It closes by itself when you're done."))
        browserStep = Task { [weak self, window] in
            let back = await BrowserLogin.roundTrip(to: url, over: window.frame) { $0.host?.hasSuffix("overleaf.com") == true }
            guard let self, !Task.isCancelled else { return }
            self.browserStep = nil
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            if let back {
                self.show(.working("Finishing sign-in…"))
                self.web.load(URLRequest(url: back))
            } else {
                self.backToPage()                   // the browser window was closed
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard browserStep == nil, let url = webView.url else { return }
        let onOverleaf = url.host?.hasSuffix("overleaf.com") == true
        if onOverleaf, url.path.hasPrefix("/project") { takeSession(); return }
        if let provider, onOverleaf, url.path.hasPrefix("/login") {
            self.provider = nil                     // once
            let click = "(b => { b?.click(); return !!b })(document.querySelector('a[href*=\"/auth/\(provider)\"]'))"
            webView.evaluateJavaScript(click) { [weak self] found, _ in
                if found as? Bool != true { self?.show(.page) }     // no such button: let the page show
            }
            return
        }
        show(.page)                                 // a page that needs you
    }

    /// A page that failed to load is shown, unless Leaf cancelled it to go to the browser.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let cancelled = (error as? URLError)?.code == .cancelled || (error as NSError).code == 102  // 102: policy change
        if browserStep == nil, !cancelled { show(.page) }
    }

    /// After a successful sign-in Overleaf lands on /project; that's when the session is real.
    private func takeSession() {
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let c = cookies.first(where: { $0.name == ProjectConfig.cookieAccount
                                                 && $0.domain.hasSuffix("overleaf.com") }) else { return }
            Keychain.save(c.value, account: ProjectConfig.cookieAccount)
            Task { @MainActor in self?.finish(true) }
        }
    }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        browserStep?.cancel()
        Self.current = nil
        if window.isVisible { window.close() }
        completion(ok)
    }
}

/// What covers Overleaf's page while Leaf drives the sign-in, or when Google can't be used.
struct SignInCover: View {
    enum State: Equatable { case page, working(String), noBrowser }
    var state: State
    var cancel: () -> Void = {}

    var body: some View {
        VStack(spacing: 14) {
            switch state {
            case .page:
                EmptyView()
            case .working(let message):
                ProgressView()
                Text(message).foregroundStyle(.secondary)
                Button("Sign In Another Way", action: cancel).buttonStyle(.link)
            case .noBrowser:
                Image(systemName: "globe").font(.largeTitle).foregroundStyle(.secondary)
                Text("Google signs in only in a browser, and Leaf uses Chrome, Edge, Brave or Chromium "
                     + "for that step.")
                Text("Or sign in with your Overleaf email and password. If you signed up with Google, "
                     + "“Forgot password” on Overleaf's page sets one; Google sign-in keeps working too.")
                    .foregroundStyle(.secondary)
                Button("Use Email and Password", action: cancel).keyboardShortcut(.defaultAction)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

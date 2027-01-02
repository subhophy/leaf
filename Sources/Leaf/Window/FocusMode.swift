import AppKit

/// Focus Mode (View menu), in every view and window alike: everything Leaf has on the title bar, the title and the
/// window's buttons, fades out where it stands, and shows for a while when the pointer comes to the bar. Nothing is
/// laid out for it, so nothing moves; the fades are Core Animation's, whatever else goes on. Everything the bar does is
/// in the menu bar too.
@MainActor final class FocusMode {
    nonisolated static let key = "titlebarFocus"

    /// How long the bar still shows once the pointer has come to rest on it, and once it has left.
    private static let rest: TimeInterval = 1, leave: TimeInterval = 0.25

    /// The bar's controls (off it in full screen) and pills, and the haze under it, which is there for them.
    private static let own = NSHashTable<NSView>.weakObjects()
    static func add(_ view: NSView) { own.add(view) }

    private weak var window: NSWindow?
    private let observers = Observers()
    private var typing: NSKeyValueObservation?, hides: Timer?
    private var isOn = false, shows = true

    init(_ window: NSWindow) {
        self.window = window
        // The system makes its title anew, and controls come with a view.
        for name in [Notification.Name.titlebarTitleMoved, .titlebarControlsMoved, .titlebarPaperMoved] {
            observers.observe(name, object: window, queue: nil) { [weak self] _ in self?.apply(animated: false) }
        }
        // Typing starts on the bar: Go to Page… in a menu, or the Tab key.
        typing = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self, self.isTyping { self.show(for: Self.rest) } }
        }
    }

    deinit { hides?.invalidate() }

    func turn(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        hides?.invalidate()
        shows = !on
        apply(animated: animated)
    }

    /// The pointer moved on the bar, or left it.
    func pointerMoved(away: Bool) {
        if !away || shows { show(for: away ? Self.leave : Self.rest) }
    }

    private func show(for time: TimeInterval) {
        guard isOn else { return }
        if !shows { shows = true; apply(animated: true) }
        hides?.invalidate()
        // (In the run loop's default mode: not while a menu is open.)
        hides = Timer.scheduledTimer(withTimeInterval: time, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func hide() {
        guard isOn else { return }
        guard !isInUse else { return show(for: Self.leave) }
        shows = false
        apply(animated: true)
    }

    /// Whether the bar is still needed: something is pressed or dragged, a popover is open, or it is typed in.
    private var isInUse: Bool {
        NSEvent.pressedMouseButtons != 0 || isTyping
            || window?.childWindows?.contains { $0.isVisible && $0.className.contains("Popover") } == true
    }

    /// Whether a control on the bar has the keyboard.
    private var isTyping: Bool {
        guard let view = window?.firstResponder as? NSView else { return false }
        return Self.own.allObjects.contains { view.isDescendant(of: $0) }
    }

    private func apply(animated: Bool) {
        guard let window else { return }
        for v in Self.own.allObjects where v.window === window { v.fade(shown: shows, animated: animated) }
        // The system's own: the window's buttons, and the parts of the bar that hold the title and the control before it.
        // (The rest isn't Leaf's, such as what macOS shows while the window is shared.) In full screen they are on a bar
        // of the system's, which comes and goes by itself.
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        let bar = buttons.first?.superview
        let parts = [TitlebarTitle.of(window).field, TitlebarBacking.mark(in: window)].compactMap { v in
            v.flatMap { sequence(first: $0, next: \.superview).first { $0.superview === bar } }
        }
        let shown = shows || window.styleMask.contains(.fullScreen)
        for v in Set(buttons + parts) { v.fade(shown: shown, animated: animated) }
    }
}

extension NSView {
    /// Shows or hides the view in place, in Focus Mode's time. (`@objc`, for a view with more to fade: `TitlebarHaze`.)
    @objc func fade(shown: Bool, animated: Bool) {
        // (The window's buttons all but gone: with them at 0, macOS lays the title out over their place.)
        let alpha: CGFloat = shown ? 1 : self is NSButton ? 0.001 : 0
        guard alphaValue != alpha else { return }
        wantsLayer = true
        if animated { layer?.fade(to: Float(alpha), from: Float(alphaValue), shown: shown) }
        alphaValue = alpha
    }
}

extension CALayer {
    /// Animates the opacity as the bar is `shown` (quickly) or goes (at ease). Its value is the caller's to set.
    func fade(to alpha: Float, from now: Float, shown: Bool) {
        let fade = CABasicAnimation(keyPath: "opacity")
        // (From where it is, turned round half way.)
        fade.fromValue = animation(forKey: "fade") == nil ? now : presentation()?.opacity
        fade.toValue = alpha
        fade.fillMode = .backwards                      // from the very first frame, or where it ends flashes
        fade.duration = shown ? 0.15 : 0.3
        fade.timingFunction = CAMediaTimingFunction(name: shown ? .easeOut : .easeInEaseOut)
        add(fade, forKey: "fade")
    }
}

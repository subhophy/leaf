import AppKit
import Combine
import SwiftUI

/// Title bar with no backing of its own and no separator line or shadow under it, so the area
/// under the traffic lights is exactly the editor's background at every transparency.
/// (Every window's toolbar, which sets the bar's height, is `TitlebarToolbar`.)
struct TitlebarClear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarSeparatorStyle = .none        // no line or shadow under the toolbar
        }
    }
}

/// Whether a scroll view's content is scrolled up under the title bar's controls (`scrolled`),
/// published only when that changes. While it is, the title bar gives way: its controls float
/// on glass over the content (`titlebarFloating`); at rest the bar is plain, all one colour.
/// The controls are centred in the bar (the scroll view's top inset), so content scrolled by less
/// than the room below them, or pulled down past the top by the elastic edge, is clear of them.
@MainActor
final class TitlebarScroll: ObservableObject {
    @Published private(set) var scrolled = false
    /// The content runs under a title bar (none in Focus Mode's PDF).
    var titled = true { didSet { if titled != oldValue { update() } } }
    private weak var clip: NSClipView?
    private let observers = Observers()

    /// Watches `scrollView` (every scroll, zoom or resize moves its clip view's bounds).
    func watch(_ scrollView: NSScrollView?) {
        let now = scrollView?.contentView
        if now !== clip {
            clip = now
            observers.removeAll()
            if let now {
                now.postsBoundsChangedNotifications = true
                observers.observe(NSView.boundsDidChangeNotification, object: now) { [weak self] _ in self?.update() }
            }
        }
        update()
    }

    private func update() {
        let now = titled && clip?.enclosingScrollView.map {
            $0.scrolledFromTop >= max(1, ($0.contentInsets.top - TitlebarHover.size.height) / 2)
        } == true
        if scrolled != now { scrolled = now }
    }
}

extension View {
    /// The title bar controls in this view float while content is scrolled under them in any of
    /// `scrolls`, on light glass (`light`, over pages) or in the window's own appearance.
    func titlebarFloats(over scrolls: [TitlebarScroll], light: Bool = false) -> some View {
        modifier(TitlebarFloats(scrolls: scrolls, light: light))
    }
}

private struct TitlebarFloats: ViewModifier {
    let scrolls: [TitlebarScroll]
    let light: Bool
    @State private var floating = false

    func body(content: Content) -> some View {
        content
            .environment(\.titlebarFloating, floating)
            .environment(\.titlebarFloatsLight, light)
            .onAppear(perform: update)
            // After the change: `@Published` announces a change before making it.
            .onReceive(Publishers.MergeMany(scrolls.map(\.$scrolled)).receive(on: DispatchQueue.main)) { _ in update() }
    }

    private func update() {
        let now = scrolls.contains { $0.scrolled }
        if floating != now { withAnimation(TitlebarGlass.animation) { floating = now } }
    }
}

/// Glass under what the system draws on the title bar, the window buttons and the title, as the
/// controls float (`titlebarFloats`): the same pills as theirs, coming and going with them. The
/// pills lie under everything on the bar, in the window's own appearance (the system draws the
/// title in it). The buttons get one only where they are over the content (`buttons`), not over
/// the sidebar.
struct TitlebarBacking: NSViewRepresentable {
    var buttons: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) {
        let floating = context.environment.titlebarFloating
        v.show(buttons: buttons && floating, title: floating)
    }

    final class Anchor: NSView {
        private let buttonsPill = Pill(), titlePill = Pill()
        private let observers = Observers()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.removeAll()
            guard let w = window else { [buttonsPill, titlePill].forEach { $0.removeFromSuperview() }; return }
            // The title moves with the sidebar and the toolbar; the hosts announce each move.
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification, .titlebarControlsMoved] {
                observers.observe(name, object: w) { [weak self] _ in self?.place() }
            }
        }

        func show(buttons: Bool, title: Bool) {
            place()
            buttonsPill.shown = buttons
            titlePill.shown = title
        }

        /// Each pill as tall as a control and centred on what it backs, a control's inset wider.
        private func place() {
            guard let w = window, !w.styleMask.contains(.fullScreen),
                  let bar = w.standardWindowButton(.closeButton)?.superview else { return }
            func pill(_ p: Pill, around r: NSRect?) {
                guard let r else { p.isHidden = true; return }
                if p.superview !== bar { bar.addSubview(p, positioned: .below, relativeTo: nil) }
                let h = TitlebarHover.size.height, inset = (h - 16) / 2
                p.frame = NSRect(x: r.minX - inset, y: r.midY - h / 2, width: r.width + 2 * inset, height: h).integral
                p.isHidden = false
            }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { w.standardWindowButton($0) }.map { bar.convert($0.bounds, from: $0) }
            pill(buttonsPill, around: buttons.isEmpty ? nil : buttons.reduce(buttons[0]) { $0.union($1) })
            pill(titlePill, around: TitleMenu.titleField(in: w).map { t in
                var r = bar.convert(t.bounds, from: t)
                r.size.width = min(t.attributedStringValue.size().width, r.width)
                return r
            })
        }
    }

    /// A capsule of glass that fades in and out on the controls' spring.
    final class Pill: NSView {
        private let glass: NSView

        override init(frame: NSRect) {
            if #available(macOS 26.0, *) {
                glass = NSGlassEffectView()
            } else {
                let v = NSVisualEffectView()
                v.material = .hudWindow
                v.blendingMode = .withinWindow
                v.state = .active
                glass = v
            }
            super.init(frame: frame)
            glass.autoresizingMask = [.width, .height]
            addSubview(glass)
            alphaValue = 0
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            if #available(macOS 26.0, *) { (glass as? NSGlassEffectView)?.cornerRadius = bounds.height / 2 }
            else { glass.wantsLayer = true; glass.layer?.cornerRadius = bounds.height / 2; glass.layer?.masksToBounds = true }
        }

        var shown = false {
            didSet {
                guard shown != oldValue else { return }
                NSAnimationContext.runAnimationGroup { c in
                    c.duration = 0.3
                    c.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    animator().alphaValue = shown ? 1 : 0
                }
            }
        }
    }
}

extension NSScrollView {
    /// Make room for the window's title bar: content still scrolls up under the bar, but at rest
    /// the top of the document sits just below it instead of snapping back under it. The top
    /// inset is exactly the part of `area` (the view this scroll view fills) that the bar covers,
    /// so it holds for any window size, full screen, page size or zoom; call it on every layout.
    /// A view resting at the top stays at the top. (AppKit's automatic insets don't apply here:
    /// the panes run under a see-through title bar.) Without a title bar of its own (`titled`
    /// false), the content rests at the area's top edge.
    func fitUnderTitlebar(_ area: NSView, titled: Bool = true) {
        guard let w = area.window else { return }
        let covered = titled ? max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY) : 0
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - covered) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = covered
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// Resting at the top, to within a point on screen (the clip view's units are the document's,
    /// scaled by any zoom).
    var isAtTop: Bool { abs(scrolledFromTop) < 1 }

    /// How far the content is scrolled up from its resting place at the top, in points on screen;
    /// negative while it is pulled down past it (the elastic edge).
    var scrolledFromTop: CGFloat {
        let pointsPerUnit = contentView.bounds.height > 0 ? contentView.frame.height / contentView.bounds.height : 1
        let down = contentView.bounds.origin.y - topRest.y
        return (contentView.isFlipped ? down : -down) * pointsPerUnit
    }

    /// Where the clip view settles at the very top, after the elastic edge lets go.
    var topRest: NSPoint {
        var b = contentView.bounds
        b.origin.y = contentView.isFlipped ? -1e7 : 1e7
        return contentView.constrainBoundsRect(b).origin
    }

    func scrollToTop() {
        contentView.scroll(to: topRest)
        reflectScrolledClipView(contentView)
    }
}

/// Reports the height of the window's title bar (with its toolbar), and keeps it current as
/// the window resizes or enters and leaves full screen.
struct TitlebarHeight: NSViewRepresentable {
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) {
        v.report = { h in if abs(h - height) > 0.5 { height = h } }
        v.measure()
    }

    final class Probe: NSView {
        var report: ((CGFloat) -> Void)?
        private let observers = Observers()
        /// The bar also changes without the window resizing: when its toolbar changes.
        private var layoutRect: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            observers.removeAll()
            layoutRect = nil
            guard let w = window else { return }
            layoutRect = w.observe(\.contentLayoutRect) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.measure() }
            }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                observers.observe(name, object: w) { [weak self] _ in
                    self?.measure()
                }
            }
            measure()
        }

        func measure() {
            DispatchQueue.main.async { [weak self] in        // never change state during a view update
                guard let self, let w = self.window else { return }
                self.report?(max(0, w.frame.height - w.contentLayoutRect.height))
            }
        }
    }
}

/// Makes the hosting window non-opaque while the look is see-through, so the panes' material
/// shows the desktop behind the window.
struct WindowClearBackground: NSViewRepresentable {
    var look: Look
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let clear = look.isClear
        DispatchQueue.main.async {                       // the window is attached after creation
            guard let w = v.window else { return }
            w.isOpaque = !clear
            w.backgroundColor = clear ? .clear : .windowBackgroundColor
        }
    }
}

/// The one surface behind both panes: the theme's colour, part see-through over the blurred
/// desktop when the look is clear.
///
/// The blur is the system's own material at full strength, and the background setting only sets
/// how much theme colour lies over it. (A window-server blur at a chosen radius was tried: when
/// anything behind the window changed, the server re-blurred just a rectangle around the change,
/// which then showed as a sharp-edged smudge for seconds. The material updates as a whole.)
struct PaneBackground: View {
    var look: Look

    var body: some View {
        let colour = Color(nsColor: look.palette.background)
        if look.isClear {
            ZStack {
                MaterialBackground(dark: look.palette.isDark)
                colour.opacity(look.paneOpacity)
            }
        } else {
            colour
        }
    }
}

/// A standard macOS material (NSVisualEffectView) blurring the desktop behind the window, for
/// the content layer. Apple's guidelines keep Liquid Glass for controls and navigation; content
/// such as the editor uses materials instead.
struct MaterialBackground: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        // .sidebar is the most see-through of the standard materials; .underWindowBackground
        // renders nearly opaque grey on macOS 26.
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .active                // the same in background windows as in the key window
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // match the theme's text colours
    }
}

extension View {
    /// No toolbar backing (macOS 15+): content shows through, and on macOS 26 the toolbar's
    /// controls float on Liquid Glass over it with the system's scroll edge effect. In full
    /// screen the toolbar strip, which macOS draws solid, slides in only on hover.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }

    /// The window's title, or none (macOS 15+): the window keeps its name in the Window menu.
    @ViewBuilder func windowTitle(shown: Bool) -> some View {
        if #available(macOS 15.0, *) {
            self.toolbar(removing: shown ? nil : .title)
        } else {
            self
        }
    }

    /// Liquid Glass on macOS 26 and later, else the regular material, for floating controls.
    @ViewBuilder func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}

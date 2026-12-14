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
    /// `scrolls`.
    func titlebarFloats(over scrolls: [TitlebarScroll]) -> some View {
        modifier(TitlebarFloats(scrolls: scrolls))
    }
}

private struct TitlebarFloats: ViewModifier {
    let scrolls: [TitlebarScroll]
    @State private var floating = false

    func body(content: Content) -> some View {
        content
            .environment(\.titlebarFloating, floating)
            .onAppear(perform: update)
            .onChange(of: scrolls.map(ObjectIdentifier.init)) { update() }   // another pane or file
            // After the change: `@Published` announces a change before making it.
            .onReceive(Publishers.MergeMany(scrolls.map(\.$scrolled)).receive(on: DispatchQueue.main)) { _ in update() }
    }

    private func update() {
        let now = scrolls.contains { $0.scrolled }
        if floating != now { withAnimation(TitlebarGlass.animation) { floating = now } }
    }
}

/// The pill under what leads the title bar while its controls float (`titlebarFloats`): the
/// title, which the system draws, and the controls after it (`TitlebarPlacement.afterTitle`), on
/// one pill, as a group of controls is. It is the same pill as theirs (`TitlebarGlass`), lying
/// under everything on the bar. (The window buttons keep the system's own look, with no pill.)
struct TitlebarBacking: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) {
        v.float(context.environment.titlebarFloating)
    }

    final class Anchor: NSView {
        private let floating = TitlebarFloat(), keyState = TitlebarWindow()
        private lazy var pill: NSHostingView<Pill> = {
            let v = NSHostingView(rootView: Pill(state: floating, window: keyState))
            v.sizingOptions = []                  // sized to what it backs, not to its content
            return v
        }()
        private let observers = Observers()
        /// The system's title views, which change size by themselves (the document icon shows
        /// beside the name when you point at it or click it).
        private var titleViews: [NSView] = [], titleChanges: [NSKeyValueObservation] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.removeAll()
            guard let w = window else { pill.removeFromSuperview(); titleViews = []; titleChanges = []; return }
            keyState.watch(w)                     // in the title bar SwiftUI takes it as inactive
            // What it backs moves with the sidebar and the toolbar; the hosts announce each move.
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification, .titlebarControlsMoved] {
                observers.observe(name, object: w) { [weak self] _ in self?.place() }
            }
            place()
        }

        /// As a host's controls do (`TitlebarHost.Host.float`): light glass, and the title in dark
        /// ink on it.
        func float(_ on: Bool) {
            place()
            guard floating.on != on else { return }
            let appearance = on ? NSAppearance(named: .aqua) : nil
            pill.appearance = appearance
            if let w = window { TitleMenu.titleField(in: w)?.appearance = appearance }
            DispatchQueue.main.async { [floating] in
                withAnimation(TitlebarGlass.animation) { floating.on = on }
            }
        }

        /// A control's height, centred in the bar, from the ink of the first thing it backs to
        /// the ink of the last, with the room an icon has in its control on either side. What it
        /// backs is whatever shows of the title (its name, and the document icon while that is
        /// shown) and the controls after it.
        private func place() {
            guard let w = window, let bar = w.standardWindowButton(.closeButton)?.superview else { return }
            func local(_ v: NSView) -> NSRect { bar.convert(v.bounds, from: v) }
            let icon = (TitlebarHover.size.width - TitlebarHover.glyph.width) / 2
            let field = TitleMenu.titleField(in: w), documentIcon = w.standardWindowButton(.documentIconButton)
            watchTitle([field, documentIcon].compactMap { $0 })
            var ink: [NSRect] = []
            if let t = field {
                var r = local(t)
                r.size.width = min(t.attributedStringValue.size().width, r.width)
                ink.append(r)
            }
            if let d = documentIcon, !d.isHiddenOrHasHiddenAncestor, d.alphaValue > 0, d.bounds.width > 0 {
                ink.append(local(d))
            }
            ink += bar.subviews.compactMap { $0 as? any TitlebarLayer }
                .filter { $0.placement == .afterTitle && $0.frame.width > 0 }
                .map { $0.frame.insetBy(dx: TitlebarHover.textInset, dy: 0) }
            guard let minX = ink.map(\.minX).min().map({ $0 - icon }),
                  let maxX = ink.map(\.maxX).max().map({ $0 + icon }) else {
                pill.isHidden = true; return
            }
            if pill.superview !== bar { bar.addSubview(pill, positioned: .below, relativeTo: nil) }
            let h = TitlebarHover.size.height
            pill.frame = bar.backingAlignedRect(NSRect(x: minX, y: bar.bounds.midY - h / 2, width: maxX - minX, height: h),
                                                options: .alignAllEdgesNearest)
            pill.isHidden = false
        }

        /// Places the pill again whenever one of the title's views moves, resizes, shows or hides.
        private func watchTitle(_ views: [NSView]) {
            guard views.map(ObjectIdentifier.init) != titleViews.map(ObjectIdentifier.init) else { return }
            titleViews = views
            // After the change, never inside the system's own layout of the title.
            let replace = { [weak self] in DispatchQueue.main.async { self?.place() } }
            titleChanges = views.flatMap { v in [
                v.observe(\.frame) { _, _ in replace() },
                v.observe(\.isHidden) { _, _ in replace() },
                v.observe(\.alphaValue) { _, _ in replace() },
            ] }
        }
    }

    /// The pill itself: nothing but the controls' own glass.
    struct Pill: View {
        @ObservedObject var state: TitlebarFloat
        let window: TitlebarWindow
        var body: some View {
            Color.clear.modifier(TitlebarGlass()).environment(\.titlebarFloating, state.on)
                .modifier(TitlebarActive(window: window))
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
    /// false), the content rests at the area's top edge. Content scrolled under the bar stays
    /// sharp, text and pages alike: the bar's controls float over it on glass
    /// (`titlebarFloats`).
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


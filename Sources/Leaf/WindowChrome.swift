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

/// The pill under what leads the title bar while the first pane's controls float
/// (`titlebarFloats`): the window buttons (where they are over the content, `buttons`, not over
/// the sidebar), the sidebar button (`TitlebarBacking.Mark`), the title, which the system draws,
/// and the controls after it (`TitlebarPlacement.afterTitle`), all on one pill, as a group of
/// controls is. It is the same pill as theirs (`TitlebarGlass`), lying under everything on the
/// bar; floating light (`titlebarFloatsLight`, over pages), the title takes dark ink with it.
struct TitlebarBacking: NSViewRepresentable {
    var buttons: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) {
        v.buttons = buttons
        v.float(context.environment.titlebarFloating, light: context.environment.titlebarFloatsLight)
    }

    /// Marks a title bar control that leads the bar, for the pill to take in.
    struct Mark: NSViewRepresentable {
        func makeNSView(context: Context) -> MarkView { MarkView() }
        func updateNSView(_ v: MarkView, context: Context) {}
    }

    final class MarkView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Anchor: NSView {
        var buttons = false
        private let floating = TitlebarFloat(), keyState = TitlebarWindow()
        private lazy var pill: NSHostingView<Pill> = {
            let v = NSHostingView(rootView: Pill(state: floating, window: keyState))
            v.sizingOptions = []                  // sized to what it backs, not to its content
            return v
        }()
        private weak var title: NSTextField?
        private let observers = Observers()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.removeAll()
            guard let w = window else { pill.removeFromSuperview(); return }
            keyState.watch(w)                     // in the title bar SwiftUI takes it as inactive
            // What it backs moves with the sidebar and the toolbar; the hosts announce each move.
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification, .titlebarControlsMoved] {
                observers.observe(name, object: w) { [weak self] _ in self?.place() }
            }
            place()
        }

        /// As a host's controls do (`TitlebarHost.Host.float`): the ink first, then the glass.
        func float(_ on: Bool, light: Bool) {
            place()
            let appearance = on && light ? NSAppearance(named: .aqua) : nil
            pill.appearance = appearance
            title?.appearance = appearance
            guard floating.on != on else { return }
            DispatchQueue.main.async { [floating] in
                withAnimation(TitlebarGlass.animation) { floating.on = on }
            }
        }

        /// A control's height, centred in the bar, from the ink of the first thing it backs to
        /// the ink of the last, with the room an icon has in its control on either side.
        private func place() {
            guard let w = window, let bar = w.standardWindowButton(.closeButton)?.superview else { return }
            func local(_ v: NSView) -> NSRect { bar.convert(v.bounds, from: v) }
            let icon = (TitlebarHover.size.width - TitlebarHover.glyph.width) / 2
            var ink: [NSRect] = []
            if buttons {
                ink += [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                    .compactMap { w.standardWindowButton($0) }.map(local)
            }
            ink += bar.descendants(MarkView.self).map { local($0).insetBy(dx: icon, dy: 0) }
            title = TitleMenu.titleField(in: w)
            if let t = title {
                var r = local(t)
                r.size.width = min(t.attributedStringValue.size().width, r.width)
                ink.append(r)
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

private extension NSView {
    /// Every view of type `T` in this view's tree.
    func descendants<T: NSView>(_ type: T.Type) -> [T] {
        subviews.flatMap { v in (v as? T).map { [$0] } ?? v.descendants(type) }
    }
}

extension NSScrollView {
    /// Make room for the window's title bar: content still scrolls up under the bar, but at rest
    /// the top of the document sits just below it instead of snapping back under it. The top
    /// inset is exactly the part of `area` (the view this scroll view fills) that the bar covers,
    /// so it holds for any window size, full screen, page size or zoom; call it on every layout.
    /// A view resting at the top stays at the top. (AppKit's automatic insets don't apply here:
    /// the panes run under a see-through title bar.) Without a title bar of its own (`titled`
    /// false), the content rests at the area's top edge. Content that `fades` goes softly out
    /// under the bar (`fadeUnderTitlebar`).
    func fitUnderTitlebar(_ area: NSView, titled: Bool = true, fades: Bool = false) {
        guard let w = area.window else { return }
        let covered = titled ? max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY) : 0
        fadeUnderTitlebar(fades ? covered : 0)
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - covered) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = covered
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// A soft scroll edge, as macOS 26 and iPadOS draw under their bars: content scrolled up
    /// under the title bar (`bar` high) fades out towards the window's top edge, to the pane's
    /// own background, whatever it is (opaque or see-through), so no band is drawn over it and
    /// no edge shows. The fade starts a little above the bar's bottom and eases in and out
    /// (smoothstep), and is gone by the controls' middle, so they stand on clear background.
    /// It masks the scroll view's own layer, whose bounds stay put as the content scrolls.
    func fadeUnderTitlebar(_ bar: CGFloat) {
        wantsLayer = true
        guard let layer else { return }
        guard bar > 0, bounds.height > bar else { layer.mask = nil; return }
        let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = layer.bounds
        mask.startPoint = CGPoint(x: 0.5, y: layer.isGeometryFlipped ? 0 : 1)     // the top
        mask.endPoint = CGPoint(x: 0.5, y: layer.isGeometryFlipped ? 1 : 0)
        let clear = Self.fadeClear, steps = 24, f = Double(bar / bounds.height)
        let ts = (0...steps).map { Double($0) / Double(steps) }
        mask.locations = (ts.map { $0 * f } + [1]).map { NSNumber(value: $0) }
        mask.colors = (ts.map { t -> CGFloat in
            let x = min(max((t - clear) / (1 - clear), 0), 1)
            return x * x * (3 - 2 * x)
        } + [1]).map { CGColor(gray: 0, alpha: $0) }
        if layer.mask !== mask { layer.mask = mask }
        CATransaction.commit()
    }

    /// The part of the bar, from its top, under which the content is wholly faded out.
    static let fadeClear = 0.5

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

/// PROBE (launch with -LeafVariableBlur YES): the soft scroll edge's blur, as Apple's own apps
/// draw it: the content under the bar blurs progressively towards the window's top edge, with
/// no edge where it starts. AppKit has no public variable blur, so this uses Core Animation's
/// private backdrop layer and `variableBlur` filter; without them it draws nothing (the text's
/// fade, `NSScrollView.fadeUnderTitlebar`, is the fallback).
struct TitlebarBlur: NSViewRepresentable {
    static let on = UserDefaults.standard.bool(forKey: "LeafVariableBlur")
    /// The blur's radius at the window's top edge, in points.
    var radius: CGFloat = 12

    func makeNSView(context: Context) -> Backdrop { Backdrop(radius: radius) }
    func updateNSView(_ v: Backdrop, context: Context) {}

    final class Backdrop: NSView {
        private let backdrop: CALayer?

        init(radius: CGFloat) {
            backdrop = Self.makeBackdrop(radius: radius)
            super.init(frame: .zero)
            wantsLayer = true
            if let backdrop { layer?.addSublayer(backdrop) }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            backdrop?.frame = bounds
            CATransaction.commit()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            backdrop?.contentsScale = window?.backingScaleFactor ?? 2
        }

        /// A backdrop layer (it filters what lies under it in the window) with a variable blur:
        /// whole at the top, easing out to nothing at the bottom (smoothstep).
        private static func makeBackdrop(radius: CGFloat) -> CALayer? {
            guard let Backdrop = NSClassFromString("CABackdropLayer") as? CALayer.Type,
                  let Filter = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
            let make = NSSelectorFromString("filterWithType:")
            guard Filter.responds(to: make),
                  let filter = Filter.perform(make, with: "variableBlur")?.takeUnretainedValue() as? NSObject,
                  let mask = gradient() else { return nil }
            filter.setValue(radius, forKey: "inputRadius")
            filter.setValue(mask, forKey: "inputMaskImage")
            filter.setValue(true, forKey: "inputNormalizeEdges")
            let layer = Backdrop.init()
            layer.filters = [filter]
            return layer
        }

        /// The blur's strength from top (row 0) to bottom, as a mask image's alpha.
        private static func gradient() -> CGImage? {
            let h = 64
            var px = [UInt8](repeating: 0, count: h)
            for y in 0..<h {
                let t = 1 - Double(y) / Double(h - 1)
                px[y] = UInt8((255 * t * t * (3 - 2 * t)).rounded())
            }
            guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
            return CGImage(width: 1, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}

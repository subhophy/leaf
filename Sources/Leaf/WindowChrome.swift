import AppKit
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

/// The editor's scroll edge effect under the title bar, in the soft style of macOS 26 windows:
/// text scrolled up under the bar stays in view, blurred, under a light veil of the pane's
/// colour, so the traffic lights, title and controls stand clear over it, with no band and no
/// edge. The blur holds past the title and controls, then eases out to nothing at the bar's
/// bottom, as the veil does over the whole bar, and
/// nothing at rest below the bar is touched (the text rests below it, see
/// `NSScrollView.fitUnderTitlebar`). Only the window's own content is blurred, never what is
/// behind the window, and the colour is never more solid than the pane's own. With Reduce
/// Transparency the text under the bar is simply covered by the pane's colour.
/// (The PDF has no edge: its controls float on glass while pages are under them, see
/// `TitlebarStrip.floating`.)
struct TitlebarEdge: ViewModifier {
    var look: Look
    @State private var bar: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if bar > 0 {
                    TitlebarScrim(colour: look.palette.background, dark: look.palette.isDark, seeThrough: look.isClear,
                                  cover: reduceTransparency ? 1 : 0.3 * look.paneOpacity,
                                  blurred: !reduceTransparency)
                        .frame(height: bar)
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                }
            }
            .background(TitlebarHeight(height: $bar))
    }
}

/// The layer under the title bar's controls: the content behind it, blurred by the system's
/// material (within the window), under a light wash of the pane's colour. The blur stays at full
/// strength down past the title and controls (`hold`), then eases out to nothing at the bar's
/// bottom; the wash eases out from `cover` over the whole bar. No line shows where either ends.
struct TitlebarScrim: NSViewRepresentable {
    var colour: NSColor
    var dark: Bool
    /// The pane is see-through (`PaneBackground`): the blur takes the pane's own material.
    var seeThrough: Bool
    /// How much of the pane's colour covers the content at the bar's top edge (1 = all).
    var cover: Double
    var blurred: Bool

    func makeNSView(context: Context) -> Scrim { Scrim() }
    func updateNSView(_ v: Scrim, context: Context) {
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        v.update(colour: colour, cover: blurred ? cover : 1, blurred: blurred, seeThrough: seeThrough)
    }

    final class Scrim: NSView {
        private let material = NSVisualEffectView()
        private let blurFade = CAGradientLayer()
        private let wash = CAGradientLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            // The window's own content, never the desktop.
            material.blendingMode = .withinWindow
            material.state = .active
            material.autoresizingMask = [.width, .height]
            addSubview(material)
            material.wantsLayer = true
            material.layer?.mask = blurFade
            for g in [blurFade, wash] {
                g.startPoint = CGPoint(x: 0.5, y: 1)    // top of the bar (layers are not flipped)
                g.endPoint = CGPoint(x: 0.5, y: 0)
            }
            layer?.addSublayer(wash)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blurFade.frame = bounds
            wash.frame = bounds
            wash.zPosition = 1                         // over the material
            CATransaction.commit()
        }

        func update(colour: NSColor, cover: Double, blurred: Bool, seeThrough: Bool) {
            material.isHidden = !blurred
            // Over an opaque pane, the HUD's material, which tints the least (a few levels on any
            // theme colour); over a see-through pane, the pane's own (`MaterialBackground`), whose
            // tint the pane already shows, so the bar matches it.
            material.material = seeThrough ? .sidebar : .hudWindow
            // The blur: whole from the top to `start`, then eased out to nothing at the bottom.
            let start = Self.hold
            let steps = 8
            let ys = (0...steps).map { start + (1 - start) * Double($0) / Double(steps) }
            blurFade.locations = ([0] + ys).map { NSNumber(value: $0) }
            blurFade.colors = ([1] + ys.map { 1 - Self.ease(($0 - start) / (1 - start)) })
                .map { CGColor(gray: 0, alpha: $0) }
            // The wash: a light veil of the pane's colour, `cover` at the top edge and eased out
            // over the whole bar, so the blurred content stays in view under the controls
            // (whole without blur).
            let all = (0...steps).map { Double($0) / Double(steps) }
            wash.locations = all.map { NSNumber(value: $0) }
            wash.colors = all.map { colour.withAlphaComponent(blurred ? cover * (1 - Self.ease($0)) : 1).cgColor }
        }

        /// The part of the bar, from its top, over which the effect is whole.
        static let hold = 0.7

        /// Smoothstep: starts and ends with zero slope, so neither end of a fade shows an edge.
        static func ease(_ t: Double) -> Double { let t = min(max(t, 0), 1); return t * t * (3 - 2 * t) }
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

/// Fades the window's title out (`hidden`) and back in, as the title bar's controls float over
/// content scrolled under a bar with no edge (see `TitlebarHost`): a title on the bare page would
/// collide with it. The title keeps its place, so nothing after it moves.
struct TitleFade: NSViewRepresentable {
    var hidden: Bool

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let hidden = hidden
        DispatchQueue.main.async {                       // the title is laid out with the window
            guard let w = v.window, let title = TitleMenu.titleField(in: w) else { return }
            let alpha: CGFloat = hidden ? 0 : 1
            guard title.alphaValue != alpha else { return }
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.25
                title.animator().alphaValue = alpha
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

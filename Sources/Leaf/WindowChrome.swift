import AppKit
import CoreImage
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

/// The title bar's scroll edge effect, in the soft style of macOS 26 windows (Safari, Notes,
/// Preview): text and pages scrolled up under the bar are blurred and sink into the pane's colour,
/// so the traffic lights, title and controls float over them, legible, with no band and no edge.
/// The effect fades out toward the bar's bottom, so there is no line where it ends, and nothing
/// at rest below the bar is touched (each scroll view rests its content below the bar, see
/// `NSScrollView.fitUnderTitlebar`). Only the window's own content is blurred, never what is
/// behind the window. Over a bare pane it leaves the pane's colour as it is. With Reduce
/// Transparency the content under the bar is simply covered by the pane's colour.
/// Both panes use this one edge, at the bar's full height. A pane with no title bar of its own
/// (`underBar` false) has none.
struct TitlebarEdge: ViewModifier {
    var look: Look
    var underBar = true
    @State private var bar: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if underBar && bar > 0 && TitlebarScrim.probe != "native" {
                    TitlebarScrim(colour: look.palette.background, dark: look.palette.isDark,
                                  cover: reduceTransparency ? 1 : TitlebarScrim.probeCover,
                                  blurred: !reduceTransparency)
                        .frame(height: bar)
                        .allowsHitTesting(false)
                        .ignoresSafeArea()
                }
            }
            .background(TitlebarHeight(height: $bar))
    }
}

/// The layer under the title bar's controls: the content behind it, blurred, under the pane's
/// colour at `cover`, at full strength over the top of the bar and fading out to nothing at its
/// bottom edge.
struct TitlebarScrim: NSViewRepresentable {
    // PROBE (removed before merge): -titlebarEdgeProbe filter|material|native
    static let probe = UserDefaults.standard.string(forKey: "titlebarEdgeProbe") ?? "filter"
    static let probeCover = UserDefaults.standard.object(forKey: "titlebarEdgeCover") as? Double ?? 0.7

    var colour: NSColor
    var dark: Bool
    var cover: Double
    var blurred: Bool

    func makeNSView(context: Context) -> Scrim { Scrim() }
    func updateNSView(_ v: Scrim, context: Context) {
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        v.tint.backgroundColor = colour.withAlphaComponent(cover).cgColor
        v.blurred = blurred
    }

    final class Scrim: NSView {
        /// How far the content is blurred, in points (the system's soft edge is of this order).
        static let radius: CGFloat = 12
        private let tintView = NSView()
        var tint: CALayer { tintView.layer! }
        private let fade = CAGradientLayer()
        private var material: NSVisualEffectView?
        var blurred = true { didSet { if blurred != oldValue { configure() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerUsesCoreImageFilters = true
            if TitlebarScrim.probe == "material" {
                let m = NSVisualEffectView()
                m.blendingMode = .withinWindow
                m.material = .titlebar
                m.state = .active
                m.autoresizingMask = [.width, .height]
                addSubview(m)
                material = m
            }
            tintView.wantsLayer = true
            tintView.autoresizingMask = [.width, .height]
            addSubview(tintView)              // above the material
            fade.startPoint = CGPoint(x: 0.5, y: 1)     // top of the bar (layers are not flipped)
            fade.endPoint = CGPoint(x: 0.5, y: 0)
            configure()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func makeBackingLayer() -> CALayer { CALayer() }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            configure()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fade.frame = bounds
            CATransaction.commit()
        }

        private func configure() {
            guard let layer else { return }
            layer.mask = fade
            layer.masksToBounds = true
            let opaque = CGColor(gray: 0, alpha: 1), clear = CGColor(gray: 0, alpha: 0)
            if blurred {
                fade.colors = [opaque, opaque, clear]
                fade.locations = [0, 0.45, 1]
            } else {
                fade.colors = [opaque, opaque]
                fade.locations = [0, 1]
            }
            material?.isHidden = !blurred
            if blurred && material == nil {
                // Pixels, not points: the filter works on the backing store.
                let r = Self.radius * (window?.backingScaleFactor ?? 2)
                let blur = CIFilter(name: "CIGaussianBlur")!
                blur.setValue(r, forKey: kCIInputRadiusKey)
                backgroundFilters = [blur]     // the view's, which AppKit keeps on its layer
            } else {
                backgroundFilters = []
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
    var isAtTop: Bool {
        let pointsPerUnit = contentView.bounds.height > 0 ? contentView.frame.height / contentView.bounds.height : 1
        return abs(contentView.bounds.origin.y - topRest.y) * pointsPerUnit < 1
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

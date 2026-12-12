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

/// The title bar's scroll edge effect, in the hard style macOS gives a bar of backless controls
/// and text (HIG, Scroll views: "a more opaque visual separation"): text and pages scrolled up
/// under the bar vanish into the pane background, so the traffic lights, title, zoom controls and
/// page number stand on a clear surface, never over half-legible text. (The system's edge lets a
/// trace of blurred content through; unblurred, any trace still reads as text, so none shows.)
/// Only the content fades, so the bar is the pane background itself: the theme's colour, and
/// see-through wherever the background is. It matches every theme and transparency with no band
/// of its own. Both panes use this one edge, at the bar's full height. Over the bar's last few
/// points the content comes back: a defined, linear boundary, so nothing at rest below the bar
/// fades. A pane with no title bar of its own (`underBar` false) does not fade.
struct TitlebarEdge: ViewModifier {
    var underBar = true
    /// The points at the bar's bottom over which the content returns.
    static let ease: CGFloat = 4
    @State private var bar: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .clear, location: bar > Self.ease ? 1 - Self.ease / bar : 0),
                                           .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: underBar ? bar : 0)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .background(TitlebarHeight(height: $bar))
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

/// Blur of whatever lies behind a non-opaque window, at a chosen radius.
///
/// AppKit's materials have a fixed blur, and fading them to show more of the desktop also fades
/// the blur. The window server can blur the backdrop at any radius; AppKit exposes no call for
/// it, so this uses the window server's own function (as iTerm2 does), looked up at run time.
/// If it is missing, `available` is false and the editor falls back to a standard material.
enum WindowBlur {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetRadius = @convention(c) (Int32, Int, Int32) -> Int32
    private static let fns: (MainConnection, SetRadius)? = {
        guard let h = dlopen(nil, RTLD_NOW),
              let a = dlsym(h, "CGSMainConnectionID"),
              let b = dlsym(h, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        return (unsafeBitCast(a, to: MainConnection.self), unsafeBitCast(b, to: SetRadius.self))
    }()
    static var available: Bool { fns != nil }
    static func set(_ w: NSWindow, radius: Int) {
        guard let (conn, set) = fns, w.windowNumber > 0 else { return }
        _ = set(conn(), w.windowNumber, Int32(radius))
    }
}

/// Makes the hosting window non-opaque while the look is see-through, so views that draw nothing
/// (or are partly transparent) show the desktop behind the window, blurred by the look's radius.
struct WindowClearBackground: NSViewRepresentable {
    var look: Look
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let clear = look.isClear, radius = WindowBlur.available ? look.blurRadius : 0
        DispatchQueue.main.async {                       // the window is attached after creation
            guard let w = v.window else { return }
            w.isOpaque = !clear
            w.backgroundColor = clear ? .clear : .windowBackgroundColor
            WindowBlur.set(w, radius: radius)
        }
    }
}

/// The one surface behind both panes: the theme's colour, part see-through over the blurred
/// desktop when the look is clear. Without the window server's blur, a standard material
/// stands in for it.
struct PaneBackground: View {
    var look: Look

    var body: some View {
        let colour = Color(nsColor: look.palette.background)
        if let t = look.transparency {
            if WindowBlur.available {
                colour.opacity(look.paneOpacity)
            } else {
                ZStack {
                    // Fading the material lets the plain desktop through; the theme colour grows as
                    // the frosting fades, so faint colours keep some contrast over a busy wallpaper.
                    MaterialBackground(dark: look.palette.isDark, opacity: 1 - 0.85 * t)
                    colour.opacity(0.08 + 0.3 * t)
                }
            }
        } else {
            colour
        }
    }
}

/// A standard macOS material (NSVisualEffectView) for the content layer. Apple's guidelines keep
/// Liquid Glass for controls and navigation; content such as the editor uses these instead.
struct MaterialBackground: NSViewRepresentable {
    // .sidebar is the most see-through of the standard materials; .underWindowBackground,
    // tried first, renders nearly opaque grey on macOS 26.
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var dark: Bool
    /// Below 1, the unblurred desktop shows through the material (needs a non-opaque window).
    var opacity: CGFloat = 1

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active                // the same in background windows as in the key window
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // match the theme's text colours
        v.alphaValue = opacity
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

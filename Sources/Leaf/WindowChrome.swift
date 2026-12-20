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

/// The pill under what leads the title bar: the title, which the system draws, and the controls
/// after it (`TitlebarPlacement.afterTitle`), on one pill, as a group of controls is. It is the
/// same pill as theirs (`TitlebarGlass`), in the same tone, lying under everything on the bar.
/// (The window buttons need none: the content fades out under them, see
/// `NSScrollView.fadeUnderTitlebar`.)
struct TitlebarBacking: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) {
        v.place()
    }

    final class Anchor: NSView {
        private let keyState = TitlebarWindow()
        /// The title's pill, and the one under the control before it (`Mark`). Made with this view,
        /// as `TitlebarHost` makes its controls: the system gives glass first hosted later, or in
        /// the toolbar, a bright layer on top, so those pills would be less clear than the others.
        private let pill: NSHostingView<Pill>, leading: NSHostingView<Pill>

        init() {
            func make(_ window: TitlebarWindow) -> NSHostingView<Pill> {
                let v = NSHostingView(rootView: Pill(window: window))
                v.sizingOptions = []              // sized to what it backs, not to its content
                return v
            }
            pill = make(keyState)
            leading = make(keyState)
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        private let observers = Observers()
        /// The system's title views, which change size by themselves (the document icon shows
        /// beside the name when you point at it or click it).
        private var titleViews: [NSView] = [], titleChanges: [NSKeyValueObservation] = []

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.removeAll()
            guard let w = window else { [pill, leading].forEach { $0.removeFromSuperview() }; titleViews = []; titleChanges = []; return }
            keyState.watch(w)                     // in the title bar SwiftUI takes it as inactive
            // What it backs moves with the sidebar and the toolbar; the hosts announce each move.
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification, .titlebarControlsMoved, .titlebarPaperMoved] {
                observers.observe(name, object: w) { [weak self] _ in self?.place() }
            }
            place()
        }


        /// A control's height, centred in the bar, from the ink of the first thing it backs to
        /// the ink of the last, with the room an icon has in its control on either side. What it
        /// backs is whatever shows of the title (its name, and the document icon while that is
        /// shown) and the controls after it.
        func place() {
            guard let w = window, let bar = w.standardWindowButton(.closeButton)?.superview else { return }
            func local(_ v: NSView) -> NSRect { bar.convert(v.bounds, from: v) }
            let icon = TitlebarBacking.pad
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
            backLeading(in: bar, of: w)
            guard let minX = ink.map(\.minX).min().map({ $0 - icon }),
                  let maxX = ink.map(\.maxX).max().map({ $0 + icon }) else {
                pill.isHidden = true; return
            }
            if pill.superview !== bar { bar.addSubview(pill, positioned: .below, relativeTo: nil) }
            let h = TitlebarHover.size.height
            pill.frame = bar.backingAlignedRect(NSRect(x: minX, y: bar.bounds.midY - h / 2, width: maxX - minX, height: h),
                                                options: .alignAllEdgesNearest)
            pill.isHidden = false
            keepClear(of: bar, in: w)
            // The title's ink takes the pill's tone (the system makes a new field with each title).
            field?.appearance = TitlebarPaper.overPages(bar.convert(pill.frame, to: nil), in: w) ? NSAppearance(named: .aqua) : nil
        }

        /// The pill under the control before the title, as high as the others, on its centre.
        private func backLeading(in bar: NSView, of w: NSWindow) {
            guard let mark = Mark.views.allObjects.first(where: { $0.window === w && !$0.isHiddenOrHasHiddenAncestor }) else {
                leading.isHidden = true; return
            }
            if leading.superview !== bar { bar.addSubview(leading, positioned: .below, relativeTo: nil) }
            let r = bar.convert(mark.bounds, from: mark), size = TitlebarHover.size
            leading.frame = bar.backingAlignedRect(NSRect(x: r.midX - size.width / 2, y: bar.bounds.midY - size.height / 2,
                                                          width: size.width, height: size.height), options: .alignAllEdgesNearest)
            leading.isHidden = false
        }

        /// Gives each control before the title the room after it that keeps one gap between its
        /// pill and the title's (the shift moves the title, and the pill with it, one for one).
        private func keepClear(of bar: NSView, in w: NSWindow) {
            let gap = TitlebarStrip<EmptyView>.spacing
            for mark in Mark.views.allObjects where mark.window === w && !mark.isHiddenOrHasHiddenAncestor {
                guard let room = mark.room else { continue }
                let end = bar.convert(mark.bounds, from: mark).maxX
                guard end <= pill.frame.midX else { continue }            // only what comes before it
                let short = end + gap - pill.frame.minX
                if abs(short) > 0.5 {
                    let after = max(0, room.after + short)
                    DispatchQueue.main.async { if room.after != after { room.after = after } }
                }
            }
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

    /// How far the pill reaches past the ink it backs: the room an icon has in its control.
    static let pad = (TitlebarHover.size.width - TitlebarHover.glyph.width) / 2

    /// The room a control before the title (the sidebar button, in the toolbar) keeps after its
    /// pill, so that the title's pill starts one gap (`TitlebarStrip.spacing`) after it: the
    /// system lays the title out after the toolbar's items, so the room moves the title. It
    /// follows the title's pill as it grows (the document icon shows beside the name when you
    /// point at it or click it) and shrinks.
    @MainActor final class Room: ObservableObject {
        @Published var after: CGFloat = 0
    }

    /// Marks the control a `Room` is for, to measure its pill.
    struct Mark: NSViewRepresentable {
        let room: Room
        func makeNSView(context: Context) -> MarkView { MarkView() }
        func updateNSView(_ v: MarkView, context: Context) { v.room = room }
        @MainActor fileprivate static let views = NSHashTable<MarkView>.weakObjects()
    }

    final class MarkView: NSView {
        weak var room: Room?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); Mark.views.add(self); moved() }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); moved() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); moved() }
        private func moved() {
            if let w = window { NotificationCenter.default.post(name: .titlebarControlsMoved, object: w) }
        }
    }

    /// The pill itself: nothing but the controls' own glass.
    struct Pill: View {
        let window: TitlebarWindow
        var body: some View {
            Color.clear.modifier(TitlebarGlass()).modifier(TitlebarActive(window: window))
        }
    }
}


extension NSScrollView {
    /// Thin overlay scrollers, over the content, even where System Settings says "Show scroll
    /// bars: Always" or a mouse is connected: a legacy scroller's track is an opaque strip that
    /// keeps the content off the window's edge.
    func keepOverlayScrollers() {
        scrollerStyle = .overlay
        OverlayScrollers.add(self)
    }

    /// Make room for the window's title bar: content still scrolls up under the bar, but at rest
    /// the top of the document sits just below it instead of snapping back under it. The top
    /// inset is exactly the part of `area` (the view this scroll view fills) that the bar covers,
    /// so it holds for any window size, full screen, page size or zoom; call it on every layout.
    /// A view resting at the top stays at the top. (AppKit's automatic insets don't apply here:
    /// the panes run under a see-through title bar.) Without a title bar of its own (`titled`
    /// false), the content rests at the area's top edge. With a `softEdge`, content under the
    /// bar fades softly, a haze with every shape kept (no blur), into what lies behind it, under
    /// the bar's controls on their glass pills (`TitlebarGlass`): text into the pane's
    /// background (`fadeUnderTitlebar`); print on `paper` into the paper itself (`PaperHaze`),
    /// since seen through, a page turned grey over a dark pane. Pages need no room made for the
    /// bar: a page's own top margin lies under it, so on `paper` the content rests at the
    /// window's top edge, the controls floating over the margin.
    func fitUnderTitlebar(_ area: NSView, titled: Bool = true, softEdge: Bool = true, paper: NSColor? = nil) {
        guard let w = area.window else { return }
        let covered = titled ? max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY) : 0
        let reach = (covered * Self.fadeReach).rounded()
        hazeUnderTitlebar(softEdge ? reach : 0, paper: paper)
        fadeUnderTitlebar(softEdge && paper == nil ? reach : 0)
        let room = paper == nil ? covered : 0
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - room) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = room
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// A soft scroll edge, as macOS 26 and iPadOS draw under their bars: content scrolled up
    /// under the title bar fades, over the top `bar` points (the fade's reach, `fadeReach`), towards the window's top edge, to the pane's
    /// own background, whatever it is (opaque or see-through), so no band is drawn over it and
    /// no edge shows. The fade eases in and out (smoothstep) over the bar, down to `fadeFloor`
    /// at the top, so the content stays in view.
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
        let floor = Self.fadeFloor, steps = 24, f = Double(bar / bounds.height)
        let ts = (0...steps).map { Double($0) / Double(steps) }        // from the top
        mask.locations = (ts.map { $0 * f } + [1]).map { NSNumber(value: $0) }
        mask.colors = (ts.map { t -> CGFloat in floor + (1 - floor) * t * t * (3 - 2 * t) } + [1])
            .map { CGColor(gray: 0, alpha: $0) }
        if layer.mask !== mask { layer.mask = mask }
        CATransaction.commit()
    }

    /// The haze over pages (`PaperHaze`), over the top `bar` points of content (the fade's
    /// reach, `fadeReach`) and under the scrollers.
    private func hazeUnderTitlebar(_ bar: CGFloat, paper: NSColor?) {
        let haze = paperHaze
        guard bar > 0, let paper else { haze?.removeFromSuperview(); return }
        let view = haze ?? PaperHaze()
        view.paper = paper
        if haze == nil {
            if let scroller = verticalScroller, scroller.superview === self {
                addSubview(view, positioned: .below, relativeTo: scroller)
            } else {
                addSubview(view, positioned: .above, relativeTo: contentView)
            }
        }
        let h = min(bounds.height, bar.rounded())
        view.frame = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - h, width: bounds.width, height: h)
    }

    /// The haze over pages, while they run under a title bar.
    var paperHaze: PaperHaze? { subviews.lazy.compactMap { $0 as? PaperHaze }.first }

    /// How much of the content still shows at the window's top edge: faded well back, as under
    /// iOS's bars, so the pills read on it with no blur.
    static let fadeFloor = 0.3
    /// How far down the fade reaches, in title bar heights: a little past the bar, so it eases
    /// out over the content's first line at rest (smoothstep: barely touched there).
    static let fadeReach: CGFloat = 1.4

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
/// shows the desktop behind the window; an opaque window takes the theme's paper.
struct WindowClearBackground: NSViewRepresentable {
    var look: Look
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let clear = look.isClear
        DispatchQueue.main.async {                       // the window is attached after creation
            guard let w = v.window else { return }
            w.isOpaque = !clear
            // The window takes the panes' colour (see-through as they are when clear), so the
            // sidebar's glass, which shows the window behind it, is tinted like the editor
            // rather than the system's grey.
            w.backgroundColor = clear ? look.paneColor.withAlphaComponent(look.paneOpacity) : look.palette.background
        }
    }
}

/// The one surface behind both panes: the theme's colour, part see-through over the blurred
/// desktop when the look is clear (strengthened so the tint stays, see `Look.paneColor`).
///
/// The blur is the system's own material at full strength, and the background setting only sets
/// how much theme colour lies over it. (A window-server blur at a chosen radius was tried: when
/// anything behind the window changed, the server re-blurred just a rectangle around the change,
/// which then showed as a sharp-edged smudge for seconds. The material updates as a whole.)
struct PaneBackground: View {
    var look: Look

    var body: some View {
        if look.isClear {
            ZStack {
                MaterialBackground(dark: look.palette.isDark)
                Color(nsColor: look.paneColor).opacity(look.paneOpacity)
            }
        } else {
            Color(nsColor: look.palette.background)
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

/// Print on paper under the title bar fades into the paper (`NSScrollView.fadeFloor`): over each
/// region (`limit`, the pages) the paper's colour, strongest at the window's top and easing out
/// (smoothstep) to nothing at the bar's end. A haze: every shape under it keeps its outline, as
/// under iOS's bars. Cut at each region's edges, so the gap beside a page is untouched.
final class PaperHaze: NSView {
    var paper: NSColor = .white { didSet { if paper != oldValue { place() } } }
    private var washes: [CAGradientLayer] = []
    private var regions: [NSRect] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        place()
    }

    /// Haze only over `regions` (in this view's coordinates).
    func limit(to regions: [NSRect]) {
        self.regions = regions
        place()
    }

    /// One wash per region, cut to it and to what the scroll view shows of it.
    private func place() {
        guard let layer else { return }
        let shown = (superview as? NSScrollView).map { convert($0.contentView.frame, from: $0) } ?? bounds
        let frames = regions.map { backingAlignedRect($0.intersection(shown).intersection(bounds), options: .alignAllEdgesNearest) }
            .filter { !$0.isEmpty }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while washes.count > frames.count { washes.removeLast().removeFromSuperlayer() }
        while washes.count < frames.count {
            let new = CAGradientLayer()
            layer.addSublayer(new)
            washes.append(new)
        }
        let ts = (0...16).map { CGFloat($0) / 16 }, cover = 1 - NSScrollView.fadeFloor
        let colors = ts.map { t -> CGColor in
            let s = 1 - t                                              // 1 at the top
            return paper.withAlphaComponent(paper.alphaComponent * cover * s * s * (3 - 2 * s)).cgColor
        }
        for (wash, frame) in zip(washes, frames) {
            wash.frame = frame
            // The strength runs over the whole bar, not the region: map the bar's top and
            // bottom into the wash's unit space.
            func unit(_ y: CGFloat) -> CGFloat { (y - frame.minY) / frame.height }
            wash.startPoint = CGPoint(x: 0.5, y: unit(isFlipped ? bounds.minY : bounds.maxY))
            wash.endPoint = CGPoint(x: 0.5, y: unit(isFlipped ? bounds.maxY : bounds.minY))
            wash.locations = ts.map { NSNumber(value: Double($0)) }
            wash.colors = colors
        }
        CATransaction.commit()
    }
}

/// The scroll views that keep overlay scrollers (`NSScrollView.keepOverlayScrollers`): macOS
/// sets every scroll view back to the system's style when the user plugs in a mouse or changes
/// the setting.
@MainActor private enum OverlayScrollers {
    static func add(_ view: NSScrollView) {
        _ = watching
        views.add(view)
    }

    private static let views = NSHashTable<NSScrollView>.weakObjects()
    private static let watching = NotificationCenter.default.addObserver(
        forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { views.allObjects.forEach { $0.scrollerStyle = .overlay } }
    }
}

/// The window's top and bottom edges read as one straight line over anything. Around a window
/// macOS draws a thin dark outline and, inside it, a faint light rim: beside a dark pane both
/// blend in, beside white paper they stand out, so where a page met a dark pane the edge seemed
/// to step. A 1 pt band of the panes' own surface (`PaneBackground`) along both edges, over
/// pages and panes alike, gives the edge one look from side to side.
struct WindowEdge: ViewModifier {
    var look: Look

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) { band }
            .overlay(alignment: .bottom) { band }
    }

    private var band: some View {
        PaneBackground(look: look)
            .frame(height: 1)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

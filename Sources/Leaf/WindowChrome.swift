import AppKit
import Combine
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

/// The pill under what leads the title bar: the title, which the system draws, and the controls
/// after it (`TitlebarPlacement.afterTitle`), on one pill, as a group of controls is. It is the
/// same pill as theirs (`TitlebarGlass`), in the same tone, lying under everything on the bar.
/// (The window buttons need none: the content fades out under them, see
/// `TitlebarHaze`.)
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
        /// Whether the title's pill lies over pages.
        private var onPaper = false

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
            // The title's ink takes the pill's tone, decided as the other pills' are (the system
            // makes a new field with each title, and keeps the old ink until told to redraw).
            onPaper = TitlebarPaper.overPages(bar.convert(pill.frame, to: nil), in: w, was: onPaper)
            if let field, (field.appearance != nil) != onPaper {
                field.appearance = onPaper ? NSAppearance(named: .aqua) : nil
                field.needsDisplay = true
            }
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
    /// the bar's controls on their glass pills (`TitlebarGlass`), most round the pills
    /// (`TitlebarHaze`): text into the pane's background; print on `paper` into the paper
    /// itself, since seen through, a page turned grey over a dark pane. Pages need no room made for the
    /// bar: a page's own top margin lies under it, so on `paper` the content rests at the
    /// window's top edge, the controls floating over the margin.
    func fitUnderTitlebar(_ area: NSView, titled: Bool = true, softEdge: Bool = true, paper: NSColor? = nil) {
        guard let w = area.window else { return }
        let covered = titled ? max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY) : 0
        hazeUnderTitlebar(softEdge ? (covered * Self.fadeReach).rounded() : 0, paper: paper)
        let room = paper == nil ? covered : 0
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - room) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = room
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// The haze under the title bar (`TitlebarHaze`), over the top `reach` points of content
    /// (`fadeReach`) and round the pills; none with no `reach`.
    private func hazeUnderTitlebar(_ reach: CGFloat, paper: NSColor?) {
        let haze = titlebarHaze
        guard reach > 0 else {
            haze?.removeFromSuperview()
            layer?.mask = nil
            return
        }
        let view = haze ?? TitlebarHaze()
        if haze == nil {
            if let scroller = verticalScroller, scroller.superview === self {
                addSubview(view, positioned: .below, relativeTo: scroller)
            } else {
                addSubview(view, positioned: .above, relativeTo: contentView)
            }
        }
        view.set(reach: reach, paper: paper)
    }

    /// The haze under a title bar, while content runs under one.
    var titlebarHaze: TitlebarHaze? { subviews.lazy.compactMap { $0 as? TitlebarHaze }.first }

    /// How much of the content still shows at the window's top edge: faded well back, as under
    /// iOS's bars, so the pills read on it with no blur.
    static let fadeFloor = 0.15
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
            // Opaque windows take the theme's paper, so the sidebar's glass, which shows the
            // window behind it, is tinted like the editor rather than the system's grey.
            w.backgroundColor = clear ? .clear : look.palette.background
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

/// How content under the title bar fades, a haze with every shape kept (no blur), as under
/// iOS's bars: towards the window's top edge over the top `reach` points (smoothstep, down to
/// `NSScrollView.fadeFloor` left), and further round each pill (`TitlebarPills`): strongest at
/// the pill and easing out over `pillReach`, so content running into a pill meets it gently.
/// One field `f` (how much is faded) for both panes, the two combined as independent fades:
/// f = 1 − (1 − edge)(1 − pill). As iOS's soft scroll edge does, the content is softened where
/// it fades: a blur of it (`blurRadius`, the same everywhere, so no shape bends) shows through
/// in proportion to f. Then it fades into what lies behind it, never painted over, so nothing
/// can glow: text is masked by 1 − f into the pane's own background, whatever
/// it is (opaque or see-through); print on `paper` is washed by its own colour at strength f,
/// over the pages only (`limit`), so the gap beside a page is untouched.
final class TitlebarHaze: NSView {
    private var reach: CGFloat = 0
    private var paper: NSColor?
    private var regions: [NSRect] = []
    /// What the field was last drawn for, and the drawing: f, and 1 − f.
    private var drawn: (key: Key, haze: CGImage, clear: CGImage)?
    /// The content under the bar, blurred, shown in proportion to f: one for each page, or one
    /// for all the text. Each blurs only what lies behind it, so a page's white never spreads
    /// past its edge.
    private var softeners: [NSView] = []
    /// Above them, the paper's colour over each page, at strength f.
    private let washes = NSView()
    private let observers = Observers()

    static let pillStrength: CGFloat = 0.85, pillReach: CGFloat = 16, blurRadius: CGFloat = 5

    private struct Key: Equatable {
        var size: CGSize, reach: CGFloat, pills: [CGRect]
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        washes.wantsLayer = true
        addSubview(washes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.removeAll()
        guard let w = window else { return }
        // Pills move with the sidebar and the views, and grow or shrink with what they hold.
        for name in [Notification.Name.titlebarControlsMoved, .titlebarPaperMoved] {
            observers.observe(name, object: w) { [weak self] _ in self?.update() }
        }
    }

    func set(reach: CGFloat, paper: NSColor?) {
        self.reach = reach
        self.paper = paper
        update()
    }

    /// Haze the pages only: `regions`, in window coordinates.
    func limit(to regions: [NSRect]) {
        self.regions = regions
        update()
    }

    private func update() {
        guard let sv = superview as? NSScrollView, let w = window, reach > 0 else { return }
        let top = { (r: NSRect) in sv.isFlipped ? r.minY : sv.bounds.height - r.maxY }
        let pills = TitlebarPills.frames(in: w).map { sv.convert($0, from: nil) }
            .filter { $0.intersects(sv.bounds) }
            .map { CGRect(x: $0.minX, y: top($0), width: $0.width, height: $0.height) }
        let height = min(sv.bounds.height, max(reach, (pills.map(\.maxY).max() ?? 0) + Self.pillReach).rounded(.up))
        let key = Key(size: CGSize(width: sv.bounds.width.rounded(.up), height: height), reach: reach, pills: pills)
        if drawn?.key != key, let images = Self.field(key) { drawn = (key, images.haze, images.clear) }
        frame = NSRect(x: 0, y: sv.isFlipped ? 0 : sv.bounds.height - height, width: sv.bounds.width, height: height)
        washes.frame = bounds
        guard let drawn else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if paper == nil {
            soften([bounds], with: drawn.haze)
            mask(sv, with: drawn.clear)
        } else {
            sv.layer?.mask = nil
            let shown = convert(sv.contentView.frame, from: sv)
            let pages = regions.map { backingAlignedRect(convert($0, from: nil).intersection(shown).intersection(bounds),
                                                         options: .alignAllEdgesNearest) }
                .filter { !$0.isEmpty }
            soften(pages, with: drawn.haze)
            wash(pages, with: drawn.haze)
        }
        CATransaction.commit()
    }

    /// Mask `layer`, which lies over `region`, by the field, which spans this view.
    private func mask(_ layer: CALayer?, by image: CGImage, under region: NSRect) {
        guard let layer else { return }
        let mask = layer.mask ?? CALayer()
        mask.frame = CGRect(x: bounds.minX - region.minX, y: bounds.minY - region.minY, width: bounds.width, height: bounds.height)
        mask.contents = image
        mask.contentsGravity = .resize
        if layer.mask !== mask { layer.mask = mask }
    }

    /// A blur of what lies behind each of `regions`, shown at strength f. Not clamped at the
    /// edges: there the blur thins out and the content itself shows, so no rim forms.
    private func soften(_ regions: [NSRect], with image: CGImage) {
        while softeners.count > regions.count { softeners.removeLast().removeFromSuperview() }
        while softeners.count < regions.count {
            let view = NSView()
            view.wantsLayer = true
            view.layerUsesCoreImageFilters = true
            view.backgroundFilters = [CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: Self.blurRadius])].compactMap { $0 }
            addSubview(view, positioned: .below, relativeTo: washes)
            softeners.append(view)
        }
        for (view, region) in zip(softeners, regions) {
            view.frame = region
            mask(view.layer, by: image, under: region)
        }
    }

    /// Text: the scroll view's layer masked by 1 − f along its top, whole below.
    private func mask(_ sv: NSScrollView, with image: CGImage) {
        washes.layer?.sublayers = nil
        sv.wantsLayer = true
        guard let host = sv.layer else { return }
        let mask = host.mask ?? CALayer()
        let strip = mask.sublayers?.first ?? CALayer(), below = mask.sublayers?.dropFirst().first ?? CALayer()
        if strip.superlayer !== mask { mask.addSublayer(strip); mask.addSublayer(below) }
        mask.frame = host.bounds
        let h = frame.height, flipped = host.isGeometryFlipped
        strip.frame = CGRect(x: 0, y: flipped ? 0 : host.bounds.height - h, width: host.bounds.width, height: h)
        strip.contents = image
        strip.contentsGravity = .resize
        strip.contentsScale = 1
        below.frame = CGRect(x: 0, y: flipped ? h : 0, width: host.bounds.width, height: host.bounds.height - h)
        below.backgroundColor = .black
        if host.mask !== mask { host.mask = mask }
    }

    /// Print: a wash of the paper's colour over each page, at strength f.
    private func wash(_ pages: [NSRect], with image: CGImage) {
        guard let host = washes.layer, let paper else { return }
        var layers = host.sublayers ?? []
        while layers.count > pages.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < pages.count {
            let new = CALayer()
            host.addSublayer(new)
            layers.append(new)
        }
        for (wash, region) in zip(layers, pages) {
            wash.frame = region
            wash.backgroundColor = paper.cgColor
            mask(wash, by: image, under: region)
        }
    }

    /// The field as alpha, f and 1 − f, a point a pixel, the top row first.
    private static func field(_ key: Key) -> (haze: CGImage, clear: CGImage)? {
        let w = Int(key.size.width), h = Int(key.size.height)
        guard w > 0, h > 0 else { return nil }
        func ease(_ t: CGFloat) -> CGFloat { let t = min(max(t, 0), 1); return t * t * (3 - 2 * t) }
        // Round each pill (capsules), the most of any pill.
        var pill = [CGFloat](repeating: 0, count: w * h)
        for r in key.pills {
            let radius = min(r.width, r.height) / 2, c = CGPoint(x: r.midX, y: r.midY)
            let half = CGSize(width: r.width / 2 - radius, height: r.height / 2 - radius)
            let x0 = max(0, Int(r.minX - pillReach)), x1 = min(w, Int((r.maxX + pillReach).rounded(.up)))
            let y0 = max(0, Int(r.minY - pillReach)), y1 = min(h, Int((r.maxY + pillReach).rounded(.up)))
            guard x0 < x1, y0 < y1 else { continue }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let qx = abs(CGFloat(x) + 0.5 - c.x) - half.width, qy = abs(CGFloat(y) + 0.5 - c.y) - half.height
                    let d = max(0, hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - radius)
                    let s = pillStrength * (1 - ease(d / pillReach))
                    if s > pill[y * w + x] { pill[y * w + x] = s }
                }
            }
        }
        var haze = [UInt8](repeating: 0, count: w * h * 4), clear = haze
        for y in 0..<h {
            let edge = (1 - NSScrollView.fadeFloor) * (1 - ease((CGFloat(y) + 0.5) / key.reach))
            for x in 0..<w {
                let f = 1 - (1 - edge) * (1 - pill[y * w + x])
                haze[(y * w + x) * 4 + 3] = UInt8((f * 255).rounded())
                clear[(y * w + x) * 4 + 3] = UInt8(((1 - f) * 255).rounded())
            }
        }
        func image(_ alpha: [UInt8]) -> CGImage? {
            guard let data = CGDataProvider(data: Data(alpha) as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let a = image(haze), let b = image(clear) else { return nil }
        return (a, b)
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


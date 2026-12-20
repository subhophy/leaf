import AppKit
import CoreImage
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
            pill.rootView = Pill(window: keyState) { [weak self] in self?.onPaper = $0 }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
        private let observers = Observers()
        /// The system's title views, which change size by themselves (the document icon shows
        /// beside the name when you point at it or click it).
        private var titleViews: [NSView] = [], titleChanges: [NSKeyValueObservation] = []
        /// Whether the title's pill lies over pages, as its glass says (`Pill`).
        private var onPaper = false { didSet { if onPaper != oldValue { inkTitle() } } }

        /// The title's ink in its pill's tone (the system makes a new field with each title).
        private func inkTitle() {
            guard let w = window, let field = TitleMenu.titleField(in: w), (field.appearance != nil) != onPaper else { return }
            field.appearance = onPaper ? NSAppearance(named: .aqua) : nil
            field.needsDisplay = true
        }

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
            inkTitle()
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

    /// The pill itself: nothing but the controls' own glass. It says which tone it took
    /// (`TitlebarTone`), over pages or not, for the title's ink to follow.
    struct Pill: View {
        let window: TitlebarWindow
        var tone: (Bool) -> Void = { _ in }
        var body: some View {
            Color.clear.modifier(Tone(report: tone)).modifier(TitlebarGlass()).modifier(TitlebarActive(window: window))
        }

        private struct Tone: ViewModifier {
            let report: (Bool) -> Void
            @Environment(\.titlebarOnPaper) private var onPaper
            func body(content: Content) -> some View {
                content.onChange(of: onPaper, initial: true) { report(onPaper) }
            }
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
    /// the bar's controls on their glass pills (`TitlebarGlass`), one even strip across the
    /// window (`TitlebarHaze`): text into the pane's background; print on `paper` into the paper
    /// itself, since seen through, a page turned grey over a dark pane. Pages need no room made for the
    /// bar: a page's own top margin lies under it, so on `paper` the content rests at the
    /// window's top edge, the controls floating over the margin.
    func fitUnderTitlebar(_ area: NSView, titled: Bool = true, softEdge: Bool = true, paper: NSColor? = nil) {
        guard let w = area.window else { return }
        let covered = titled ? max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY) : 0
        hazeUnderTitlebar(softEdge ? covered : 0, paper: paper)
        let room = paper == nil ? covered : 0
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - room) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = room
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// The haze under a title bar `covered` points high (`TitlebarHaze`); none with no bar.
    private func hazeUnderTitlebar(_ covered: CGFloat, paper: NSColor?) {
        let haze = titlebarHaze
        guard covered > 0 else {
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
        view.set(covered: covered, paper: paper)
    }

    /// The haze under a title bar, while content runs under one.
    var titlebarHaze: TitlebarHaze? { subviews.lazy.compactMap { $0 as? TitlebarHaze }.first }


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

/// How content under the title bar fades, as under iOS's bars: one even strip across the
/// window, so content runs under every pill alike. Two fields, both strongest at the window's
/// top edge, held down to the pills' middle and easing out (smootherstep) by `reach` title bar
/// heights, so no line marks where the bar ends:
/// - `f`, how much is faded into the background (`strength` at most), and
/// - `g`, how much is softened (a blur of the content shown in place of it), which rises
///   sooner, so content just under the pills is soft but still there.
/// What shows is f·background + (1 − f)·(g·soft + (1 − g)·sharp). Nothing is painted over, so
/// nothing can glow. Text: a soft picture of the text under the strip (`soften`, remade as it
/// scrolls) in place of the text, and all of it masked by 1 − f into the pane's own background,
/// opaque or see-through. A page: its own soft picture (`Sheet.soft`), then its own colours
/// where it lies (`Sheet.ground`, white over paper, dark over a dark slide), over the pages
/// only (`limit`), so the gap beside a page is untouched.
final class TitlebarHaze: NSView {
    private var covered: CGFloat = 0
    private var paper: NSColor?
    private var sheets: [Sheet] = []
    /// What the fields were last drawn for, and the drawings.
    private var drawn: (key: Key, field: Field)?
    /// Over each page: its soft picture at g, then its ground at f.
    private var washes: [(soft: CALayer, ground: CALayer)] = []
    /// Over text: its soft picture at g.
    private let soft = CALayer()
    private let observers = Observers(), scrolling = Observers()

    /// How much is faded at most (as under iOS's bars: about a tenth still shows), how far
    /// down, in title bar heights, it has cleared, and how much sooner it is softened.
    nonisolated static let strength: CGFloat = 0.9, reach: CGFloat = 1.5, softer: CGFloat = 2
    /// The blur of the soft pictures, in points: a light softening, so the haze reads as a
    /// veil over the content (cloud, not a blur), every shape still there.
    nonisolated static let blur: CGFloat = 2

    /// The fields: held down to `hold`, clear by `height`.
    private struct Key: Equatable {
        var hold: CGFloat, height: CGFloat
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        soft.contentsGravity = .resize
        layer?.addSublayer(soft)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.removeAll()
        guard let w = window else { return }
        // Pills move with the sidebar and the views; pages move under them.
        for name in [Notification.Name.titlebarControlsMoved, .titlebarPaperMoved] {
            observers.observe(name, object: w) { [weak self] _ in self?.update() }
        }
    }

    func set(covered: CGFloat, paper: NSColor?) {
        self.covered = covered
        self.paper = paper
        update()
    }

    /// A page under the bar: where it is (window coordinates, whole) and its pictures, upright,
    /// once made: softened like text, and much more, to its colours alone.
    struct Sheet {
        var frame: NSRect, soft: CGImage?, ground: CGImage?
    }

    /// Haze the pages only.
    func limit(to sheets: [Sheet]) {
        self.sheets = sheets
        update()
    }

    private func update() {
        guard let sv = superview as? NSScrollView, let w = window, covered > 0 else { return }
        // Down to the pills' middle (the same for both panes), or the bar's while none is shown.
        let top = sv.convert(sv.bounds, to: nil).maxY
        let hold = TitlebarPills.frames(in: w).map { top - $0.midY }.max() ?? covered / 2
        let key = Key(hold: hold.rounded(), height: min(sv.bounds.height, max(hold + 1, covered * Self.reach).rounded(.up)))
        if drawn?.key != key, let field = Field(key) { drawn = (key, field) }
        frame = NSRect(x: 0, y: sv.isFlipped ? 0 : sv.bounds.height - key.height, width: sv.bounds.width, height: key.height)
        guard let field = drawn?.field else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if paper == nil {
            wash([], with: field)
            watchScrolling(sv)
            soft.frame = bounds
            soft.contents = soften(sv)
            mask(soft, by: field.g, under: bounds)
            mask(sv.layer, keeping: field.clearF, in: sv)
            mask(sv.contentView.layer, keeping: field.clearG, in: sv.contentView)
        } else {
            soft.contents = nil
            scrolling.removeAll()
            sv.layer?.mask = nil
            sv.contentView.layer?.mask = nil
            let shown = convert(sv.contentView.frame, from: sv).intersection(bounds)
            wash(sheets.map { Sheet(frame: convert($0.frame, from: nil), soft: $0.soft, ground: $0.ground) }
                    .filter { $0.frame.intersects(shown) }, with: field)
        }
        CATransaction.commit()
    }

    /// Text is softened afresh as it scrolls.
    private func watchScrolling(_ sv: NSScrollView) {
        guard scrolling.isEmpty else { return }
        sv.contentView.postsBoundsChangedNotifications = true
        // At once, so the picture moves with the text.
        scrolling.observe(NSView.boundsDidChangeNotification, object: sv.contentView, queue: nil) { [weak self] _ in self?.update() }
    }

    /// The text under the strip at half size, blurred by `blur`, upright.
    private func soften(_ sv: NSScrollView) -> CGImage? {
        guard let text = sv.documentView, bounds.width > 0, bounds.height > 0 else { return nil }
        let r = convert(bounds, to: text)
        let scale: CGFloat = 0.5
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((r.width * scale).rounded(.up)),
                                         pixelsHigh: Int((r.height * scale).rounded(.up)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = r.size
        text.cacheDisplay(in: r, to: rep)
        return rep.cgImage.flatMap { Self.blurred($0, by: Self.blur * scale) }
    }

    /// `image` blurred by `radius` pixels, its edges held (no dark rim).
    nonisolated static func blurred(_ image: CGImage, by radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return context.createCGImage(output, from: input.extent)
    }
    nonisolated(unsafe) private static let context = CIContext()     // thread-safe

    /// Mask `layer`, which lies over `region`, by a field, which spans this view.
    private func mask(_ layer: CALayer?, by image: CGImage, under region: NSRect) {
        guard let layer else { return }
        let mask = layer.mask ?? CALayer()
        mask.frame = CGRect(x: bounds.minX - region.minX, y: bounds.minY - region.minY, width: bounds.width, height: bounds.height)
        mask.contents = image
        mask.contentsGravity = .resize
        if layer.mask !== mask { layer.mask = mask }
    }

    /// `view`'s layer masked along its top (where this view lies) by a field, whole below.
    private func mask(_ host: CALayer?, keeping image: CGImage, in view: NSView) {
        view.wantsLayer = true
        guard let host = host ?? view.layer else { return }
        let mask = host.mask ?? CALayer()
        let strip = mask.sublayers?.first ?? CALayer(), below = mask.sublayers?.dropFirst().first ?? CALayer()
        if strip.superlayer !== mask { mask.addSublayer(strip); mask.addSublayer(below) }
        mask.frame = host.bounds
        let r = view.convert(bounds, from: self)
        let h = r.height, flipped = host.isGeometryFlipped || view.isFlipped
        strip.frame = CGRect(x: 0, y: flipped ? 0 : host.bounds.height - h, width: host.bounds.width, height: h)
        strip.contents = image
        strip.contentsGravity = .resize
        strip.contentsScale = 1
        below.frame = CGRect(x: 0, y: flipped ? h : 0, width: host.bounds.width, height: host.bounds.height - h)
        below.backgroundColor = .black
        if host.mask !== mask { host.mask = mask }
    }

    /// Pages: each page's soft picture at g, then its ground at f (white until made).
    private func wash(_ pages: [Sheet], with field: Field) {
        while washes.count > pages.count {
            let gone = washes.removeLast()
            gone.soft.removeFromSuperlayer(); gone.ground.removeFromSuperlayer()
        }
        guard let layer, let paper else { return }
        while washes.count < pages.count {
            let pair = (soft: CALayer(), ground: CALayer())
            for l in [pair.soft, pair.ground] { l.contentsGravity = .resize; layer.addSublayer(l) }
            washes.append(pair)
        }
        for (wash, page) in zip(washes, pages) {
            let r = backingAlignedRect(page.frame, options: .alignAllEdgesNearest)
            wash.soft.frame = r
            wash.soft.contents = page.soft
            wash.soft.isHidden = page.soft == nil
            mask(wash.soft, by: field.g, under: r)
            wash.ground.frame = r
            wash.ground.backgroundColor = paper.cgColor
            wash.ground.contents = page.ground
            mask(wash.ground, by: field.f, under: r)
        }
    }

    /// The fields as alpha: one column, a point a pixel, the top row first, stretched across.
    private struct Field {
        let f: CGImage, g: CGImage, clearF: CGImage, clearG: CGImage

        init?(_ key: Key) {
            let h = Int(key.height)
            guard h > 0 else { return nil }
            // Smootherstep: level, with no bend, at both ends, so the eye finds no edge.
            func ease(_ t: CGFloat) -> CGFloat { let t = min(max(t, 0), 1); return t * t * t * (t * (6 * t - 15) + 10) }
            let shade = (0..<h).map { 1 - ease((CGFloat($0) + 0.5 - key.hold) / (key.height - key.hold)) }
            // g rises `softer` times as fast at first and levels off smoothly at 1.
            let f = shade.map { TitlebarHaze.strength * $0 }, g = shade.map { 1 - pow(1 - $0, TitlebarHaze.softer) }
            func image(_ alpha: [CGFloat]) -> CGImage? {
                var bytes = [UInt8](repeating: 0, count: h * 4)
                for (y, a) in alpha.enumerated() { bytes[y * 4 + 3] = UInt8((a * 255).rounded()) }
                guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
                return CGImage(width: 1, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            guard let f1 = image(f), let g1 = image(g), let f0 = image(f.map { 1 - $0 }), let g0 = image(g.map { 1 - $0 })
            else { return nil }
            (self.f, self.g, clearF, clearG) = (f1, g1, f0, g0)
        }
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


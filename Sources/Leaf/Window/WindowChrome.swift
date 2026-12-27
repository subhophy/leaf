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
/// `TitlebarHaze`, and over a page they take its tone.)
struct TitlebarBacking: NSViewRepresentable {
    let merge: TitlebarMerge
    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ v: Anchor, context: Context) {
        merge.add(v)
        v.merging = merge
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
        weak var merging: TitlebarMerge?
        /// Whether the title's pill lies over pages, as its glass says (`Pill`).
        private var onPaper = false { didSet { if onPaper != oldValue { inkTitle() } } }

        /// The title's ink in its pill's tone (the system makes a new field with each title).
        private func inkTitle() {
            guard let w = window, let field = TitlebarTitle.of(w).field, (field.appearance != nil) != onPaper else { return }
            field.appearance = onPaper ? NSAppearance(named: .aqua) : nil
            field.needsDisplay = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var monitor: Any?
        /// The control before the title that the button went down on, on its way.
        private weak var held: MarkView?

        /// Whether this event is of a click on the control before the title while that is drawn away from its place,
        /// carried with the title, or about to be: the system has other views there, or has moved it on before the
        /// button is up. The click counts as the button goes up.
        private func pressed(_ e: NSEvent) -> Bool {
            guard let w = window, e.window === w else { return false }
            if e.type == .leftMouseUp {
                defer { held = nil }
                held?.press()
                return held != nil
            }
            held = nil
            let shift = TitlebarTitle.of(w).leadOffset
            guard abs(shift) > 1 || LeafSplitView.panes(of: w)?.settled() != nil,
                  let mark = TitlebarBacking.mark(in: w) as? MarkView else { return false }
            let r = mark.convert(mark.bounds, to: nil).offsetBy(dx: shift, dy: 0), size = TitlebarHover.size
            guard abs(e.locationInWindow.x - r.midX) <= size.width / 2, abs(e.locationInWindow.y - r.midY) <= size.height / 2 else { return false }
            held = mark
            return true
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.removeAll()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] e in
                MainActor.assumeIsolated { self?.pressed(e) == true } ? nil : e
            }
            guard let w = window else { [pill, leading].forEach { $0.removeFromSuperview() }; titleViews = []; titleChanges = []; return }
            keyState.watch(w)                     // in the title bar SwiftUI takes it as inactive
            // What it backs moves with the sidebar and the toolbar; the hosts announce each move.
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification, .titlebarTitleMoved, .titlebarControlsMoved, .titlebarPaperMoved] {
                observers.observe(name, object: w) { [weak self] _ in self?.needsLayout = true }
            }
            place()
        }

        // Once a frame, however much moved (see `TitlebarHost.Anchor`).
        override func layout() { super.layout(); toneButtons(); place() }

        /// The window buttons have no pill, so over a page they take its tone, light or dark: the
        /// system draws them for the window's, and in a window at the back they are only a tint.
        private func toneButtons() {
            guard let w = window else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                .compactMap { w.standardWindowButton($0) }
            let area = buttons.filter { $0.window === w }.map { $0.convert($0.bounds, to: nil) }   // (none in full screen)
                .reduce(NSRect.null) { $0.union($1) }
            let page = area.isNull ? nil : TitlebarPaper.page(under: area, in: w, was: buttons.first?.appearance != nil)
            let tone: NSAppearance.Name? = page.map { Contrast.luminance($0) > 0.18 ? .aqua : .darkAqua }
            for b in buttons where b.appearance?.name != tone {
                b.appearance = tone.flatMap(NSAppearance.init(named:))
                b.needsDisplay = true
            }
        }

        /// A control's height, centred in the bar, from the ink of the first thing it backs to
        /// the ink of the last, with the room an icon has in its control on either side. What it
        /// backs is whatever shows of the title (its name, and the document icon while that is
        /// shown) and the controls after it.
        func place() {
            guard let w = window, let bar = w.standardWindowButton(.closeButton)?.superview else { return }
            func local(_ v: NSView) -> NSRect { bar.convert(v.bounds, from: v) }
            let icon = TitlebarBacking.pad
            let title = TitlebarTitle.of(w), at = title.place(), field = at?.field, documentIcon = w.standardWindowButton(.documentIconButton)
            watchTitle([field, documentIcon].compactMap { $0 })
            // The title's views where they rest or will, ahead of where the system has them now.
            var ink: [NSRect] = []
            if let at {
                // The text sits inside the field by its alignment insets.
                let i = at.field.alignmentRectInsets
                ink.append(NSRect(x: at.text.minX + i.left, y: at.text.minY,
                                  width: min(at.text.width, at.room - i.left), height: at.text.height))
                if let d = documentIcon, !d.isHiddenOrHasHiddenAncestor, d.alphaValue > 0, d.bounds.width > 0 {
                    ink.append(local(d).offsetBy(dx: at.ahead, dy: 0))
                }
            }
            ink += bar.subviews.compactMap { $0 as? any TitlebarLayer }
                .filter { $0.placement == .afterTitle && !$0.isHidden && $0.frame.width > 0 }
                .map { after in
                    // Beside the title, where it goes as this is laid out too.
                    var r = after.frame
                    if let at { r.origin.x = bar.backingAlignedRect(r.offsetBy(dx: at.text.maxX + TitlebarTitle.gap - r.minX, dy: 0),
                                                                    options: .alignAllEdgesNearest).minX }
                    return r.insetBy(dx: TitlebarHover.room, dy: 0)
                }
            backLeading(title, behind: at?.behind ?? 0, in: bar)
            guard let minX = ink.map(\.minX).min().map({ $0 - icon }),
                  let maxX = ink.map(\.maxX).max().map({ $0 + icon }) else {
                pill.isHidden = true; return
            }
            if pill.superview !== bar { bar.addSubview(pill, positioned: .below, relativeTo: nil) }
            let h = TitlebarHover.size.height
            pill.frame = bar.backingAlignedRect(NSRect(x: minX - (at?.behind ?? 0), y: bar.bounds.midY - h / 2, width: maxX - minX, height: h),
                                                options: .alignAllEdgesNearest)
            pill.isHidden = false
            title.carry(pill)
            merging?.apply()                                  // a title just back is still on its way out
            if title.rests { keepClear(of: bar, in: w) }      // (on the way, the two are not where they will be)
            inkTitle()
        }

        /// Draws the title and its pill as far in as `merged` has them from there (`TitlebarMerge`), and says how.
        func merge(_ merged: (NSPoint) -> TitlebarMerged?) -> TitlebarMerged? {
            guard let w = window else { return nil }
            let how = merged(pill.convert(NSPoint(x: pill.bounds.midX, y: pill.bounds.midY), to: nil))
            pill.mergeContent(how)
            if let title = TitlebarTitle.of(w).carrier, title.window === w { title.mergeContent(how) }
            return how
        }

        /// The pill under the control before the title, as high as the others, on its centre.
        private func backLeading(_ title: TitlebarTitle, behind: CGFloat, in bar: NSView) {
            guard let x = title.leading() else {
                leading.isHidden = true; return
            }
            if leading.superview !== bar { bar.addSubview(leading, positioned: .below, relativeTo: nil) }
            let size = TitlebarHover.size
            leading.frame = bar.backingAlignedRect(NSRect(x: x - behind - size.width / 2, y: bar.bounds.midY - size.height / 2,
                                                          width: size.width, height: size.height), options: .alignAllEdgesNearest)
            leading.isHidden = false
            title.carry(leading)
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
                    DispatchQueue.main.async { if room.after != after { room.after = after; Room.last = after } }
                }
            }
        }

        /// Places the pill again whenever one of the title's views moves, resizes, shows or hides.
        private func watchTitle(_ views: [NSView]) {
            guard views.map(ObjectIdentifier.init) != titleViews.map(ObjectIdentifier.init) else { return }
            titleViews = views
            // After the change, never inside the system's own layout of the title.
            let replace = { [weak self] in DispatchQueue.main.async { self?.needsLayout = true } }
            titleChanges = views.flatMap { v in [
                v.observe(\.frame) { _, _ in replace() },
                v.observe(\.isHidden) { _, _ in replace() },
                v.observe(\.alphaValue) { _, _ in replace() },
            ] }
        }
    }

    /// The control before the title in `window`, if it shows one.
    static func mark(in window: NSWindow) -> NSView? {
        Mark.views.allObjects.first { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// How far the pill reaches past the ink it backs: the room an icon has in its control.
    static let pad = (TitlebarHover.size.width - TitlebarHover.glyph.width) / 2

    /// The room a control before the title (the sidebar button, in the toolbar) keeps after its
    /// pill, so that the title's pill starts one gap (`TitlebarStrip.spacing`) after it: the
    /// system lays the title out after the toolbar's items, so the room moves the title. It
    /// follows the title's pill as it grows (the document icon shows beside the name when you
    /// point at it or click it) and shrinks.
    @MainActor final class Room: ObservableObject {
        @Published var after = Room.last
        /// What a window that shows such a control again starts with, so its title needs no second move.
        fileprivate static var last: CGFloat = 0
    }

    /// Marks the control a `Room` is for, to measure its pill.
    struct Mark: NSViewRepresentable {
        let room: Room
        /// What the control does, for a click on it on its way (see `Anchor.pressed`).
        let press: () -> Void
        func makeNSView(context: Context) -> MarkView { MarkView() }
        func updateNSView(_ v: MarkView, context: Context) { v.room = room; v.press = press }
        @MainActor fileprivate static let views = NSHashTable<MarkView>.weakObjects()
    }

    final class MarkView: NSView {
        weak var room: Room?
        var press: () -> Void = {}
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
    /// keeps the content off the window's edge. Their knobs are short (`ShortScroller`). Safe to
    /// call on every layout.
    func keepOverlayScrollers() {
        guard !(verticalScroller is ShortScroller) else { return }
        let vertical = ShortScroller()
        verticalScroller = vertical
        horizontalScroller = ShortScroller()
        vertical.watchPointer(in: self)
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
        // What the bar covers, or in full screen, where it covers nothing, the controls' band.
        let covered = titled ? TitlebarHover.band(max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY)) : 0
        hazeUnderTitlebar(softEdge ? covered : 0, paper: paper)
        let room = paper == nil ? covered : 0
        // The scroller starts below the bar in every pane, whether the content does or not.
        if abs(scrollerInsets.top - (covered - room)) > 0.5 { scrollerInsets.top = covered - room }
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - room) > 0.5 else { return }
        let wasAtTop = isAtTop, text = documentView as? LeafTextView, place = wasAtTop ? nil : text?.place()
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = room
        contentInsets = insets
        if wasAtTop { scrollToTop() } else if let place { text?.restore(place) }
    }

    /// The haze under a title bar `covered` points high (`TitlebarHaze`); none with no bar.
    private func hazeUnderTitlebar(_ covered: CGFloat, paper: NSColor?) {
        let haze = titlebarHaze
        guard covered > 0 else {
            haze?.fade(shown: false)
            layer?.mask = nil
            return
        }
        let view = haze ?? TitlebarHaze()
        haze?.fade(shown: true)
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

/// The window's edge, one line all round, over pages and panes alike: macOS draws a faint rim
/// 1 pt inside every window's edge, which shows on the theme's panes but not on white paper,
/// so a page seemed to reach a point further than the editor. A 1 pt line of the panes' own
/// colour round the window, following its rounded corners, gives the edge one look all round
/// (over a pane it is the pane's own colour, so unseen). Opaque panes as white as a page need none:
/// the rim shows on neither, and the line would cut the shade round the pages. Nor does a window in
/// full screen, which has no edge.
struct WindowEdge: ViewModifier {
    var look: Look
    @State private var fullScreen = false

    func body(content: Content) -> some View {
        content.overlay {
            if !fullScreen, look.isClear || !look.panesLikePaper {
                PaneBackground(look: look, textured: false)   // a 1 pt line: the paper's average is enough
                    .mask { outline }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
        }
        .background(FullScreen(on: $fullScreen))
    }

    /// Whether the window is in full screen: from when it has got there until it starts to leave.
    private struct FullScreen: NSViewRepresentable {
        @Binding var on: Bool
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ v: Probe, context: Context) {
            v.report = { now in DispatchQueue.main.async { if on != now { on = now } } }   // never during a view update
        }

        final class Probe: NSView {
            var report: (Bool) -> Void = { _ in }
            private let observers = Observers()

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                observers.removeAll()
                guard let w = window else { return }
                observers.observe(NSWindow.didEnterFullScreenNotification, object: w) { [weak self] _ in self?.report(true) }
                observers.observe(NSWindow.willExitFullScreenNotification, object: w) { [weak self] _ in self?.report(false) }
                report(w.styleMask.contains(.fullScreen))
            }
        }
    }

    @ViewBuilder private var outline: some View {
        if #available(macOS 26.0, *) {
            // All but the window's shape 1 pt in, so nothing shows between the line and the corners.
            Rectangle()
                .overlay { ConcentricRectangle().padding(1).blendMode(.destinationOut) }
                .compositingGroup()
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(lineWidth: 1)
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
    /// Whether a textured paper (`PaperGrain`) shows its texture, or only its average colour.
    var textured = true

    var body: some View {
        if look.isClear {
            ZStack {
                MaterialBackground(dark: look.palette.isDark)
                if textured && look.palette.grain {
                    Color(nsColor: look.texturedPaneColor).opacity(look.paneOpacity)
                    PaperSurface(palette: look.palette, opaque: false)
                } else {
                    Color(nsColor: look.paneColor).opacity(look.paneOpacity)
                }
            }
        } else if textured && look.palette.grain {
            PaperSurface(palette: look.palette, opaque: true)
        } else {
            Color(nsColor: look.palette.background)
        }
    }
}

/// A textured paper's surface (`PaperGrain`): its texture, over its base colour when opaque,
/// at `strength` times the paper's own.
struct PaperSurface: NSViewRepresentable {
    var palette: EditorPalette
    var opaque: Bool
    var strength = 1.0

    func makeNSView(context: Context) -> PaperView { PaperView() }
    func updateNSView(_ v: PaperView, context: Context) {
        v.set(palette: palette, opaque: opaque, strength: strength)
    }

    /// Paper as layers: the base colour fills the view and copies of one texture tile cover it,
    /// so Core Animation repeats the tile instead of the view painting every pixel.
    final class PaperView: NSView {
        private var key = "", base: NSColor?, texture: PaperGrain.Texture?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func set(palette: EditorPalette, opaque: Bool, strength: Double) {
            let key = "\(palette.name)|\(opaque)|\(strength)"
            guard key != self.key else { return }
            self.key = key
            base = opaque ? PaperGrain.base(ink: palette.text, paper: palette.background) : nil
            texture = PaperGrain.texture(ink: palette.text, paper: palette.background, strength: strength)
            layer?.sublayers = nil
            needsLayout = true
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            layer?.sublayers = nil
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let layer else { return }
            layer.backgroundColor = base?.cgColor
            layer.masksToBounds = true
            let scale = max(1, Int((window?.backingScaleFactor ?? 2).rounded()))
            guard let image = texture?.tile(scale: scale) else { layer.sublayers = nil; return }
            let side = PaperGrain.tile
            let columns = Int((bounds.width / side).rounded(.up)), rows = Int((bounds.height / side).rounded(.up))
            var tiles = layer.sublayers ?? []
            while tiles.count < columns * rows {
                let tile = CALayer()
                tile.contents = image
                tile.contentsScale = CGFloat(scale)
                tile.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
                layer.addSublayer(tile)
                tiles.append(tile)
            }
            for (i, tile) in tiles.enumerated() {
                tile.isHidden = i >= columns * rows
                if !tile.isHidden {
                    tile.frame = CGRect(x: CGFloat(i % columns) * side, y: CGFloat(i / columns) * side,
                                        width: side, height: side)
                }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A standard macOS material (NSVisualEffectView) blurring the desktop behind the window, for
/// the content layer. Apple's guidelines keep Liquid Glass for controls and navigation; content
/// such as the editor uses materials instead.
struct MaterialBackground: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> MaterialView { MaterialView() }

    func updateNSView(_ v: MaterialView, context: Context) {
        // .sidebar is the most see-through of the standard materials, but greys a light desktop;
        // .headerView keeps it light.
        v.material = dark ? .sidebar : .headerView
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // match the theme's text colours
        v.lift.isHidden = dark
    }

    final class MaterialView: NSVisualEffectView {
        /// Light added evenly over the light material, which alone greys what is behind it a
        /// little, so a see-through light pane is as bright as an opaque one. Inside the
        /// material's own view, so it always has the material to add to: beside it, where the two
        /// are masked (`WindowEdge`), it was drawn on its own, nearly black.
        let lift = LiftView()

        init() {
            super.init(frame: .zero)
            blendingMode = .behindWindow
            state = .active                // the same in background windows as in the key window
            addSubview(lift)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    /// The light, and over it white that keeps only what is darker (`darken`): the sum can pass
    /// white, and a display with room above white (while anything in HDR is on screen) shows that,
    /// so the panes shone brighter than the pages, which then looked grey or yellowish.
    final class LiftView: NSView {
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            autoresizingMask = [.width, .height]
            for (grey, blend) in [(0.08, "linearDodgeBlendMode"), (1, "darkenBlendMode")] as [(CGFloat, String)] {
                let light = CALayer()
                light.backgroundColor = CGColor(gray: grey, alpha: 1)
                light.compositingFilter = blend
                light.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                layer?.addSublayer(light)
            }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

/// How content under the title bar fades, as in ChatGPT's or Safari's Mac windows: it dissolves
/// into what lies behind it, every letter crisp, no blur. One even strip across the window, so
/// content runs under every pill alike: `f`, how much is faded, `strength` from the window's
/// top edge down to the pills' middle, then easing out (smootherstep, level with no bend at
/// both ends) by `reach` title bar heights, so the eye finds no line where it ends. Nothing is
/// painted over, so nothing can glow. Text is masked by 1 − f into the pane's own background,
/// opaque or see-through. A page is washed at f by its own ground (`Sheet.ground`, its most
/// common colour: white for paper, dark for a dark slide), flat, so no shape of the page is
/// carried across an edge; over the pages only (`limit`), so the gap beside a page is untouched.
final class TitlebarHaze: NSView {
    private var covered: CGFloat = 0
    private var paper: NSColor?
    private var sheets: [Sheet] = []
    /// What the fields were last drawn for, and the drawings.
    private var drawn: (key: Key, field: Field)?
    /// Over each page, its ground at f.
    private var washes: [CALayer] = []
    private let observers = Observers()

    /// How much is faded at most (beside the pills content has all but gone), and how far down,
    /// in title bar heights, it has cleared.
    nonisolated static let strength: CGFloat = 0.95, reach: CGFloat = 1.4

    /// The fields: held down to `hold`, clear by `height`.
    private struct Key: Equatable {
        var hold: CGFloat, height: CGFloat
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.removeAll()
        guard let w = window else { return }
        // Pills move with the sidebar and the views; pages move under them.
        for name in [Notification.Name.titlebarTitleMoved, .titlebarControlsMoved, .titlebarPaperMoved] {
            observers.observe(name, object: w) { [weak self] _ in self?.needsLayout = true }
        }
    }

    // Once a frame, however much moved (see `TitlebarHost.Anchor`).
    override func layout() { super.layout(); update() }

    /// Comes or goes softly, as the controls do (`TitlebarMerge`), and stays for the next time.
    func fade(shown: Bool) {
        let alpha: CGFloat = shown ? 1 : 0
        guard alphaValue != alpha, let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.animation(forKey: "fade") == nil ? Float(alphaValue) : layer.presentation()?.opacity
        fade.toValue = alpha
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        alphaValue = alpha
        layer.add(fade, forKey: "fade")
    }

    func set(covered: CGFloat, paper: NSColor?) {
        self.covered = covered
        self.paper = paper
        needsLayout = true
    }

    /// A page under the bar: where it is (window coordinates, whole) and, once found, its
    /// ground colour.
    struct Sheet {
        var frame: NSRect, ground: CGColor?
    }

    /// Haze the pages only.
    func limit(to sheets: [Sheet]) {
        self.sheets = sheets
        needsLayout = true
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
            mask(sv, keeping: field.clear)
        } else {
            sv.layer?.mask = nil
            let shown = convert(sv.contentView.frame, from: sv).intersection(bounds)
            wash(sheets.map { Sheet(frame: convert($0.frame, from: nil), ground: $0.ground) }
                    .filter { $0.frame.intersects(shown) }, with: field)
        }
        CATransaction.commit()
    }

    /// Mask `layer`, which lies over `region`, by a field, which spans this view.
    private func mask(_ layer: CALayer?, by image: CGImage, under region: NSRect) {
        guard let layer else { return }
        let mask = layer.mask ?? CALayer()
        mask.frame = CGRect(x: bounds.minX - region.minX, y: bounds.minY - region.minY, width: bounds.width, height: bounds.height)
        mask.contents = image
        mask.contentsGravity = .resize
        if layer.mask !== mask { layer.mask = mask }
    }

    /// Text: the scroll view's layer masked along its top by a field, whole below.
    private func mask(_ sv: NSScrollView, keeping image: CGImage) {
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

    /// Pages: each page's ground at f (`paper` until made).
    private func wash(_ pages: [Sheet], with field: Field) {
        while washes.count > pages.count { washes.removeLast().removeFromSuperlayer() }
        guard let layer, let paper else { return }
        while washes.count < pages.count {
            let new = CALayer()
            layer.addSublayer(new)
            washes.append(new)
        }
        for (wash, page) in zip(washes, pages) {
            let r = backingAlignedRect(page.frame, options: .alignAllEdgesNearest)
            wash.frame = r
            wash.backgroundColor = page.ground ?? paper.cgColor
            mask(wash, by: field.f, under: r)
        }
    }

    /// The field as alpha, f and 1 − f: one column, a point a pixel, the top row first,
    /// stretched across.
    private struct Field {
        let f: CGImage, clear: CGImage

        init?(_ key: Key) {
            let h = Int(key.height)
            guard h > 0 else { return nil }
            // Smootherstep: level, with no bend, at both ends, so the eye finds no edge.
            func ease(_ t: CGFloat) -> CGFloat { let t = min(max(t, 0), 1); return t * t * t * (t * (6 * t - 15) + 10) }
            let shade = (0..<h).map { 1 - ease((CGFloat($0) + 0.5 - key.hold) / (key.height - key.hold)) }
            let f = shade.map { TitlebarHaze.strength * $0 }
            func image(_ alpha: [CGFloat]) -> CGImage? {
                var bytes = [UInt8](repeating: 0, count: h * 4)
                for (y, a) in alpha.enumerated() { bytes[y * 4 + 3] = UInt8((a * 255).rounded()) }
                guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
                return CGImage(width: 1, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            guard let shown = image(f), let clear = image(f.map { 1 - $0 }) else { return nil }
            (self.f, self.clear) = (shown, clear)
        }
    }
}

/// A scroller with a short knob: a `share` of the length macOS gives it (the visible part of the
/// track), and never under `shortest`. Where the knob stands is a share of the track it leaves
/// free, so it still runs from end to end. It also shows while the pointer is near it.
final class ShortScroller: NSScroller {
    private static let share: CGFloat = 0.75, shortest: CGFloat = 60

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    /// The document's visible share, as the scroll view set it; only the drawn knob is shorter.
    private var visibleShare: CGFloat = 1
    override var knobProportion: CGFloat {
        get { visibleShare }
        set {
            visibleShare = newValue
            let slot = rect(for: .knobSlot), track = max(slot.width, slot.height)
            super.knobProportion = newValue < 1 && track > Self.shortest
                ? max(newValue * Self.share, Self.shortest / track) : newValue       // 1: all in view, no knob
        }
    }

    /// The shortest knob is a share of the track, so it goes with the track's length.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        knobProportion = visibleShare
    }

    /// No track: under the pointer, macOS widens the knob and lays a pale strip behind it, as
    /// high as the pane. The knob still widens; the strip isn't drawn.
    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    /// The whole capsule, in the system's own colours: a knob in its style's tone with a hairline
    /// rim in the other, as macOS draws its default knob, so it shows over anything it passes,
    /// a white page or a dark ground beside it, in any theme. Left to itself, macOS paints a subclass's knob a point
    /// wider than the layer it goes in, which cuts one side flat, and pales it while it widens.
    override func drawKnob() {
        let knob = rect(for: .knob), radius = min(knob.width, knob.height) / 2
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let isLightKnob = knobStyle == .light || (knobStyle == .default && isDark)
        let capsule = NSBezierPath(roundedRect: knob.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
        (isLightKnob ? NSColor(white: 1, alpha: 0.55) : NSColor(white: 0, alpha: 0.5)).setFill()
        capsule.fill()
        (isLightKnob ? NSColor(white: 0, alpha: 0.35) : NSColor(white: 1, alpha: 0.45)).setStroke()
        capsule.lineWidth = 1
        capsule.stroke()
    }

    /// Follow the pointer over the whole of `view`, the scroll view this scroller belongs to.
    func watchPointer(in view: NSScrollView) {
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                            owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard let view = superview as? NSScrollView, view.verticalScroller === self else { return }
        if view.convert(event.locationInWindow, from: nil).x > view.bounds.maxX - 28 { view.flashScrollers() }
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


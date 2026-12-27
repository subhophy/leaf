import AppKit
import SwiftUI

/// NSSplitView whose divider is the boundary itself: a 3 pt gap between the panes, which share
/// one background, so the window reads as one seamless surface: nothing marks the boundary at
/// rest (beside the editor the PDF always fills its pane, so the page's own edge shows it; where
/// the editor is as white as the page, a soft shade on the editor's side does, `seam`), and
/// the page's edge lights up in the accent colour while the pointer is over the divider or drags
/// it (`DividerGlow`, as on the sidebar's edge). The divider can be grabbed `reach` into the
/// trailing pane too, like the system's thin dividers. Only into that one: scrollers sit at a
/// pane's trailing edge, so the leading pane's edge at the divider is its scroller's. In the grab
/// area the split view, not the pane, takes the click and keeps the cursor: the PDF sets its own
/// cursor as the pointer moves, so moves over the grab area stop here.
final class LeafSplitView: NSSplitView {
    override var dividerThickness: CGFloat { slide?.gap ?? Self.gap }
    /// The gap between the panes while both show; it opens and closes with a pane that comes or goes.
    static let gap: CGFloat = 3
    /// How far the grab area reaches into the trailing pane.
    static let reach: CGFloat = 12

    /// The divider's highlight.
    private lazy var glow = DividerGlow(in: self, edge: { [weak self] in
        guard let self, self.dividerRect != .zero else { return nil }
        return (self.dividerRect, self.dividerRect.minX + self.dividerThickness)
    }, hovered: { [weak self] over in
        if over { self?.keepCursor() } else { self?.leaveDivider() }
    })
    /// The highlight on the sidebar's edge, in the window's sidebar split view (the system's,
    /// around this one): the edge is where these panes start, and it lights up where that split
    /// view takes the click.
    private var sidebarGlow: DividerGlow?
    private func makeSidebarGlow() {
        guard sidebarGlow == nil, let outer = PaneSlide.outer(of: self) else { return }
        sidebarGlow = DividerGlow(in: outer, edge: { [weak self, weak outer] in
            guard let self, let outer, let side = outer.arrangedSubviews.first,
                  !side.isHidden, !outer.isSubviewCollapsed(side) else { return nil }
            let x = outer.convert(self.bounds, from: self).minX
            return (NSRect(x: x - Self.reach, y: outer.bounds.minY, width: 2 * Self.reach, height: outer.bounds.height), x)
        })
        sidebarGlow?.place()
    }
    /// The system's view for a split view's divider.
    static func isDivider(_ v: NSView) -> Bool { NSStringFromClass(type(of: v)) == "NSSplitDividerView" }

    /// Whether the panes are as white as a page, so the page's edge doesn't show beside the
    /// editor: a soft shade then falls from the page onto the editor, as from a sheet lying on it.
    var seam = false { didSet { if seam != oldValue { placeSeam() } } }
    /// How far the shade reaches into the editor, and how dark it starts at the page's edge. It
    /// falls off as (1 - x)², like a soft shadow, so no line shows where it starts or ends.
    static let seamWidth: CGFloat = 8, seamStrength = 0.07
    /// How far it fades out at the top and bottom, so it meets the window's edge (`WindowEdge`)
    /// without a step.
    static let seamEnds: CGFloat = 16
    private lazy var shade: CAGradientLayer = {
        let l = CAGradientLayer()
        l.zPosition = 0.5                           // over the panes, under the highlight (1)
        l.startPoint = CGPoint(x: 1, y: 0.5)
        l.endPoint = CGPoint(x: 0, y: 0.5)
        let steps = (0...8).map { Double($0) / 8 }
        l.locations = steps.map { NSNumber(value: $0) }
        l.colors = steps.map { NSColor.black.withAlphaComponent(Self.seamStrength * (1 - $0) * (1 - $0)).cgColor }
        let ends = CAGradientLayer()                // top to bottom by default, alike both ways
        ends.colors = [CGColor.clear, CGColor.black, CGColor.black, CGColor.clear]
        l.mask = ends
        wantsLayer = true
        layer?.addSublayer(l)
        return l
    }()
    /// The shade on the page's edge, over the panes' height; it fades with the gap as a pane comes
    /// or goes.
    private func placeSeam() {
        let gap = dividerRect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shade.isHidden = !seam || gap == .zero
        guard !shade.isHidden else { return }
        let edge = gap.minX + dividerThickness
        shade.opacity = Float(min(1, dividerThickness / Self.gap))
        shade.frame = backingAlignedRect(NSRect(x: edge - Self.seamWidth, y: gap.minY, width: Self.seamWidth,
                                                height: gap.height), options: .alignAllEdgesNearest)
        if let ends = shade.mask as? CAGradientLayer {
            ends.frame = shade.bounds
            let share = NSNumber(value: Double(min(0.5, Self.seamEnds / max(gap.height, 1))))
            ends.locations = [0, share, NSNumber(value: 1 - share.doubleValue), 1]
        }
    }

    private var tracking: NSTrackingArea?

    /// Where the first divider is, with its grab margin; empty while one pane is hidden.
    var dividerRect: NSRect {
        guard let first = arrangedSubviews.first, !arrangedSubviews.contains(where: \.isHidden) else { return .zero }
        return NSRect(x: first.frame.maxX, y: bounds.minY, width: dividerThickness + Self.reach, height: bounds.height)
    }

    /// Nothing is drawn in the gap: the pane colour fills it.
    override func drawDivider(in rect: NSRect) {}

    /// Nor at the sidebar's edge: the window's sidebar split view (the system's, around this
    /// one) draws a faint line there, a layer in its divider view. Only that layer is hidden;
    /// the divider still takes its drags.
    private func hideSidebarLine() {
        var up = superview
        while let v = up {
            if let split = v as? NSSplitView {
                for divider in split.subviews where Self.isDivider(divider) {
                    for line in divider.layer?.sublayers ?? [] where !line.isHidden { line.isHidden = true }
                }
            }
            up = v.superview
        }
    }

    /// The window's panes, if it has any.
    static func panes(of window: NSWindow) -> LeafSplitView? { all.allObjects.first { $0.window === window } }
    private static let all = NSHashTable<LeafSplitView>.weakObjects()

    /// Every move of the divider resizes the panes, though not every one lays the split view out.
    private let resizes = Observers()
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resizes.removeAll()
        guard window != nil else { return }
        Self.all.add(self)
        resizes.observe(NSSplitView.didResizeSubviewsNotification, object: self, queue: nil) { [weak self] _ in
            self?.glow.place()                    // at once, so it moves with the edge
            self?.placeSeam()
        }
        // The sidebar's split view lays out its divider (and the line) as it tiles, after this
        // is in the window, and again as the sidebar comes and goes.
        resizes.observe(NSSplitView.didResizeSubviewsNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let split = note.object as? NSSplitView, split !== self, self.isDescendant(of: split) else { return }
            self.hideSidebarLine()
            self.sidebarGlow?.place()
        }
        DispatchQueue.main.async { [weak self] in
            self?.hideSidebarLine()
            self?.makeSidebarGlow()
        }
    }

    /// The grab area takes the click, also where it reaches over the trailing pane.
    override func hitTest(_ point: NSPoint) -> NSView? {
        dividerRect.contains(superview.map { convert(point, from: $0) } ?? point) ? self : super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: dividerRect, options: [.cursorUpdate, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
        glow.place()
        placeSeam()
    }

    /// After both panes are shown again: the divider's place, as a share of the width, held
    /// until `holdUntil` while the window settles (the sidebar may slide in or out with it). Only
    /// while both panes are shown: with one hidden there is no divider, and placing it would show
    /// the hidden pane again.
    var heldShare: CGFloat?
    var holdUntil = Date.distantPast
    /// A sliding divider (see `PaneSlide`): placed in each layout, so in the same pass as the
    /// sidebar when that comes or goes too (which lays the split view out again).
    weak var slide: PaneSlide? { didSet { needsLayout = true } }
    /// The panes settling with no slide (see `settles`): what they leave of the window's
    /// width in the end, the left one's share of the rest, and until when.
    private(set) var settling: (beside: CGFloat, share: CGFloat, holds: Bool, until: Date)?
    /// The window's width: the room the panes end with is that less what is beside them, so it
    /// stays right if the window is resized meanwhile.
    var windowWidth: CGFloat { window?.frame.width ?? bounds.width }

    /// The panes end with the room `end`, `share` of it on the left, but the system lays them
    /// out on its own meanwhile, for `time`: as the sidebar comes or goes on its own, or for a
    /// moment after a slide that it ends (the title still catching up). Then whatever is placed
    /// by them goes by their frames again (`titlebarControlsMoved`), should those differ.
    /// `holds`: the trailing pane keeps its width meanwhile.
    func settles(end: CGFloat, share: CGFloat, holds: Bool = false, for time: TimeInterval) {
        let until = Date().addingTimeInterval(time)
        settling = (windowWidth - end, share, holds, until)
        DispatchQueue.main.asyncAfter(deadline: .now() + until.timeIntervalSinceNow) { [weak self] in
            guard let self, self.settling?.until == until else { return }
            self.settling = nil
            if let w = self.window { NotificationCenter.default.post(name: .titlebarControlsMoved, object: w) }
        }
    }
    /// The sidebar beside it as it last came or went (see `pace`).
    var sidebarMove: PaneSlide.Sidebar?
    /// How far along the sidebar is as it comes or goes, 0 to 1, for what moves with it; nil when it doesn't.
    var pace: CGFloat? {
        guard settled() != nil, slide?.follows != false else { return nil }
        return sidebarMove.map(PaneSlide.progress(of:))
    }
    /// Whether the sidebar beside it shows once the window settles (nil: none).
    var sidebarShown: Bool?

    /// The panes that show once the window settles, by index, and where, in this view's
    /// coordinates as they are now; nil while they rest. As a slide ends, or the sidebar beside
    /// it has come or gone: as frames laid out meanwhile don't tell (the system may slide this
    /// view along at its old width, or lay out its panes after it).
    func settled() -> [(index: Int, rect: CGRect)]? {
        if let slide { return slide.ending(in: self) }
        guard let s = settling, Date() < s.until else { settling = nil; return nil }
        return panes(ending: windowWidth - s.beside, share: s.share, showing: arrangedSubviews.map { !$0.isHidden })
    }

    /// The panes `showing` (left, right) in the room `end` they end with, `share` of it on the
    /// left when both show: against the window's edge, which stays put while the sidebar comes
    /// or goes at the other side (the views between may slide along meanwhile).
    func panes(ending end: CGFloat, share: CGFloat, showing: [Bool]) -> [(index: Int, rect: CGRect)] {
        let edge = window?.contentView.map { convert($0.bounds, from: $0).maxX } ?? bounds.maxX
        let h = bounds.height, x0 = edge - end
        guard showing == [true, true] else {
            return showing.indices.filter { showing[$0] }.map { ($0, CGRect(x: x0, y: 0, width: end, height: h)) }
        }
        let left = ((end - Self.gap) * share).rounded()
        return [(0, CGRect(x: x0, y: 0, width: left, height: h)),
                (1, CGRect(x: x0 + left + Self.gap, y: 0, width: end - left - Self.gap, height: h))]
    }

    /// Dragging the sidebar's edge resizes only the pane beside it, down to its least width: the
    /// trailing pane holds its own, as in Mail, so its page isn't scaled at every step. A window
    /// resized shares the change between the panes, as does a sidebar edge once the leading pane
    /// has no more to give (half its least width, in a room too small for both panes' own). Decided
    /// before the panes are resized, so each is laid out once a step: it is the sidebar's edge if the
    /// sidebar's width changed in a window that kept its own.
    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width, arrangedSubviews.count == 2 {
            let was = around
            around = widthsAround
            let sidebarMoved = around?.window == was?.window && around?.sidebar != was?.sidebar
            let left = newSize.width - dividerThickness - arrangedSubviews[1].frame.width
            let both = !arrangedSubviews.contains(where: \.isHidden)
            let dragged = sidebarMoved && settled() == nil && (heldShare == nil || Date() >= holdUntil) && both
            if dragged { draggedShut = newSize.width > windowWidth - 1 }
            // (A leading pane that gets wider is never too narrow for that: past its least, the trailing one would grow.)
            let least = min(leastLeading(in: newSize.width - dividerThickness), arrangedSubviews[0].frame.width)
            holdsTrailing = dragged && left >= least || both && settling?.holds == true && settled() != nil
        }
        let old = bounds.width - dividerThickness, first = arrangedSubviews.first?.frame.width ?? 0
        super.setFrameSize(newSize)               // resizes the panes, asking the delegate which
        if holdsTrailing || settled() != nil || heldShare != nil { shareWanted = nil }
        else if old > 0, bounds.width - dividerThickness != old { keepLeast(from: old, sharing: shareWanted ?? first / old) }
        holdsTrailing = false
    }
    /// The leading pane's share before a pane was at its least width as the window got narrower: the panes go back to it
    /// as the window gets wider.
    private var shareWanted: CGFloat?
    /// A window resized shares the change between the panes, neither getting narrower than its least width (as in a drag
    /// of the divider), however fast the room went from `old` to that. (Panes that the sidebar's edge took further in a
    /// room too small for both stay so.)
    private func keepLeast(from old: CGFloat, sharing share: CGFloat) {
        let room = bounds.width - dividerThickness, least = least(in: room)
        guard least.whole || self.least(in: old).whole || shareWanted != nil,
              arrangedSubviews.count == 2, !arrangedSubviews.contains(where: \.isHidden) else { return }
        let wanted = (room * share).rounded(), x = min(max(wanted, least.left), room - least.right)
        shareWanted = x == wanted ? nil : share
        if abs(arrangedSubviews[0].frame.width - x) >= 1 { setPosition(x, ofDividerAt: 0) }
    }
    /// The panes' least widths in the `room` of both: their own (`whole`), or where that is too small for both, the room
    /// in the same proportion.
    func least(in room: CGFloat) -> (left: CGFloat, right: CGFloat, whole: Bool) {
        let own = (delegate as? ShareHolder)?.least ?? (left: 0, right: 0), both = own.left + own.right
        guard room < both else { return (own.left, own.right, true) }
        let left = (max(room, 0) * own.left / both).rounded()
        return (left, max(room, 0) - left, false)
    }
    /// How narrow the leading pane gets, in the `room` of both, for the trailing one to hold its width.
    func leastLeading(in room: CGFloat) -> CGFloat {
        let own = (delegate as? ShareHolder)?.least.left ?? 0
        return least(in: room).whole ? own : own / 2
    }
    /// Whether the sidebar went by its edge being dragged shut, the leading pane taking all its room: that pane
    /// gives the room back when the sidebar comes again (see `SplitPane.updateNSView`), or the trailing pane would
    /// end narrower each time round.
    var draggedShut = false
    /// Whether the trailing pane keeps its width as this is resized.
    private(set) var holdsTrailing = false
    /// The widths of the window and its sidebar when this last changed its own or was laid out: as a window
    /// is set up, its sidebar gets its width only after this has its own.
    private var around: (window: CGFloat, sidebar: CGFloat)?
    private var widthsAround: (window: CGFloat, sidebar: CGFloat)? {
        window.map { ($0.frame.width, PaneSlide.outer(of: self)?.arrangedSubviews.first?.frame.width ?? 0) }
    }

    override func layout() {
        super.layout()
        around = widthsAround
        if let x = slide?.position(in: self) {
            if let first = arrangedSubviews.first, abs(first.frame.width - x) > 0.5 { setPosition(x, ofDividerAt: 0) }
        } else if let share = heldShare, Date() < holdUntil, !arrangedSubviews.contains(where: \.isHidden) {
            // In the room the panes end with: in a narrow window the system may give it only after
            // the slide. And exactly there: half a point off would lay the text out again.
            let room = settling.flatMap { Date() < $0.until ? windowWidth - $0.beside : nil } ?? bounds.width
            let x = ((room - dividerThickness) * share).rounded()
            if let first = arrangedSubviews.first, abs(first.frame.width - x) > 0.1 { setPosition(x, ofDividerAt: 0) }
        } else {
            heldShare = nil
        }
        updateTrackingAreas()                     // the divider may have moved
    }

    /// While the pointer is over the grab area: its moves, kept from the panes.
    private var moves: Any?
    private func keepCursor() {
        NSCursor.resizeLeftRight.set()
        moves = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] e in
            guard let self, e.window === self.window,
                  self.dividerRect.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
            NSCursor.resizeLeftRight.set()
            return nil
        }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { glow.end(); sidebarGlow?.end(); sidebarGlow = nil }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Cursor updates that the panes leave unhandled (the PDF view's, for one, while it scrolls)
    /// come up the responder chain to here, so the resize cursor is set only over the divider.
    override func cursorUpdate(with event: NSEvent) {
        if glow.dragging || dividerRect.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// Off the divider: back to the arrow at once, and let the pane underneath set its own
    /// cursor (the text view's I-beam) rather than keep the resize cursor until it does.
    private func leaveDivider() {
        if let moves { NSEvent.removeMonitor(moves) }
        moves = nil
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard dividerRect.contains(p) else { return super.mouseDown(with: event) }
        heldShare = nil
        shareWanted = nil
        draggedShut = false
        glow.press()
        super.mouseDown(with: event)              // NSSplitView tracks the drag until the mouse goes up
        glow.look()                               // it may let go beside the divider
    }
}

/// Two SwiftUI views side by side in a `LeafSplitView`. The divider position is remembered.
/// Either pane can be hidden (`showLeft`, `showRight`); the other then fills the width, with no
/// divider, and both panes' views live on, so the editor keeps its caret, scroll and undo, and
/// the PDF its page and zoom. Showing both again puts the divider back where it was.
struct SplitPane<Left: View, Right: View>: NSViewRepresentable {
    let left: Left
    let right: Right
    var showLeft = true
    var showRight = true
    var minLeft: CGFloat = 360
    var minRight: CGFloat = 320
    /// Whether the sidebar beside this split view shows once the window settles (nil: none), so
    /// a slide knows the room the panes end with and keeps step with the sidebar (`PaneSlide`).
    var sidebar: Bool?
    /// Which panes follow their width while the panes change, left and right; the others are
    /// laid out once, for the width they end with (see `PaneSlide`).
    var live = [false, false]
    /// Whether the panes are as white as a page (see `LeafSplitView.seam`).
    var seam = false
    private static var key: String { "LeafEditorPDFSplit" }

    init(showLeft: Bool = true, showRight: Bool = true, sidebar: Bool? = nil, live: [Bool] = [false, false], seam: Bool = false,
         @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.showLeft = showLeft
        self.showRight = showRight
        self.sidebar = sidebar
        self.live = live
        self.seam = seam
        self.left = left()
        self.right = right()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LeafSplitView {
        let split = LeafSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = context.coordinator
        // The split view alone sizes the panes. By default a hosting view also pins its frame to
        // its SwiftUI content's min/ideal/max size with constraints; when those disagree with the
        // divider (e.g. after dragging it far), the content can be laid out and drawn beyond the
        // pane's frame, and events there miss the PDF view (hit testing stops at the frame).
        let l = NSHostingView(rootView: left), r = NSHostingView(rootView: right)
        l.sizingOptions = []
        r.sizingOptions = []
        split.addArrangedSubview(PaneView(l))
        split.addArrangedSubview(PaneView(r))
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        let key = Self.key
        let hasSaved = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(key)") != nil
        split.autosaveName = key
        if !hasSaved {
            DispatchQueue.main.async { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        }
        return split
    }

    func updateNSView(_ split: LeafSplitView, context: Context) {
        context.coordinator.minLeft = minLeft
        context.coordinator.minRight = minRight
        let was = context.coordinator.sidebar
        context.coordinator.sidebar = sidebar
        split.sidebarShown = sidebar
        split.seam = seam
        context.coordinator.live = live
        ((split.arrangedSubviews.first as? PaneView)?.content as? NSHostingView<Left>)?.rootView = left
        ((split.arrangedSubviews.last as? PaneView)?.content as? NSHostingView<Right>)?.rootView = right
        show(left: showLeft, right: showRight, in: split, context.coordinator)
        // The sidebar alone coming or going: where the panes end, for the title bar.
        if context.coordinator.slide == nil, was != nil, was != sidebar, let side = PaneSlide.sidebar(of: split, ending: sidebar) {
            let end = PaneSlide.room(of: split, after: side)
            split.sidebarMove = side
            let both = split.arrangedSubviews.allSatisfy { !$0.isHidden }, room = split.bounds.width - split.dividerThickness
            var share = both && room > 1 ? split.arrangedSubviews[0].frame.width / room : context.coordinator.share ?? 0.5
            // Dragged shut and now back: from the pane it had given its room to, if that has it.
            let after = end - LeafSplitView.gap, left = after - (1 - share) * room
            let holds = split.draggedShut && side.to > 0 && left >= split.leastLeading(in: after)
            split.draggedShut = false
            if holds {
                share = left / after
                if !both { context.coordinator.share = share }
            }
            split.settles(end: end, share: share, holds: holds, for: PaneSlide.duration + 0.3)
        }
    }

    private func show(left: Bool, right: Bool, in split: LeafSplitView, _ c: Coordinator) {
        var way: PaneSlide.Way?                         // where a change cut short leaves the divider
        if let slide = c.slide {
            if slide.goal == [left, right] { return }   // already on its way there
            way = slide.way(in: split)
            slide.finish()
        }
        guard split.arrangedSubviews.count == 2,
              let l = split.arrangedSubviews[0] as? PaneView, let r = split.arrangedSubviews[1] as? PaneView,
              l.isHidden == left || r.isHidden == right else { return }      // no change
        let room = split.bounds.width - split.dividerThickness
        let wasBoth = !l.isHidden && !r.isHidden
        if wasBoth {
            // Leaving the side-by-side layout: note the divider, and don't save the one-pane one.
            // (Not one it is still being put back from: that share is known.)
            if l.frame.width > 1, room > 1, split.heldShare == nil { c.share = l.frame.width / room }
            split.autosaveName = nil
        }
        // One pane coming or going beside the other: the divider slides (`PaneSlide`). A swap of
        // panes, or any change with Reduce Motion on: a brief crossfade (the sidebar may still
        // move beside a swap; `PaneSlide` then holds the shown pane's width meanwhile).
        let moves = split.window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let swap = !wasBoth && !(left && right)
        if split.window != nil, swap || !moves { crossfade(split) }
        if moves, PaneSlide.start(split, c, goal: [left, right], on: way, done: { settle(left: left, right: right, in: split, c) }) != nil {
            return
        }
        settle(left: left, right: right, in: split, c)
    }

    /// The panes as `left` and `right` say, laid out for good.
    private func settle(left: Bool, right: Bool, in split: LeafSplitView, _ c: Coordinator) {
        let l = split.arrangedSubviews[0], r = split.arrangedSubviews[1]
        l.isHidden = !left
        r.isHidden = !right
        // A pane shown fills its side again; a hidden one keeps the width it had (a slide pinned
        // it), so it isn't laid out for a width of nothing while out of sight.
        for case let p as PaneView in [l, r] where !p.isHidden { p.pinned = nil }
        split.adjustSubviews()
        split.updateTrackingAreas()
        split.needsDisplay = true                       // drop or redraw the divider's line
        // A pane that was hidden lays its content out again for the width it has now.
        [l, r].forEach { $0.needsLayout = true }
        if left && right {
            // The divider goes back to the same share of the width, which may have changed
            // meanwhile (with the sidebar), and stays there while the window settles.
            split.heldShare = c.share ?? 0.5
            split.holdUntil = Date().addingTimeInterval(0.6)
            split.needsLayout = true
            DispatchQueue.main.async {
                guard split.slide == nil else { return }                    // changed again
                split.autosaveName = Self.key
                split.layoutSubtreeIfNeeded()
            }
        }
    }

    /// A brief crossfade from the old layout to the new.
    private func crossfade(_ split: NSView) {
        split.wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        split.layer?.add(fade, forKey: "panes")
    }

    final class Coordinator: NSObject, NSSplitViewDelegate, ShareHolder {
        var minLeft: CGFloat = 360
        var minRight: CGFloat = 320
        var least: (left: CGFloat, right: CGFloat) { (minLeft, minRight) }
        /// The divider's place before a pane was hidden, as a share of the width.
        var share: CGFloat?
        /// The divider sliding, if it is.
        var slide: PaneSlide?
        var sidebar: Bool?
        var live = [false, false]

        /// No divider while a pane is hidden.
        func splitView(_ s: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
            s.arrangedSubviews.contains(where: \.isHidden)
        }

        func splitView(_ s: NSSplitView, shouldAdjustSizeOfSubview v: NSView) -> Bool {
            !((s as? LeafSplitView)?.holdsTrailing ?? false) || v !== s.arrangedSubviews.last
        }

        /// The divider can be grabbed a little into the trailing pane (see `LeafSplitView`).
        func splitView(_ s: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                       ofDividerAt i: Int) -> NSRect {
            var r = proposed
            r.size.width += LeafSplitView.reach
            return r
        }

        /// Leaf is putting the divider somewhere itself, back where it was: the least widths are
        /// for the user's drags.
        private func isPlacing(_ s: NSSplitView) -> Bool { slide != nil || (s as? LeafSplitView)?.heldShare != nil }

        func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            isPlacing(s) ? p : max(p, least(in: s).left)
        }
        func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            isPlacing(s) ? p : min(p, s.bounds.width - s.dividerThickness - least(in: s).right)
        }
        private func least(in s: NSSplitView) -> (left: CGFloat, right: CGFloat) {
            (s as? LeafSplitView).map { let l = $0.least(in: $0.bounds.width - $0.dividerThickness); return (l.left, l.right) } ?? least
        }
    }
}

/// One side of a `SplitPane`: its content, filling it, or while the panes change (`pinned`)
/// keeping one width at one edge, clipped by the pane. So content that is laid out once per
/// change (the editor's text) is laid out at the click, for the width it ends with, and not
/// again on every frame.
final class PaneView: NSView {
    let content: NSView
    /// The width the content keeps, and whether at the pane's trailing edge; nil to fill it.
    var pinned: (width: CGFloat, trailing: Bool)? { didSet { place() } }

    init(_ content: NSView) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(content)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    private func place() {
        let f = pinned.map { p in NSRect(x: p.trailing ? bounds.width - p.width : 0, y: 0, width: p.width, height: bounds.height) }
            ?? bounds
        if content.frame != f { content.frame = f }
    }
}

/// The panes changing, as one pane comes or goes beside the other, or with the sidebar.
///
/// One pane coming or going: the divider glides to an edge, or from it, on a spring
/// (`progress`). The pane that comes or goes travels with the divider at its own width. The one
/// that stays either follows its pane (`live`: the PDF page zooms with it, as in Preview) or is
/// laid out once, at the click, for the width it ends with, and is uncovered or covered as the
/// divider moves (the text rewraps once, while that part of it is still out of sight).
///
/// The sidebar coming or going as well: the divider keeps step with it, and the panes are laid
/// out for the room they end with. With the sidebar alone changing beside a swap of panes (no
/// divider: one pane shows before and after), only that holds the shown pane's width.
@MainActor final class PaneSlide: NSObject {
    enum Side { case left, right }
    private weak var split: LeafSplitView?
    private weak var holder: ShareHolder?
    private let showing: Side?, hiding: Side?
    private let done: () -> Void
    /// Time on the spring: one frame in the first drawn, with the panes' one layout, then at most
    /// a frame's worth a frame, so nothing is skipped even if that layout took a while.
    private var elapsed: CFTimeInterval = 0, last: CFTimeInterval?
    /// Where the divider starts, with the gap between the panes open how far (0 to 1).
    private let from: CGFloat, wasOpen: CGFloat
    /// How fast the divider moves, and at the start (it goes on as a change that this one cuts short had it).
    private var speed: CGFloat, push: CGFloat
    /// A divider on its way: where, how fast, and how far open its gap.
    typealias Way = (x: CGFloat, speed: CGFloat, open: CGFloat)
    /// The room the panes end with (the split view's width once the sidebar has come or gone).
    private var end: CGFloat { (split?.windowWidth ?? beside) - beside }
    /// What the panes leave of the window's width then.
    private let beside: CGFloat
    /// The sidebar's width now and once the window settles, when it comes or goes as well: the
    /// divider then keeps step with it (its own animation is the system's) rather than its own spring.
    private let sidebar: Sidebar?
    typealias Sidebar = (outer: NSSplitView, view: NSView, from: CGFloat, to: CGFloat)
    /// Keeping step with the sidebar; off (back to the spring, from rest) if it hasn't started to
    /// move within 0.1 s. Ends at 1.5 s at the latest, should the sidebar stop short.
    private(set) var follows = false
    /// How far along the spring is, when not keeping step with the sidebar.
    private var p: CGFloat = 0
    private var link: CADisplayLink?
    nonisolated static let duration: CFTimeInterval = 0.45
    /// The spring's rate: (1 + ωT) e^-ωT = 0.001 at T = `duration`.
    nonisolated static let omega = 9.23 / duration

    /// Which panes show when it ends, left and right.
    let goal: [Bool]

    /// A change from the panes shown now to `goal`, if it moves anything: a pane coming or going
    /// beside the other, or the sidebar coming or going. Nil for an instant change (a swap of
    /// panes with the sidebar staying put).
    static func start(_ split: LeafSplitView, _ c: ShareHolder, goal: [Bool], on way: Way? = nil,
                      done: @escaping () -> Void) -> PaneSlide? {
        let l = split.arrangedSubviews[0], r = split.arrangedSubviews[1]
        let wasBoth = !l.isHidden && !r.isHidden
        let showing: Side? = goal == [true, true] ? (l.isHidden ? .left : .right) : nil
        let hiding: Side? = wasBoth ? (goal[0] ? .right : .left) : nil
        guard showing != nil || hiding != nil || sidebar(of: split, ending: c.sidebar) != nil else { return nil }
        return PaneSlide(split, c, goal: goal, showing: showing, hiding: hiding, on: way, done: done)
    }

    private init(_ split: LeafSplitView, _ c: ShareHolder, goal: [Bool], showing: Side?, hiding: Side?, on way: Way?,
                 done: @escaping () -> Void) {
        self.split = split
        self.goal = goal
        self.showing = showing
        self.hiding = hiding
        self.done = done
        let l = split.arrangedSubviews[0], r = split.arrangedSubviews[1]
        // A pane that comes starts at the edge, the divider beside it, still closed (`gap`); one
        // that was on its way out turns round where it is.
        from = way?.x ?? (showing == .left ? 0 : showing == .right ? split.bounds.width : l.frame.width)
        wasOpen = way?.open ?? (showing != nil ? 0 : 1)
        speed = way?.speed ?? 0
        push = speed
        let side = Self.sidebar(of: split, ending: c.sidebar)
        sidebar = side
        beside = split.windowWidth - Self.room(of: split, after: side)
        super.init()
        follows = sidebar != nil
        split.sidebarMove = side
        holder = c
        c.slide = self
        pin(split, live: c.live)
        if showing == nil && hiding == nil {             // a swap: the panes change at once
            l.isHidden = !goal[0]
            r.isHidden = !goal[1]
        } else if showing != nil {
            (showing == .left ? l : r).isHidden = false
        }
        // The first frame drawn already moves: the click has waited long enough for it.
        elapsed = Glide.frame(on: split)
        if !follows { move(target(split) - from) }
        split.adjustSubviews()
        split.heldShare = nil
        split.slide = self
        split.layoutSubtreeIfNeeded()
        let link = split.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The room the panes beside the sidebar end with as it comes or goes: `split`'s width, less
    /// the sidebar's growth.
    static func room(of split: NSView, after side: Sidebar?) -> CGFloat {
        guard let s = side else { return split.bounds.width }
        // The gap between the sidebar and the panes, seen while the sidebar shows (none on macOS 26,
        // where the panes start right at the sidebar's edge, though its split view has a divider).
        if s.from > 0 { sidebarGap = max(s.outer.convert(split.bounds, from: split).minX - s.view.frame.maxX, 0) }
        return split.bounds.width + (s.from - s.to) + (s.to == 0 ? sidebarGap : s.from == 0 ? -sidebarGap : 0)
    }
    private static var sidebarGap: CGFloat = 0

    /// The split view around `split` (the window's, with the sidebar).
    static func outer(of split: NSView) -> NSSplitView? {
        var v = split.superview
        while let s = v, !(s is NSSplitView) { v = s.superview }
        return v as? NSSplitView
    }

    /// The sidebar in the split view around `split`, if it comes or goes: its width now and to be.
    /// A sidebar that goes keeps its width in `Self.sidebarWidth`, for when it comes back.
    static func sidebar(of split: LeafSplitView, ending shown: Bool?) -> Sidebar? {
        guard let outer = outer(of: split), let shown, let side = outer.arrangedSubviews.first,
              !split.isDescendant(of: side) else { return nil }
        let gone = side.isHidden || outer.isSubviewCollapsed(side)
        // A collapsed subview keeps the size it had (NSSplitView), the width it comes back at. (Not one
        // still on its way: that is no width of its own.)
        if side.frame.width > 0, split.settled() == nil { sidebarWidth = side.frame.width }
        let now = gone ? 0 : side.frame.width, to = shown ? sidebarWidth : 0
        return abs(now - to) > 0.5 ? (outer, side, now, to) : nil
    }
    private static var sidebarWidth: CGFloat = 240

    /// The left pane's width when both show, in the room `width`.
    private func shared(_ width: CGFloat) -> CGFloat {
        ((width - LeafSplitView.gap) * (holder?.share ?? 0.5)).rounded()
    }

    /// Where the divider ends: at the edge the pane goes to, or where it was before it went.
    private func target(_ split: LeafSplitView) -> CGFloat {
        switch hiding {
        case .left?: return 0
        case .right?: return split.bounds.width
        // The room it ends with, if this slide moves the sidebar; else the room as it is now, which
        // a sidebar still on its way from an earlier change may yet alter.
        case nil: return shared(sidebar == nil ? split.bounds.width : end)
        }
    }

    /// Each pane's content width and edge (see the class comment), in the room the panes end
    /// with: set once, at the click. A pane that comes or goes keeps its own width; one that
    /// stays gets the width it ends with, unless it is `live` (then it follows its pane).
    private func pin(_ split: LeafSplitView, live: [Bool]) {
        guard let l = split.arrangedSubviews[0] as? PaneView, let r = split.arrangedSubviews[1] as? PaneView else { return }
        let full = end, room = full - LeafSplitView.gap
        let ends: (left: CGFloat, right: CGFloat) = showing != nil
            ? (shared(full), room - shared(full))
            : (goal[0] ? full : l.frame.width, goal[1] ? full : r.frame.width)
        // A pane that comes or goes sits against the divider; one that stays, against its outer
        // edge. In a swap the sidebar comes or goes at the left: the pane sits against its right
        // edge, so it holds still on screen while the sidebar covers or uncovers it.
        let comes = [showing == .left || hiding == .left, showing == .right || hiding == .right]
        let swap = showing == nil && hiding == nil
        l.pinned = live[0] && !comes[0] ? nil : (ends.left, comes[0] || swap)
        r.pinned = live[1] && !comes[1] ? nil : (ends.right, !comes[1])
    }

    /// The panes that show when it ends, by their index, and where, in `split`'s coordinates as
    /// they are now (see `LeafSplitView.panes`).
    func ending(in split: LeafSplitView) -> [(index: Int, rect: CGRect)] {
        split.panes(ending: end, share: holder?.share ?? 0.5, showing: goal)
    }

    /// Where the divider is now: along the spring, or as far along as the sidebar is in this
    /// very layout (see `LeafSplitView.layout`), so the two never part by a frame. Nil when there
    /// is no divider (a swap of panes).
    func position(in split: LeafSplitView) -> CGFloat? {
        guard showing != nil || hiding != nil else { return nil }
        return from + (target(split) - from) * along
    }

    /// The gap between the panes now: it opens as a pane comes and closes as one goes, so a slide
    /// starts and ends with the shown pane at the very edge, not a gap away from it.
    var gap: CGFloat { (LeafSplitView.gap * opened).rounded() }
    private var opened: CGFloat {
        let end: CGFloat = hiding != nil ? 0 : 1
        return min(max(wasOpen + (end - wasOpen) * along, 0), 1)
    }

    /// The divider as it moves now, for a change that cuts this one short. Nil when there is none.
    func way(in split: LeafSplitView) -> Way? { position(in: split).map { ($0, speed, opened) } }

    /// How far along the panes are: on the spring, or as far as the sidebar.
    private var along: CGFloat { follows ? sidebarProgress ?? p : p }

    /// How far the sidebar has come or gone, as laid out now.
    private var sidebarProgress: CGFloat? { sidebar.map(Self.progress(of:)) }

    static func progress(of s: Sidebar) -> CGFloat {
        let now = s.view.isHidden || s.outer.isSubviewCollapsed(s.view) ? 0 : s.view.frame.width
        return min(max((now - s.from) / (s.to - s.from), 0), 1)
    }

    /// How far along the divider is at time `t` after the start: a critically damped spring from
    /// rest (or, turned round on its way, from the `speed` it had, in ways a second), as the system's own motion is (no overshoot, a quick start and a long gentle settle),
    /// nine tenths of the way in 0.19 s, within 0.1% (under a pixel) at `duration`, then exactly there.
    static func progress(_ t: CFTimeInterval, from speed: Double = 0) -> CGFloat {
        guard t < duration else { return 1 }
        let t = max(t, 0)
        return 1 - (1 + (omega - speed) * t) * exp(-omega * t)
    }

    /// The same motion for SwiftUI (the sidebar), so what moves together moves alike: a spring
    /// with no bounce, its response 2π/ω.
    nonisolated static let animation = Animation.smooth(duration: 2 * .pi / omega)

    @objc private func step(_ link: CADisplayLink) {
        guard let split else { return finish() }
        let way = target(split) - from, was = p, before = elapsed
        // Placed for the moment this frame shows, so the motion keeps pace with the display.
        elapsed += min(link.targetTimestamp - (last ?? link.targetTimestamp - link.duration), 1.0 / 30)
        last = link.targetTimestamp
        if follows, let q = sidebarProgress {
            // In step with the sidebar, however the system moves it; done when it is.
            if elapsed > 1.5 { follows = false }                    // the spring is at its end by then
            else if q == 0, elapsed > 0.1 { follows = false; elapsed = 0; push = 0 }
            else { p = q }
        }
        if !follows { move(way) }
        if elapsed > before { speed = (p - was) * way / CGFloat(elapsed - before) }
        split.needsLayout = true                        // placed there in the split view's layout
        if p >= 1 { finish() }
    }

    /// Moves on along the spring to where it is by now, on a way this long.
    private func move(_ way: CGFloat) { p = Self.progress(elapsed, from: abs(way) > 1 ? push / way : 0) }

    /// The panes as they end, laid out for good (also when another change cuts the slide short):
    /// see `SplitPane.settle`.
    func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        if sidebar != nil { split?.settles(end: end, share: holder?.share ?? 0.5, for: 0.3) }
        split?.slide = nil
        holder?.slide = nil
        done()
    }
}

/// What a slide needs of its split view's coordinator.
@MainActor protocol ShareHolder: AnyObject {
    var share: CGFloat? { get }
    var slide: PaneSlide? { get set }
    /// Whether the sidebar shows once the window settles; nil if there is none.
    var sidebar: Bool? { get }
    /// The least widths the panes keep as an edge is dragged.
    var least: (left: CGFloat, right: CGFloat) { get }
    /// Which panes follow their width as it changes, left and right (see `PaneSlide`).
    var live: [Bool] { get }
}

/// The window's whole (see-through) title bar, as a band across its top. The panes run up under
/// the bar, and their scroll views would otherwise take drags there; this keeps the bar moving the
/// window, with the system's double-click action (zoom or minimise, from System Settings ▸
/// Desktop & Dock), also where a pane shows no title bar of its own (the PDF in Focus Mode).
/// Clicks below the title bar pass straight through.
struct TitlebarDragBand: View {
    /// The title bar's height, toolbar included (see `TitlebarHeight`).
    let height: CGFloat

    var body: some View {
        TitlebarDragArea()
            .frame(maxWidth: .infinity)
            .frame(height: max(height, 28))
            .ignoresSafeArea(.container, edges: .top)
    }
}

private struct TitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let w = window, let sv = superview else { return nil }
            let inWindow = sv.convert(point, to: nil)
            guard frame.contains(point), inWindow.y >= w.contentLayoutRect.maxY else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
                case "Minimize": w.performMiniaturize(nil)
                case "None": break
                default: w.performZoom(nil)
                }
            } else {
                w.performDrag(with: event)
            }
        }
    }
}


import AppKit
import SwiftUI

/// NSSplitView whose divider is the boundary itself: a 3 pt gap between the panes, which share
/// one background, so the window reads as one surface. A hairline, fading out towards the top and
/// bottom, marks the boundary, and a small grip in its middle shows where to take it; the grip
/// lights in the accent colour while the pointer is over the divider or drags it. The divider can
/// be grabbed `reach` into the trailing pane too, like the system's thin dividers. Only into that
/// one: scrollers sit at a pane's trailing edge, so the leading pane's edge at the divider is its
/// scroller's. In the grab area the split view, not the pane, takes the click and keeps the
/// cursor: the PDF sets its own cursor as the pointer moves, so moves over the grab area stop here.
final class LeafSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 3 }
    /// How far the grab area reaches into the trailing pane.
    static let reach: CGFloat = 12

    /// The pointer is over the divider, or the divider is being dragged.
    private var hovering = false { didSet { if hovering != oldValue { highlightChanged() } } }
    private var dragging = false { didSet { if dragging != oldValue { highlightChanged() } } }

    /// The grip's colour: the accent while the divider is in use, else a quiet grey.
    private var gripColor: NSColor {
        dragging ? .controlAccentColor : hovering ? .controlAccentColor.withAlphaComponent(0.7) : .tertiaryLabelColor
    }
    /// The grip's size.
    static let grip = CGSize(width: 3, height: 28)

    private func highlightChanged() { setNeedsDisplay(dividerRect) }
    private var tracking: NSTrackingArea?

    /// Where the first divider is, with its grab margin; empty while one pane is hidden.
    var dividerRect: NSRect {
        guard let first = arrangedSubviews.first, !arrangedSubviews.contains(where: \.isHidden) else { return .zero }
        return NSRect(x: first.frame.maxX, y: bounds.minY, width: dividerThickness + Self.reach, height: bounds.height)
    }

    override func drawDivider(in rect: NSRect) {
        // AppKit still asks for the divider of a hidden pane, as a zero-width rect at the edge;
        // with one pane there is none.
        guard rect.width > 0, dividerRect != .zero else { return }
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let line = NSRect(x: rect.midX - pixel / 2, y: rect.minY, width: pixel, height: rect.height)
        let faint = NSColor.separatorColor, clear = faint.withAlphaComponent(0)
        NSGradient(colorsAndLocations: (clear, 0), (faint, 0.25), (faint, 0.75), (clear, 1))?.draw(in: line, angle: 90)
        let g = Self.grip
        gripColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2,
                                         width: g.width, height: g.height),
                     xRadius: g.width / 2, yRadius: g.width / 2).fill()
    }

    /// The grab area takes the click, also where it reaches over the trailing pane.
    override func hitTest(_ point: NSPoint) -> NSView? {
        dividerRect.contains(superview.map { convert(point, from: $0) } ?? point) ? self : super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: dividerRect, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    /// After both panes are shown again: the divider's place, as a share of the width, held
    /// until `holdUntil` while the window settles (the sidebar may slide in or out with it). Only
    /// while both panes are shown: with one hidden there is no divider, and placing it would show
    /// the hidden pane again.
    var heldShare: CGFloat?
    var holdUntil = Date.distantPast

    override func layout() {
        super.layout()
        if let share = heldShare, Date() < holdUntil, !arrangedSubviews.contains(where: \.isHidden) {
            let x = ((bounds.width - dividerThickness) * share).rounded()
            if let first = arrangedSubviews.first, abs(first.frame.width - x) > 0.5 { setPosition(x, ofDividerAt: 0) }
        } else {
            heldShare = nil
        }
        updateTrackingAreas()                     // the divider may have moved
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if dividerRect.contains(convert(event.locationInWindow, from: nil)) { NSCursor.resizeLeftRight.set() }
        guard moves == nil else { return }
        moves = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] e in
            guard let self, e.window === self.window,
                  self.dividerRect.contains(self.convert(e.locationInWindow, from: nil)) else { return e }
            NSCursor.resizeLeftRight.set()
            return nil
        }
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        stopWatchingMoves()
        if !dragging { leaveDivider() }
    }

    /// While the pointer is over the grab area: its moves, kept from the panes.
    private var moves: Any?
    private func stopWatchingMoves() {
        if let moves { NSEvent.removeMonitor(moves) }
        moves = nil
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopWatchingMoves() }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Cursor updates that the panes leave unhandled (the PDF view's, for one, while it scrolls)
    /// come up the responder chain to here, so the resize cursor is set only over the divider.
    override func cursorUpdate(with event: NSEvent) {
        if dragging || dividerRect.contains(convert(event.locationInWindow, from: nil)) {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    /// Off the divider: back to the arrow at once, and let the pane underneath set its own
    /// cursor (the text view's I-beam) rather than keep the resize cursor until it does.
    private func leaveDivider() {
        NSCursor.arrow.set()
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard dividerRect.contains(p) else { return super.mouseDown(with: event) }
        heldShare = nil
        dragging = true
        super.mouseDown(with: event)              // NSSplitView tracks the drag until the mouse goes up
        dragging = false
        hovering = dividerRect.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        if !hovering { stopWatchingMoves(); leaveDivider() }   // let go beside the divider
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
    private static var key: String { "LeafEditorPDFSplit" }

    init(showLeft: Bool = true, showRight: Bool = true,
         @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.showLeft = showLeft
        self.showRight = showRight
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
        ((split.arrangedSubviews.first as? PaneView)?.content as? NSHostingView<Left>)?.rootView = left
        ((split.arrangedSubviews.last as? PaneView)?.content as? NSHostingView<Right>)?.rootView = right
        show(left: showLeft, right: showRight, in: split, context.coordinator)
    }

    private func show(left: Bool, right: Bool, in split: LeafSplitView, _ c: Coordinator) {
        if let slide = c.slide {                        // already on its way there, or cut short
            if slide.goal == [left, right] { return }
            slide.finish()
        }
        guard split.arrangedSubviews.count == 2,
              let l = split.arrangedSubviews[0] as? PaneView, let r = split.arrangedSubviews[1] as? PaneView,
              l.isHidden == left || r.isHidden == right else { return }      // no change
        let room = split.bounds.width - split.dividerThickness
        let wasBoth = !l.isHidden && !r.isHidden
        if wasBoth {
            // Leaving the side-by-side layout: note the divider, and don't save the one-pane one.
            if l.frame.width > 1, room > 1 { c.share = l.frame.width / room }
            split.autosaveName = nil
        }
        // One pane coming or going beside the other: the divider slides (`PaneSlide`). Any other
        // change, or with Reduce Motion on, a brief crossfade.
        let slides = split.window != nil && (wasBoth || left && right)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if slides {
            _ = PaneSlide(split, c, goal: [left, right], showing: left && right ? (l.isHidden ? .left : .right) : nil,
                      hiding: wasBoth ? (left ? .right : .left) : nil) { settle(left: left, right: right, in: split, c) }
            return
        }
        if split.window != nil { crossfade(split) }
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
        /// The divider's place before a pane was hidden, as a share of the width.
        var share: CGFloat?
        /// The divider sliding, if it is.
        var slide: PaneSlide?

        /// No divider while a pane is hidden.
        func splitView(_ s: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
            s.arrangedSubviews.contains(where: \.isHidden)
        }

        /// The divider can be grabbed a little into the trailing pane (see `LeafSplitView`).
        func splitView(_ s: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                       ofDividerAt i: Int) -> NSRect {
            var r = proposed
            r.size.width += LeafSplitView.reach
            return r
        }

        func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            slide == nil ? max(p, minLeft) : p
        }
        func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            slide == nil ? min(p, s.bounds.width - minRight - s.dividerThickness) : p
        }
    }
}

/// One side of a `SplitPane`: its content, filling it, or while the divider slides (`pinned`)
/// keeping one width at one edge, clipped by the pane. So the content isn't laid out again on
/// every frame of the slide (text rewrapped, the PDF refitted), only once, before or after.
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

/// The divider gliding to an edge, as a pane goes, or from it, as a pane comes, with the system's
/// ease in and out. The pane that comes or goes travels with the divider at its own width; the
/// one that stays is laid out once, at the larger of its two widths, and uncovered or covered as
/// the divider moves (see `PaneView`). Each frame only moves the divider.
@MainActor final class PaneSlide: NSObject {
    enum Side { case left, right }
    private weak var split: LeafSplitView?
    private weak var holder: ShareHolder?
    private let showing: Side?, hiding: Side?
    private let done: () -> Void
    private let start = CACurrentMediaTime()
    private let from: CGFloat
    private var link: CADisplayLink?
    static let duration: CFTimeInterval = 0.25

    /// Which panes show when it ends, left and right.
    let goal: [Bool]

    init(_ split: LeafSplitView, _ c: ShareHolder, goal: [Bool], showing: Side?, hiding: Side?,
         done: @escaping () -> Void) {
        self.split = split
        self.goal = goal
        self.showing = showing
        self.hiding = hiding
        self.done = done
        let l = split.arrangedSubviews[0] as! PaneView, r = split.arrangedSubviews[1] as! PaneView
        let room = split.bounds.width - split.dividerThickness
        // A pane that comes starts at the edge, the divider beside it.
        from = showing == .left ? 0 : showing == .right ? room : l.frame.width
        let shownWidth = { (share: CGFloat) in (room * share).rounded() }
        let leftWidth = showing != nil ? shownWidth(c.share ?? 0.5) : l.frame.width
        switch (showing, hiding) {
        case (.left?, _):  l.pinned = (leftWidth, true);           r.pinned = (split.bounds.width, true)
        case (.right?, _): l.pinned = (split.bounds.width, false); r.pinned = (room - leftWidth, false)
        case (_, .right?): l.pinned = (split.bounds.width, false); r.pinned = (r.frame.width, false)
        default:          l.pinned = (l.frame.width, true);       r.pinned = (split.bounds.width, true)
        }
        super.init()
        holder = c
        c.slide = self
        if showing != nil {
            (showing == .left ? l : r).isHidden = false
            split.adjustSubviews()
        }
        split.heldShare = nil
        split.setPosition(from, ofDividerAt: 0)
        let link = split.displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Where the divider ends: at the edge the pane goes to, or where it was before it went.
    private func target(_ split: LeafSplitView, share: CGFloat?) -> CGFloat {
        let room = split.bounds.width - split.dividerThickness
        switch hiding {
        case .left?: return 0
        case .right?: return room
        case nil: return (room * (share ?? 0.5)).rounded()
        }
    }

    @objc private func step() {
        guard let split else { return finish() }
        let t = min((CACurrentMediaTime() - start) / Self.duration, 1)
        let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2          // ease in and out
        split.setPosition(from + (target(split, share: holder?.share) - from) * eased, ofDividerAt: 0)
        if t >= 1 { finish() }
    }

    /// The panes as they end, laid out for good (also when another change cuts the slide short):
    /// see `SplitPane.settle`.
    func finish() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        holder?.slide = nil
        done()
    }
}

/// What a slide needs of its split view's coordinator.
@MainActor protocol ShareHolder: AnyObject {
    var share: CGFloat? { get }
    var slide: PaneSlide? { get set }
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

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
        split.addArrangedSubview(l)
        split.addArrangedSubview(r)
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
        (split.arrangedSubviews.first as? NSHostingView<Left>)?.rootView = left
        (split.arrangedSubviews.last as? NSHostingView<Right>)?.rootView = right
        show(left: showLeft, right: showRight, in: split, context.coordinator)
    }

    private func show(left: Bool, right: Bool, in split: LeafSplitView, _ c: Coordinator) {
        guard split.arrangedSubviews.count == 2 else { return }
        let l = split.arrangedSubviews[0], r = split.arrangedSubviews[1]
        guard l.isHidden == left || r.isHidden == right else { return }      // no change
        let room = split.bounds.width - split.dividerThickness
        if !l.isHidden && !r.isHidden {
            // Leaving the side-by-side layout: note the divider, and don't save the one-pane one.
            if l.frame.width > 1, room > 1 { c.share = l.frame.width / room }
            split.autosaveName = nil
        }
        if split.window != nil { crossfade(split) }
        l.isHidden = !left
        r.isHidden = !right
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

    /// A brief crossfade from the old layout to the new, so a pane appearing or going (and the
    /// other reflowing to the new width) reads as one change rather than a jump.
    private func crossfade(_ split: NSView) {
        split.wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        split.layer?.add(fade, forKey: "panes")
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var minLeft: CGFloat = 360
        var minRight: CGFloat = 320
        /// The divider's place before a pane was hidden, as a share of the width.
        var share: CGFloat?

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
            max(p, minLeft)
        }
        func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            min(p, s.bounds.width - minRight - s.dividerThickness)
        }
    }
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

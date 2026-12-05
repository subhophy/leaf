import AppKit
import SwiftUI

/// NSSplitView whose divider draws as one slightly thick line, from under the title bar (one bar
/// for the whole window, which the line doesn't cut; see `lineTop`) to the bottom, but is
/// easy to grab: the divider is a real 10 pt strip that neither pane covers (so the resize cursor
/// appears reliably over it; with SwiftUI's HSplitView the 1 pt divider shares its edge with the
/// text view's and PDF view's own cursors), and it reaches 2 pt further into each pane. While the
/// pointer is over it, and while it is dragged, the same line takes the accent colour.
final class LeafSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 10 }
    /// Where the line starts: below the title bar.
    var lineTop: CGFloat = 0 { didSet { if lineTop != oldValue { needsDisplay = true } } }

    /// The pointer is over the divider, or the divider is being dragged.
    private var hovering = false { didSet { if hovering != oldValue { highlightChanged() } } }
    private var dragging = false { didSet { if dragging != oldValue { highlightChanged() } } }

    /// The opacity of the accent colour, or nil while the line is in the separator colour.
    var highlight: CGFloat? { dragging ? 0.9 : hovering ? 0.55 : nil }

    /// The divider's line, 2 pt wide, centred on `x`, from `lo` to `hi`.
    private func drawLine(x: CGFloat, from lo: CGFloat, to hi: CGFloat) {
        let color = highlight.map { NSColor.controlAccentColor.withAlphaComponent($0) } ?? .separatorColor
        color.setFill()
        NSRect(x: x - 1, y: min(lo, hi), width: 2, height: abs(hi - lo)).fill()
    }

    private func highlightChanged() { setNeedsDisplay(dividerRect) }
    private var tracking: NSTrackingArea?

    /// Where the first divider is, with its grab margin; empty while one pane is hidden.
    var dividerRect: NSRect {
        guard let first = arrangedSubviews.first, !arrangedSubviews.contains(where: \.isHidden) else { return .zero }
        return NSRect(x: first.frame.maxX, y: bounds.minY, width: dividerThickness, height: bounds.height)
            .insetBy(dx: -2, dy: 0)
    }

    override func drawDivider(in rect: NSRect) {
        // AppKit still asks for the divider of a hidden pane, as a zero-width rect at the edge;
        // the line would show there, so with one pane there is none.
        guard rect.width > 0, dividerRect != .zero else { return }
        // Nothing behind the strip: the panes share one background, drawn behind the split view.
        drawLine(x: rect.midX, from: max(rect.minY, lineTop), to: rect.maxY)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: dividerRect, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    /// After both panes are shown again: the divider's place, as a share of the width, held
    /// until `holdUntil` while the window settles (the sidebar may slide in or out with it).
    var heldShare: CGFloat?
    var holdUntil = Date.distantPast

    override func layout() {
        super.layout()
        if let share = heldShare, Date() < holdUntil {
            let x = ((bounds.width - dividerThickness) * share).rounded()
            if let first = arrangedSubviews.first, abs(first.frame.width - x) > 0.5 { setPosition(x, ofDividerAt: 0) }
        } else {
            heldShare = nil
        }
        updateTrackingAreas()                     // the divider may have moved
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        if !dragging { leaveDivider() }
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
        if !hovering { leaveDivider() }            // let go beside the divider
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
    /// The title bar's height: the divider's line starts below it.
    var lineTop: CGFloat = 0
    private static var key: String { "LeafEditorPDFSplit" }

    init(showLeft: Bool = true, showRight: Bool = true, lineTop: CGFloat = 0,
         @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.showLeft = showLeft
        self.showRight = showRight
        self.lineTop = lineTop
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
        split.lineTop = lineTop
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

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var minLeft: CGFloat = 360
        var minRight: CGFloat = 320
        /// The divider's place before a pane was hidden, as a share of the width.
        var share: CGFloat?

        /// No divider while a pane is hidden.
        func splitView(_ s: NSSplitView, shouldHideDividerAt i: Int) -> Bool {
            s.arrangedSubviews.contains(where: \.isHidden)
        }

        /// The divider can be grabbed a little to either side of its strip.
        func splitView(_ s: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
                       ofDividerAt i: Int) -> NSRect {
            proposed.insetBy(dx: -2, dy: 0)
        }

        func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            max(p, minLeft)
        }
        func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            min(p, s.bounds.width - minRight - s.dividerThickness)
        }
    }
}

/// The editor's side of the (see-through) title bar. The editor runs up under the title bar, and
/// its scroll view would otherwise take drags there; this keeps that part of the bar moving the
/// window, with the system's double-click action (zoom or minimise, from System Settings ▸
/// Desktop & Dock). Clicks below the title bar pass straight through. The PDF side has no title
/// bar: there the pages take clicks and drags right up to the window's top edge.
struct TitlebarDragArea: NSViewRepresentable {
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

import AppKit
import SwiftUI

/// NSSplitView whose divider draws as a hairline but is easy to grab: the divider is a real
/// 10 pt strip that neither pane covers (so the resize cursor appears reliably over it; with
/// SwiftUI's HSplitView the 1 pt divider shares its edge with the text view's and PDF view's own
/// cursors), and it reaches 2 pt further into each pane. While the pointer is over it, and while
/// it is dragged, the line turns into a soft bar in the accent colour, the window's full height.
final class LeafSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 10 }

    /// The pointer is over the divider, or the divider is being dragged.
    private var hovering = false { didSet { if hovering != oldValue { highlightChanged() } } }
    private var dragging = false { didSet { if dragging != oldValue { highlightChanged() } } }

    /// The opacity of the accent bar, or nil while the divider shows as a hairline.
    var highlight: CGFloat? { dragging ? 0.9 : hovering ? 0.55 : nil }

    private func highlightChanged() {
        setNeedsDisplay(dividerRect)
        titlebarLine?.needsDisplay = true
    }
    private var tracking: NSTrackingArea?
    /// Draws the line on through the title bar, above the dimming there (`TitlebarDragArea`).
    weak var titlebarLine: NSView?

    /// The divider's centre line, in this view's coordinates.
    var dividerMidX: CGFloat? {
        guard let first = arrangedSubviews.first, arrangedSubviews.count > 1 else { return nil }
        return first.frame.maxX + dividerThickness / 2
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        titlebarLine?.needsDisplay = true
    }

    /// Where the first divider is, with its grab margin.
    var dividerRect: NSRect {
        guard let first = arrangedSubviews.first else { return .zero }
        return NSRect(x: first.frame.maxX, y: bounds.minY, width: dividerThickness, height: bounds.height)
            .insetBy(dx: -2, dy: 0)
    }

    override func drawDivider(in rect: NSRect) {
        // Nothing behind the strip: the panes share one background, drawn behind the split view.
        let scale = window?.backingScaleFactor ?? 2
        guard let alpha = highlight else {
            NSColor.separatorColor.setFill()
            NSRect(x: rect.midX - 0.5 / scale, y: rect.minY, width: 1 / scale, height: rect.height).fill()
            return
        }
        // From the window's bottom edge up to the title bar. Through the title bar the bar is
        // drawn by `TitlebarDragArea`, above the dimming there, so it runs on to the top edge
        // at the same strength.
        var lo = rect.minY, hi = rect.maxY
        if let w = window {
            let barBottom = convert(NSPoint(x: 0, y: w.contentLayoutRect.maxY), from: nil).y
            if isFlipped { lo = max(lo, barBottom) } else { hi = min(hi, barBottom) }
        }
        NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
        NSRect(x: rect.midX - 1.5, y: lo, width: 3, height: max(0, hi - lo)).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: dividerRect, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func layout() {
        super.layout()
        updateTrackingAreas()                     // the divider may have moved
        titlebarLine?.needsDisplay = true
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
        dragging = true
        super.mouseDown(with: event)              // NSSplitView tracks the drag until the mouse goes up
        dragging = false
        hovering = dividerRect.contains(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
        if !hovering { leaveDivider() }            // let go beside the divider
    }
}

/// Two SwiftUI views side by side in a `LeafSplitView`. The divider position is remembered.
struct SplitPane<Left: View, Right: View>: NSViewRepresentable {
    let left: Left
    let right: Right
    var minLeft: CGFloat = 360
    var minRight: CGFloat = 320

    init(@ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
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
        let key = "LeafEditorPDFSplit"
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
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var minLeft: CGFloat = 360
        var minRight: CGFloat = 320

        /// The divider can be grabbed a little to either side of its strip.
        func splitViewDidResizeSubviews(_ notification: Notification) {
            (notification.object as? LeafSplitView)?.titlebarLine?.needsDisplay = true
        }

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

/// The strip of the window under the (see-through) title bar, over the editor and PDF panes.
/// Those panes extend up under the title bar, and their scroll views would otherwise take
/// drags there; this keeps the whole title bar moving the window, with the system's
/// double-click action (zoom or minimise, from System Settings ▸ Desktop & Dock).
/// Clicks below the title bar pass straight through. It also carries the pane divider's line
/// on up through the title bar to the window's top edge: drawn here, above the dimming of the
/// panes' content there, it stays a full hairline (or the full accent bar while the divider is
/// hovered or dragged). Dragging in the bar still moves the window.
struct TitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        private weak var split: LeafSplitView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            split = nil
            needsDisplay = true
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let w = window else { return }
            if split == nil {
                split = Self.find(in: w.contentView)
                split?.titlebarLine = self
            }
            guard let split, !split.isHiddenOrHasHiddenAncestor, let mid = split.dividerMidX else { return }
            let x = convert(NSPoint(x: mid, y: split.bounds.midY), from: split).x
            let barBottom = convert(NSPoint(x: 0, y: w.contentLayoutRect.maxY), from: nil).y
            let top = isFlipped ? bounds.minY : bounds.maxY
            let lo = min(top, barBottom), height = abs(top - barBottom)
            if let alpha = split.highlight {
                // The divider's accent bar, carried on to the top edge (see `drawDivider`).
                NSColor.controlAccentColor.withAlphaComponent(alpha).setFill()
                NSRect(x: x - 1.5, y: lo, width: 3, height: height).fill()
            } else {
                let scale = w.backingScaleFactor
                NSColor.separatorColor.setFill()
                NSRect(x: x - 0.5 / scale, y: lo, width: 1 / scale, height: height).fill()
            }
        }

        private static func find(in v: NSView?) -> LeafSplitView? {
            guard let v else { return nil }
            if let s = v as? LeafSplitView { return s }
            for c in v.subviews { if let s = find(in: c) { return s } }
            return nil
        }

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

import AppKit

/// The highlight on the edge between two panes, one for every edge in the window that can be
/// dragged (the sidebar's and the PDF's): at rest nothing is drawn, as macOS's thin dividers show
/// nothing; while the pointer is where a click would grab the edge it lights up in the accent
/// colour, softened towards the panes', and in full while the edge is dragged. It is a layer above
/// the panes, so it takes no room and nothing moves for it.
@MainActor final class DividerGlow: NSObject {
    /// How wide it is, centred on the boundary (the trailing pane's edge), half over each side.
    static let width: CGFloat = 3.5

    /// The split view it lies in.
    private weak var host: NSView?
    /// The trailing pane's edge, over its whole height and as wide as the area to watch around it,
    /// and where in it the boundary is; nil while there is no edge. In the host's coordinates.
    private let edge: () -> (area: NSRect, x: CGFloat)?

    init(in host: NSView, edge: @escaping () -> (area: NSRect, x: CGFloat)?) {
        self.host = host
        self.edge = edge
        super.init()
        layer.zPosition = 1
    }

    /// In the host's layer only while lit.
    private let layer = CALayer()

    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            draw()
            if hovering { watch() } else { stopWatching() }
        }
    }
    /// The edge is being dragged; it stays lit until the button goes up.
    private(set) var dragging = false { didSet { if dragging != oldValue { draw() } } }

    /// The edge has moved, or come or gone.
    func place() {
        track()
        draw()
        if hovering { look() }                    // the edge may have gone from under the pointer
    }

    /// The edge is grabbed.
    func press() {
        hovering = true
        dragging = true
    }

    /// Whether the pointer is over the edge, by where it is now. A drag keeps the edge.
    func look() {
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        if dragging, pressed { return }
        dragging = false
        guard hovering || !pressed else { return }          // a drag from elsewhere passing over it
        hovering = NSApp.isActive && host?.window.map { covers($0.mouseLocationOutsideOfEventStream) } ?? false
    }

    /// Whether a click at this point of the window would grab the edge: a split view takes it
    /// (or the system's view for its divider), not the title bar over it or the window's own edge.
    private func covers(_ p: NSPoint) -> Bool {
        guard let host, edge()?.area.contains(host.convert(p, from: nil)) == true,
              let hit = host.window?.contentView?.superview?.hitTest(p) else { return false }
        return hit is NSSplitView || LeafSplitView.isDivider(hit)
    }

    /// Out of the window: dark, and nothing left running.
    func end() {
        dragging = false
        hovering = false
    }

    private func draw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard hovering || dragging, let host, let edge = edge() else { return layer.removeFromSuperlayer() }
        // Opaque, so it is one colour over the panes and a page alike. The accent as the window's
        // look has it: a timer's or an event's own appearance is the Mac's.
        var accent = NSColor.controlAccentColor
        host.effectiveAppearance.performAsCurrentDrawingAppearance { accent = accent.usingColorSpace(.sRGB) ?? accent }
        let pane = host.window?.backgroundColor.usingColorSpace(.sRGB)?.withAlphaComponent(1)
        let color = dragging ? accent : pane.flatMap { accent.blended(withFraction: 0.4, of: $0) } ?? accent
        if layer.superlayer == nil { host.wantsLayer = true; host.layer?.addSublayer(layer) }
        layer.backgroundColor = color.cgColor
        // Up to the window's edge at top and bottom (`WindowEdge`).
        layer.frame = host.backingAlignedRect(NSRect(x: edge.x - Self.width / 2, y: edge.area.minY + 1,
                                                     width: Self.width, height: edge.area.height - 2), options: .alignAllEdgesNearest)
    }

    // MARK: The pointer

    private var tracking: NSTrackingArea?
    private func track() {
        let area = edge()?.area
        guard tracking?.rect != area else { return }
        if let tracking { host?.removeTrackingArea(tracking) }
        tracking = area.map { NSTrackingArea(rect: $0, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp],
                                             owner: self, userInfo: nil) }
        if let tracking { host?.addTrackingArea(tracking) }
    }
    @objc func mouseEntered(_ event: NSEvent) { look() }
    @objc func mouseMoved(_ event: NSEvent) { look() }
    @objc func mouseExited(_ event: NSEvent) { look() }

    /// While lit: the press that starts a drag, and a look at where the pointer is, as
    /// `mouseExited` can fail to come (when the tracking area is replaced as the pointer leaves,
    /// say, or another app comes to the front), and as a drag's own event loop keeps its end.
    private var presses: Any?
    private var looks: Timer?
    /// While lit, the resize cursor: the panes under the grab area set their own as the pointer
    /// moves (the PDF's, the text's I-beam), so its moves there are kept from them.
    private var moves: Any?
    private func watch() {
        NSCursor.resizeLeftRight.set()
        moves = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .cursorUpdate]) { [weak self] e in
            let kept = MainActor.assumeIsolated {
                guard let self, let w = e.window, w === self.host?.window, self.covers(e.locationInWindow) else { return false }
                NSCursor.resizeLeftRight.set()
                return true
            }
            return kept ? nil : e
        }
        presses = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            MainActor.assumeIsolated {
                if let self, let w = e.window, w === self.host?.window, self.covers(e.locationInWindow) { self.press() }
            }
            return e
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        looks = timer
    }
    private func stopWatching() {
        if let presses { NSEvent.removeMonitor(presses) }
        presses = nil
        looks?.invalidate()
        looks = nil
        if let moves { NSEvent.removeMonitor(moves) }
        moves = nil
        // Back to the arrow at once, and the pane underneath sets its own cursor (the text's
        // I-beam) rather than keep the resize cursor until it does.
        NSCursor.arrow.set()
        if let host { host.window?.invalidateCursorRects(for: host) }
    }
}

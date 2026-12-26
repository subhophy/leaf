import AppKit
import SwiftUI

/// Scroll view with thin overlay scrollers that fade out when idle and reappear while you
/// scroll or move the pointer near the right edge, even if System Settings says
/// "Show scroll bars: Always" or a mouse is connected.
final class OverlayScrollView: NSScrollView {
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        keepOverlayScrollers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Content under the title bar fades (the editor's text; not the sidebar's list).
    var softEdge = false

    // The text scrolls up under the title bar, but at rest the first line sits below it.
    override func layout() {
        super.layout()
        fitUnderTitlebar(self, softEdge: softEdge)
    }

    /// The room last made at the top of the clip view for the bars over it.
    private var topInset: CGFloat = 0

    /// The find bar lies over the content, below the title bar. AppKit takes it into the clip
    /// view's inset (not the scroll view's own) but leaves the content where it was: resting at
    /// the top, line 1 went behind the bar. A view at the top stays at the top.
    override func tile() {
        super.tile()
        let inset = contentView.contentInsets.top
        guard abs(inset - topInset) > 0.5 else { return }
        let wasAtTop = abs(contentView.bounds.minY + topInset) < 1
        topInset = inset
        if wasAtTop { scrollToTop() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        if p.x > bounds.maxX - 28 { flashScrollers() }       // pointer near the scroller: show it
    }
}

extension NSScrollView {
    /// The part of the document you can read: what shows, clear of the bars over it (the title
    /// bar and the find bar).
    var readable: NSRect {
        let b = contentView.bounds, i = contentView.contentInsets
        return NSRect(x: b.minX, y: b.minY + i.top, width: b.width, height: b.height - i.top - i.bottom)
    }
}

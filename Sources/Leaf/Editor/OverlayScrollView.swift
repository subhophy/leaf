import AppKit
import SwiftUI

/// Scroll view with one vertical overlay scroller (`keepOverlayScrollers`), under the title bar.
final class OverlayScrollView: NSScrollView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        keepOverlayScrollers()
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Content under the title bar fades (the editor's text; not the sidebar's list).
    var softEdge = false

    /// A width between two points is rounded down. The system blurs what scrolls under the top of
    /// the sidebar's list, and with half a point to spare the blur took in the pane beside it,
    /// which softened the sidebar's edge there.
    var wholePoints = false
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(wholePoints ? NSSize(width: size.width.rounded(.down), height: size.height) : size)
    }

    // The text scrolls up under the title bar, but at rest the first line sits below it.
    override func layout() {
        super.layout()
        fitUnderTitlebar(self, softEdge: softEdge)
        (documentView as? LeafTextView)?.arrive()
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
}

extension NSScrollView {
    /// The part of the document you can read: what shows, clear of the bars over it (the title
    /// bar and the find bar).
    var readable: NSRect {
        let b = contentView.bounds, i = contentView.contentInsets
        return NSRect(x: b.minX, y: b.minY + i.top, width: b.width, height: b.height - i.top - i.bottom)
    }
}

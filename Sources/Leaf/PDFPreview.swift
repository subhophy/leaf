import PDFKit
import SwiftUI

/// PDFView that reports ⌘-click or double-click as "show the source for this spot".
final class LeafPDFView: PDFView {
    /// (page index, x, y) with x, y in SyncTeX convention:
    /// points from the page's TOP-left corner.
    var onCommandClick: ((Int, Double, Double) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let wantsSync = event.modifierFlags.contains(.command) || event.clickCount == 2
        guard wantsSync, let onCommandClick, let doc = document else {
            super.mouseDown(with: event); return
        }
        let inView = convert(event.locationInWindow, from: nil)
        guard let page = self.page(for: inView, nearest: true) else { return }
        let p = convert(inView, to: page)                 // page space, origin bottom-left
        let box = page.bounds(for: .mediaBox)
        onCommandClick(doc.index(for: page), Double(p.x - box.minX), Double(box.maxY - p.y))
    }

    // Zooming is PDFKit's own: pinch, smart zoom (two-finger double tap) and the scroll view's
    // elastic edges and centring all come from PDFView and its NSScrollView. The one thing we
    // add: in fit-to-width mode (`autoScales`) PDFKit refits the page on its next layout, which
    // snaps a pinch back. As in Preview, a zoom gesture over the PDF leaves fit mode. We watch
    // the window's events without consuming them, so the switch happens before PDFKit sees the
    // gesture, whatever view has focus and whenever PDFKit applies the new scale. (Reacting to
    // the scale-change notification instead depended on that timing, and sometimes missed.)
    private var gestureWatcher: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true                              // measure the title bar in the new window
        if let w = gestureWatcher { NSEvent.removeMonitor(w); gestureWatcher = nil }
        guard window != nil else { return }
        gestureWatcher = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] e in
            if let self, self.autoScales, e.window === self.window, !self.isHiddenOrHasHiddenAncestor,
               self.visibleRect.contains(self.convert(e.locationInWindow, from: nil)) {
                let s = self.scaleFactor
                self.autoScales = false
                self.scaleFactor = s
            }
            return e                                   // PDFKit still handles the gesture itself
        }
    }

    deinit { if let gestureWatcher { NSEvent.removeMonitor(gestureWatcher) } }

    // MARK: Title bar

    // Pages scroll up under the title bar, as text does in the editor, but at rest the first page
    // starts below it, with its top edge in view: scrolling up settles there instead of snapping
    // the edge back under the bar. PDFKit's scroll view doesn't make room for the title bar on its
    // own, so it gets a top inset of exactly the part of this view the bar covers, measured again
    // on every layout (window resizing, full screen, any page size or zoom).

    var scrollView: NSScrollView? { documentView?.enclosingScrollView }

    override func layout() {
        super.layout()
        fitUnderTitlebar()
    }

    func fitUnderTitlebar() {
        guard let w = window, let sv = scrollView else { return }
        let covered = max(0, convert(bounds, to: nil).maxY - w.contentLayoutRect.maxY)
        guard sv.automaticallyAdjustsContentInsets || abs(sv.contentInsets.top - covered) > 0.5 else { return }
        let clip = sv.contentView
        let wasAtTop = abs(clip.bounds.origin.y - Self.topRest(of: clip).y) < 1
        sv.automaticallyAdjustsContentInsets = false
        var insets = sv.contentInsets
        insets.top = covered
        sv.contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// Where the clip view settles at the very top, after the elastic edge lets go.
    private static func topRest(of clip: NSClipView) -> NSPoint {
        var b = clip.bounds
        b.origin.y = clip.isFlipped ? -1e7 : 1e7
        return clip.constrainBoundsRect(b).origin
    }

    func scrollToTop() {
        guard let sv = scrollView else { return }
        sv.contentView.scroll(to: Self.topRest(of: sv.contentView))
        sv.reflectScrolledClipView(sv.contentView)
    }

    /// Scroll so that point `p` on `page` sits `fromTop` points below this view's top edge, as far
    /// as the document's ends allow. Unlike `go(to:)`, this means the same thing however PDFKit
    /// treats the title-bar inset.
    func place(_ p: NSPoint, on page: PDFPage, fromTop: CGFloat) {
        guard let sv = scrollView else { return }
        let clip = sv.contentView
        let target = NSPoint(x: bounds.midX, y: isFlipped ? bounds.minY + fromTop : bounds.maxY - fromTop)
        let now = clip.convert(convert(p, from: page), from: self).y
        let want = clip.convert(target, from: self).y
        var b = clip.bounds
        b.origin.y += now - want
        let o = clip.constrainBoundsRect(b).origin
        guard abs(o.y - clip.bounds.origin.y) > 0.25 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: o.y))
        sv.reflectScrolledClipView(clip)
    }
}

/// PDFKit view that reloads when `revision` changes, keeping the reader's page and zoom,
/// and flashes `highlight` after a forward SyncTeX search.
struct PDFPreview: NSViewRepresentable {
    let url: URL?
    let revision: Int
    var highlight: SyncTeXTarget?
    var onCommandClick: (Int, Double, Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LeafPDFView {
        let v = LeafPDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .clear          // the window's pane background shows around the pages
        return v
    }

    func updateNSView(_ v: LeafPDFView, context: Context) {
        v.onCommandClick = onCommandClick
        reloadIfNeeded(v, context.coordinator)
        // PDFKit's own scroll view paints a grey backdrop even with a clear backgroundColor;
        // turn it off so the window's pane background shows around the pages.
        if let sv = v.documentView?.enclosingScrollView, sv.drawsBackground {
            sv.drawsBackground = false
            sv.contentView.drawsBackground = false
        }
        if let h = highlight, h.id != context.coordinator.shownHighlight {
            context.coordinator.shownHighlight = h.id
            flash(h, in: v, coordinator: context.coordinator)
        }
    }

    private func reloadIfNeeded(_ v: LeafPDFView, _ c: Coordinator) {
        guard c.loadedRevision != revision || c.loadedURL != url else { return }
        c.loadedRevision = revision
        c.loadedURL = url

        guard let url, let doc = PDFDocument(url: url) else { v.document = nil; return }

        // Remember where the reader was: the page point at the view's top-left corner, taken from
        // the page actually under that corner (`currentPage` and `currentDestination` can name
        // different pages), and the zoom. Restore it after the new document is laid out, and once
        // more on the next turn of the run loop, after PDFKit's own deferred layout.
        let corner = NSPoint(x: v.bounds.minX + 1, y: v.isFlipped ? v.bounds.minY + 1 : v.bounds.maxY - 1)
        let oldPage = v.document == nil ? nil : v.page(for: corner, nearest: true)
        let pageIndex = oldPage.flatMap { v.document?.index(for: $0) }
        let pointOnPage = oldPage.map { v.convert(corner, to: $0) }
        let wasAutoScaling = v.autoScales
        let scale = v.scaleFactor

        v.document = doc
        if !wasAutoScaling { v.scaleFactor = scale }
        v.fitUnderTitlebar()
        guard let pageIndex, let page = doc.page(at: min(pageIndex, max(doc.pageCount - 1, 0))) else {
            // A first PDF opens at its top, with the first page's top edge below the title bar.
            v.layoutDocumentView()
            v.scrollToTop()
            DispatchQueue.main.async { v.scrollToTop() }
            return
        }
        let destination = pointOnPage.map { PDFDestination(page: page, at: $0) }
        func restore() {
            if let destination { v.go(to: destination) } else { v.go(to: page) }
            // go(to:) puts the point at the top of the area it thinks is visible; put it back at
            // the very spot it was (the view's top edge), so a reader at the top stays at the top.
            if let pointOnPage { v.place(pointOnPage, on: page, fromTop: 1) }
        }
        v.layoutDocumentView()
        restore()
        DispatchQueue.main.async(execute: restore)
    }

    private func flash(_ target: SyncTeXTarget, in v: LeafPDFView, coordinator: Coordinator) {
        guard let page = v.document?.page(at: target.pageIndex) else { return }
        guard let first = target.rects.first else { v.go(to: page); return }   // e.g. a whole beamer slide
        let all = target.rects.reduce(first) { $0.union($1) }
        // Centre the spot vertically in the part of the view below the title bar.
        let visibleHeight = v.bounds.height / max(v.scaleFactor, 0.01)
        v.go(to: PDFDestination(page: page, at: CGPoint(x: page.bounds(for: .mediaBox).minX,
                                                        y: all.midY + visibleHeight / 2)))
        let inset = v.scrollView?.contentInsets.top ?? 0
        v.place(CGPoint(x: all.midX, y: all.midY), on: page, fromTop: inset + (v.bounds.height - inset) / 2)
        // One highlight at a time: clear the previous jump's marks before showing this one.
        coordinator.marks.forEach { $0.page?.removeAnnotation($0) }
        let marks = target.rects.map { r -> PDFAnnotation in
            let a = PDFAnnotation(bounds: r, forType: .highlight, withProperties: nil)
            a.color = NSColor.systemYellow.withAlphaComponent(0.45)
            page.addAnnotation(a)
            return a
        }
        coordinator.marks = marks
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak coordinator] in
            marks.forEach { $0.page?.removeAnnotation($0) }
            coordinator?.marks.removeAll { m in marks.contains { $0 === m } }
        }
    }

    final class Coordinator {
        var loadedRevision = -1
        var loadedURL: URL?
        var shownHighlight: UUID?
        var marks: [PDFAnnotation] = []
    }
}

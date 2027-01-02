import PDFKit
import SwiftUI

/// PDFView that reports ⌘-click or double-click as "show the source for this spot".
final class LeafPDFView: PDFView {
    /// (page index, x, y) with x, y in SyncTeX convention:
    /// points from the page's TOP-left corner.
    var onCommandClick: ((Int, Double, Double) -> Void)?
    /// A click on a to-do's pin.
    var onPin: ((Todo.ID) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        if let page = page(for: at, nearest: false) as? LeafPDFPage, let pin = page.pin(at: convert(at, to: page)) {
            return onPin?(pin.todo) ?? ()
        }
        let wantsSync = event.modifierFlags.contains(.command) || event.clickCount == 2
        guard wantsSync, let onCommandClick, let doc = document else {
            super.mouseDown(with: event); return
        }
        let inView = convert(event.locationInWindow, from: nil)
        guard let page = self.page(for: inView, nearest: true) else { return }
        let p = convert(inView, to: page)                 // page space, origin bottom-left
        let box = page.bounds(for: .mediaBox)
        guard let index = doc.index(of: page) else { return }
        onCommandClick(index, Double(p.x - box.minX), Double(box.maxY - p.y))
    }

    // Zooming changes the scale a little every frame, whatever starts it: a pinch (`pinch`) or
    // Zoom In and Zoom Out (`zoom(in:)`). PDFKit's own pinch stretched what it had drawn and
    // left what came into view blank until the fingers lifted, and a zoom made at once left it
    // blank for a frame; a little more every frame is drawn in time. Smart zoom (two-finger
    // double tap) stays PDFKit's. Any zoom gesture over the PDF leaves the fit, as in
    // Preview (PDFKit would refit the page on its next layout). We watch the window's events,
    // so this happens before PDFKit sees them, whatever view has focus.
    private var gestureWatcher: Any?
    /// The title bar can change height without this view resizing (a toolbar taken off or put back).
    private var layoutRect: NSKeyValueObservation?

    /// Pages that leave a window, or are hidden or shown, leave or come under its title bar too.
    /// Said at once, while the window is still there (it may be closing), with these pages
    /// already counted out (`leaving`).
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let old = window, old !== newWindow {
            stopZooming()
            keepPlaceIfShown()
            leaving = true
            NotificationCenter.default.post(name: .titlebarPaperMoved, object: old)
        }
        super.viewWillMove(toWindow: newWindow)
    }
    private var leaving = false

    override func viewDidHide() {
        super.viewDidHide()
        keepPlace?()
        pagesMoved()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        pagesMoved()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        leaving = false
        needsLayout = true                              // measure the title bar in the new window
        if let w = gestureWatcher { NSEvent.removeMonitor(w); gestureWatcher = nil }
        // (Told also as the title bar is laid out at the height it had, in every step of a drag.)
        layoutRect = window?.observe(\.contentLayoutRect, options: [.old, .new]) { [weak self] _, change in
            guard change.oldValue?.maxY != change.newValue?.maxY else { return }
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
        guard window != nil else { return }
        gestureWatcher = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .smartMagnify]) { [weak self] e in
            guard let self, e.window === self.window, !self.isHiddenOrHasHiddenAncestor else { return e }
            let over = self.visibleRect.contains(self.convert(e.locationInWindow, from: nil))
            if e.type == .magnify, self.pinching || (over && e.phase == .began) {
                self.pinch(e)
                return nil
            }
            if over {
                self.stopZooming()
                self.leaveFit()
            }
            return e                                   // smart zoom stays PDFKit's
        }
    }

    /// A pinch begun over the pages, until the fingers lift: all of it is ours.
    private var pinching = false
    /// The scale the fingers ask for, before the floor's resistance (`resisted`).
    private var pinchScale: CGFloat = 1

    /// Zoom by a pinch's step, about the point under the fingers. Where the pages hold their fit
    /// (`holdsFit`), the pages stay anchored: below a whole page the pinch meets an elastic
    /// resistance, and as the fingers lift, a scale below that, or near a fit, springs to it, as
    /// photos do on iOS.
    private func pinch(_ e: NSEvent) {
        if !pinching { pinchScale = scaleFactor }
        pinching = !e.phase.isDisjoint(with: [.began, .changed])
        stopZooming()
        leaveFit()
        let at = convert(e.locationInWindow, from: nil)
        guard pinching else { return settle(about: at) }
        guard e.magnification != 0 else { return }
        pinchScale = clamped(pinchScale * (1 + e.magnification))
        rescale(to: resisted(pinchScale), about: at)
    }

    /// At once to `scale`, with what is at a point of this view staying there.
    private func rescale(to scale: CGFloat, about at: NSPoint) {
        guard let page = page(for: at, nearest: true) else { return }
        let p = convert(at, to: page)
        scaleFactor = scale
        fitUnderTitlebar()
        layoutDocumentView()
        place(p, on: page, at: at)
    }

    /// The pages' right edge is dragged to `at`, less the `grip` it was grabbed by: they get larger or smaller from
    /// their left edge, from whole to as wide as the view. Let go (`ended`) they come to rest as after a pinch.
    func pullRightEdge(to at: NSPoint, grip: CGFloat, ended: Bool) {
        guard let width = scale(of: .width), let size = largest?.size else { return }
        stopZooming()
        leaveFit()
        guard !ended else { return settle(about: at) }
        let scale = clamped(max(at.x - grip - bounds.minX, 0) / size.width)
        rescale(to: min(max(scale, floorScale ?? 0), width), about: at)
    }

    /// Past the floor a pinch moves the pages only as the cube root of its ratio: felt, but held.
    private func resisted(_ scale: CGFloat) -> CGFloat {
        guard let floor = floorScale, scale < floor else { return scale }
        return floor * pow(scale / floor, 1 / 3)
    }

    /// A pinch let go below the floor, or within `snap` of a fit, eases onto it, and the pages stay
    /// fitted as the pane resizes: to the width about the point `at`. Elsewhere they stay as they are.
    private func settle(about at: NSPoint) {
        guard let floor = floorScale, let width = scale(of: .width) else { return }
        func away(_ scale: CGFloat) -> CGFloat { abs(log(scaleFactor / scale)) }
        if scaleFactor < floor || away(floor) < min(away(width), log(Self.snap)) { zoom(to: .page) }
        else if away(width) < log(Self.snap), let page = page(for: at, nearest: true) {
            zoom(to: width, fit: .width, about: (page, convert(at, to: page), at))
        }
    }
    private static let snap: CGFloat = 1.05

    /// Keep the current scale, but no longer refit it to the view.
    private func leaveFit() { fitted = nil }

    /// How pages fit the view: edge to edge, or each page whole, lying clear of the pane's edges.
    enum Fit { case width, page }

    /// The pages fit the view (`scale(of:)`), refitted as it resizes, until a zoom.
    /// (PDFKit's own fit, `autoScales`, left a strip of background beside the page.)
    private(set) var fitted: Fit? = .width { didSet { if fitted != oldValue { onPagesMoved?() } } }

    /// The pages scale with the view's width, whatever the zoom (a dragged divider, a resized
    /// window, another view): the part of the page in view stays in view, only larger or smaller.
    /// Fitted this is `fit`, exact; zoomed, the scale goes with the width's ratio, and so does a
    /// zoom under way, unless it goes to a fit: then to the fit in the new size. So do whole pages as
    /// the divider beside them is dragged, but none get smaller than whole: those have more room beside
    /// them instead, and what they had as the pane was this wide before comes back (`wanted`).
    private func scaleWithWidth(from old: CGFloat) {
        if fitted == .page, panes?.dragsDivider == true { leaveFit() }
        guard fitted == nil else { return fit() }
        guard old > 0, bounds.width > 0, bounds.width != old else { return }
        if var z = zooming {
            let ratio = bounds.width / old
            z.from = clamped(z.from * ratio)
            z.to = z.fit.flatMap { self.scale(of: $0) } ?? clamped(z.to * ratio)
            zooming = z
        }
        let base = base(at: old), scale = scaled(to: bounds.width, from: base)
        scaleFactor = scale
        wanted = (base.scale, base.width, scale)
    }

    /// The divider beside the pages is let go: those that end whole are fitted so again, for later resizes.
    func dividerLetGo() {
        if fitted == nil, zooming == nil, let floor = floorScale, scaleFactor < floor + 1e-4 { fitted = .page }
    }

    /// The scale a resize goes by, and the width it had it at; what came of it last, within the limits.
    private var wanted: (scale: CGFloat, width: CGFloat, got: CGFloat)?
    private typealias Base = (scale: CGFloat, width: CGFloat)
    /// What a resize from the width `now` goes by: the same as the one before, unless the pages were zoomed since.
    private func base(at now: CGFloat) -> Base {
        if let wanted, abs(wanted.got - scaleFactor) < 1e-4 { return (wanted.scale, wanted.width) }
        return (scaleFactor, now)
    }
    private func scaled(to width: CGFloat, from base: Base) -> CGFloat {
        max(clamped(base.scale * width / base.width), holdsFit ? scale(of: .page, width: width) ?? 0 : 0)
    }

    /// The room beside the pages where they are narrower than the view, all of it, on both sides.
    private var spare: CGFloat {
        guard scale(of: .width) != nil, let size = largest?.size else { return 0 }
        return max(0, bounds.width - size.width * scaleFactor)
    }
    /// The room on the pages' right.
    var rightRoom: CGFloat { spare * (1 - lean) }

    /// The panes this view is in one of, if any.
    private var panes: LeafSplitView? { window.flatMap(LeafSplitView.panes(of:)) }

    private func clamped(_ scale: CGFloat) -> CGFloat { min(max(scale, minScaleFactor), maxScaleFactor) }

    /// The largest page's size at scale 1 (each side on its own), per document.
    private var largest: (of: ObjectIdentifier, size: CGSize)?

    /// Sharing the window (the PDF beside the editor, a file beside the PDF) the pages hold their
    /// fit: zooms go no further out than whole pages, and come to rest on a fit near it (`settle`);
    /// narrower than the pane, they lie against the divider (`lean`). With the window to itself a PDF
    /// zooms freely, out to several pages at once, in the middle.
    var holdsFit = true {
        didSet {
            guard holdsFit != oldValue else { return }
            let goal = fitted.flatMap { scale(of: $0) } ?? max(scaleFactor, floorScale ?? 0)
            let same = abs(goal - scaleFactor) < 1e-4
            turn = (bounds.width, same ? nil : scaleFactor, lean(holding: oldValue))
            guard !same else { return }
            if let fitted { if turning(to: fitted) == nil { zoom(to: fitted) } } else { zoom(to: .page) }
        }
    }

    /// `holdsFit` changes as the pane slides to another width: where that began. The pages go from there to where
    /// they rest in the width the pane ends with, as far along as the pane is (not first to the fit in a pane that
    /// has yet to get narrower): the scale, if the fit's changes, and how they lie (`lean`).
    private var turn: (width: CGFloat, scale: CGFloat?, lean: CGFloat)?
    /// The width this view ends with while its pane is on its way.
    private var endWidth: CGFloat? { panes?.settledWidth(of: self) }

    /// How far along the pane is on that way, 0 to 1; nil once it is over.
    private var way: CGFloat? {
        guard let from = turn, let end = endWidth, abs(end - bounds.width) > 0.5, abs(end - from.width) > 1 else {
            turn = nil
            return nil
        }
        return min(max((bounds.width - from.width) / (end - from.width), 0), 1)
    }

    /// The scale on that way.
    private func turning(to fit: Fit) -> CGFloat? {
        guard let way, let start = turn?.scale, let goal = scale(of: fit, width: endWidth) else { return nil }
        return start * pow(goal / start, way)
    }

    /// How pages narrower than the view share out the room beside them: the part of it on their left.
    private var lean: CGFloat {
        let rest = lean(holding: holdsFit)
        guard let way, let start = turn?.lean else { return rest }
        return start + (rest - start) * way
    }

    /// At rest: beside another pane their edge lies on the divider, else, as a picture does, they lie in the middle.
    private func lean(holding: Bool) -> CGFloat {
        guard holding, !(document is ImageDocument), let first = panes?.arrangedSubviews.first else { return 0.5 }
        return isDescendant(of: first) ? 1 : 0
    }

    /// The least a zoom goes to, if any (`holdsFit`).
    private var floorScale: CGFloat? { holdsFit ? scale(of: .page) : nil }

    /// The least room round a whole page (`Fit.page`): beside it, on one side or both (`lean`), and above it the title
    /// bar's height, and as much below.
    private var margins: CGSize {
        let least: CGFloat = 24
        return CGSize(width: least * (lean(holding: holdsFit) == 0.5 ? 2 : 1), height: max(least, titlebarCover))
    }

    /// How far the pages are from spanning the width (0) to lying whole in the view (1): as they
    /// come off its sides, the first and the last come off its top and bottom too.
    private var loose: CGFloat {
        guard let width = scale(of: .width), let page = scale(of: .page), width > page else { return 0 }
        return min(max((width - scaleFactor) / (width - page), 0), 1)
    }

    /// The scale of a fit. To the width: the widest page spans it, side to side; but a single page
    /// (a figure, a one-page PDF) with the window to itself is seen whole, as large as it allows.
    /// To the page: the largest is seen whole, with room round it (`margins`). A picture never goes
    /// past its actual size, as in Preview: past that it only blurs.
    /// (`width`: the view's, or the one it ends with.)
    private func scale(of fit: Fit, width: CGFloat? = nil) -> CGFloat? {
        let width = width ?? bounds.width
        guard let doc = document, width > 0 else { return nil }
        if largest?.of != ObjectIdentifier(doc) {
            let sizes = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map { page in
                let box = page.bounds(for: displayBox)
                return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
            }
            largest = (ObjectIdentifier(doc), CGSize(width: sizes.map(\.width).max() ?? 0,
                                                     height: sizes.map(\.height).max() ?? 0))
        }
        guard let size = largest?.size, size.width > 0 else { return nil }
        var scale = width / size.width
        // (No gap after the last page, `restOnBottom`: a page alone meets the height.)
        if doc.pageCount == 1, !holdsFit, size.height > 0 { scale = min(scale, bounds.height / size.height) }
        if fit == .page, size.height > 0 {
            scale = min(scale, (width - margins.width) / size.width, (bounds.height - 2 * margins.height) / size.height)
        }
        if doc is ImageDocument { scale = min(scale, 1) }
        return clamped(scale)
    }

    func fit() {
        guard let fitted, let scale = turning(to: fitted) ?? self.scale(of: fitted) else { return }
        wanted = nil
        if abs(scaleFactor - scale) > 1e-4 { scaleFactor = scale }
        holdSideways()
    }

    // Zooms ease the scale over a few frames. A zoom made at once tore: PDFKit draws the part of
    // a page a zoom out uncovers a frame late, so for a frame text was cut off along blank tiles.
    // A little more every frame is drawn in time (as a pinch is, and the PDF that zooms beside a
    // sliding divider).

    /// A point on a page held at a point in this view through a zoom.
    typealias Anchor = (page: PDFPage, point: NSPoint, at: NSPoint)

    /// Zoom In and Zoom Out: a step of 2^¼ (PDFKit's own), leaving the fit as a pinch does,
    /// stopping at the full width on the way, and where the pages hold their fit, at the whole page.
    /// Steps in quick succession add up, from where the last one was going.
    func zoom(in bigger: Bool) {
        let from = zooming?.to ?? scaleFactor
        let goal = clamped(from * (bigger ? Self.zoomRatio : 1 / Self.zoomRatio))
        guard let width = scale(of: .width) else { return zoom(to: goal) }
        let reaches = from < width ? goal > width - 1e-4 : goal < width + 1e-4      // (a step in and one out meet it)
        if abs(from - width) > 1e-4, reaches { return zoom(to: .width) }
        guard !bigger, let floor = floorScale, goal < floor + 1e-4 else { return zoom(to: goal) }
        if fitted != .page { zoom(to: .page) }
    }

    /// Ease to a fit: to the page, the one most in view, whole; to the width, from there, the same
    /// page from its top, and from any other zoom the place being read.
    func zoom(to fit: Fit) {
        due = nil
        let whole = fit == .page || fitted == .page
        guard let goal = scale(of: fit), let page = whole ? pageMostInView : pageInView else { return fitted = fit }
        var at = topMiddle(scrollView?.contentInsets.top ?? 0), landing: NSPoint?
        if whole {
            let sheet = convert(page.bounds(for: displayBox), from: page)
            at = NSPoint(x: sheet.midX, y: isFlipped ? sheet.minY : sheet.maxY)
            landing = topMiddle(fit == .page ? margins.height : 0)
        }
        zoom(to: goal, fit: fit, about: (page, convert(at, to: page), at), landing: landing)
    }

    /// Ease to `goal`, and fit there again if it is a fit's, about `anchor` if given (else PDFKit's
    /// own centre), which moves to `landing` meanwhile if that is given too.
    private func zoom(to goal: CGFloat, fit: Fit? = nil, about anchor: Anchor? = nil, landing: NSPoint? = nil) {
        leaveFit()
        zooming = (from: scaleFactor, to: goal, start: CACurrentMediaTime(), fit: fit, anchor: anchor, landing: landing)
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            return zoomFrame(1)
        }
        guard zoomLink == nil else { return }
        let link = displayLink(target: self, selector: #selector(zoomStep(_:)))
        link.add(to: .main, forMode: .common)
        zoomLink = link
    }

    private var zooming: (from: CGFloat, to: CGFloat, start: CFTimeInterval, fit: Fit?, anchor: Anchor?, landing: NSPoint?)?
    private var zoomLink: CADisplayLink?
    private static let zoomDuration: CFTimeInterval = 0.25
    private static let zoomRatio = pow(2, 0.25) as CGFloat

    @objc private func zoomStep(_ link: CADisplayLink) {
        zoomFrame((link.targetTimestamp - (zooming?.start ?? 0)) / Self.zoomDuration)
    }

    /// The scale for the moment `t` (0…1) of the zoom: eased (smoothstep), and even in ratio,
    /// since a zoom is felt as a ratio.
    private func zoomFrame(_ t: Double) {
        guard let z = zooming else { return stopZooming() }
        let t = min(1, max(0, t))
        let eased = CGFloat(t * t * (3 - 2 * t))
        scaleFactor = z.from * pow(z.to / z.from, eased)
        fitUnderTitlebar()
        if let a = z.anchor, a.page.document === document {
            leavePlace()                                // the zoom, not a resize under way, places the pages
            layoutDocumentView()
            let to = z.landing ?? a.at
            place(a.point, on: a.page, at: NSPoint(x: a.at.x + (to.x - a.at.x) * eased,
                                                   y: a.at.y + (to.y - a.at.y) * eased))
        }
        guard t >= 1 else { return }
        stopZooming()
        if let fit = z.fit { fitted = fit; self.fit() }
        if z.landing != nil, let a = z.anchor { keep(place(of: a.point, on: a.page)) }
    }

    private func stopZooming() {
        zoomLink?.invalidate()
        zoomLink = nil
        zooming = nil
    }

    deinit { if let gestureWatcher { NSEvent.removeMonitor(gestureWatcher) } }

    // MARK: Title bar

    // Pages scroll up under the title bar, as text does in the editor, but at rest the first page
    // starts below it, with its top edge in view: scrolling up settles there instead of snapping
    // the edge back under the bar. See `NSScrollView.fitUnderTitlebar`.

    var scrollView: NSScrollView? { documentView?.enclosingScrollView }

    /// The title bar's height when the pages were last laid out.
    private var cover: CGFloat = 0

    override func layout() {
        super.layout()
        let was = cover
        cover = titlebarCover
        // A bar of another height (full screen, a toolbar put back) lays the pages out again, as a resize does.
        if cover != was { keepingPlace { fit(); fitUnderTitlebar() } } else { fit(); fitUnderTitlebar() }
        held?.back()
        if let due { go(to: due) }
    }

    func fitUnderTitlebar() {
        scrollView?.keepOverlayScrollers()                                          // pages to the edge
        scrollView?.scrollerKnobStyle = .dark                                       // it runs over white paper
        scrollView?.fitUnderTitlebar(self, paper: .white, ends: loose * margins.height)     // PDFKit's page colour
        watchScrolling()
        pagesMoved()
    }

    /// Each page in view, in window coordinates, cut sideways to the clip view. Not cut at the
    /// top or bottom: the window's top is no page edge (`TitlebarHaze`).
    var pagesInWindow: [NSRect] {
        guard !leaving, let clip = scrollView?.contentView else { return [] }
        let shown = clip.convert(clip.bounds, to: nil)
        let across = shown.insetBy(dx: 0, dy: -1e6)
        return visiblePages.map { frame(of: $0).intersection(across) }.filter { !$0.isNull && !$0.isEmpty }
    }

    /// The pages in view for the title bar (its haze, `TitlebarPaper.page`): whole, in window
    /// coordinates, each with its colours.
    var sheets: [TitlebarHaze.Sheet] {
        guard !leaving else { return [] }
        return visiblePages.map { TitlebarHaze.Sheet(frame: frame(of: $0), ground: ground($0)) }
    }

    /// A page's frame in window coordinates.
    private func frame(of page: PDFPage) -> NSRect {
        convert(convert(page.bounds(for: displayBox), from: page), to: nil)
    }

    /// Each page's ground colour (`TitlebarHaze`): the haze over a page fades into it, white for
    /// paper, dark for a dark slide. Found once a page, off the main thread.
    private var grounds: [ObjectIdentifier: CGColor] = [:], grounding: Set<ObjectIdentifier> = []

    private func ground(_ page: PDFPage) -> CGColor? {
        let id = ObjectIdentifier(page)
        if let look = grounds[id] { return look }
        guard grounding.insert(id).inserted else { return nil }
        let box = displayBox, doc = document
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let look = Self.ground(of: page, box: box)
            DispatchQueue.main.async {
                guard let self, self.document === doc else { return }
                self.grounds[id] = look
                if look != nil { self.pagesMoved() }
            }
        }
        return nil
    }

    /// A page's most common colour, from a small picture of it, colours alike to within 1/16
    /// counted together.
    nonisolated private static func ground(of page: PDFPage, box: PDFDisplayBox) -> CGColor? {
        let thumb = page.thumbnail(of: NSSize(width: 96, height: 96), for: box)
        guard let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var counts: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        for i in 0..<(cg.width * cg.height) {
            let r = Int(data[i * 4]), g = Int(data[i * 4 + 1]), b = Int(data[i * 4 + 2])
            let bin = (r >> 4) << 8 | (g >> 4) << 4 | b >> 4
            let c = counts[bin] ?? (0, 0, 0, 0)
            counts[bin] = (c.n + 1, c.r + r, c.g + g, c.b + b)
        }
        guard let top = counts.values.max(by: { $0.n < $1.n }) else { return nil }
        let n = CGFloat(top.n) * 255
        return CGColor(srgbRed: CGFloat(top.r) / n, green: CGFloat(top.g) / n, blue: CGFloat(top.b) / n, alpha: 1)
    }

    /// Called as pages move in view (a scroll, a zoom, a resize).
    var onPagesMoved: (() -> Void)?

    /// Pages moved: the haze under the title bar lies over them only (`TitlebarHaze`), the pills
    /// take the tone of what now lies under them (`TitlebarPaper`), and the page in view is
    /// counted again.
    private func pagesMoved() {
        restPages()
        placeShades()
        scrollView?.titlebarHaze?.limit(to: sheets)
        if let w = window { NotificationCenter.default.post(name: .titlebarPaperMoved, object: w) }
        onPagesMoved?()
        // Once more when the pages have settled: PDFKit lays them out again later, without a
        // scroll (a jump to a page just after opening), and the pills kept the tone of where
        // they were, and the pages no shade: right after a jump `visiblePages` may still be empty.
        settled?.cancel()
        let again = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.placeShades()
            self.scrollView?.titlebarHaze?.limit(to: self.sheets)
            if let w = self.window { NotificationCenter.default.post(name: .titlebarPaperMoved, object: w) }
        }
        settled = again
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: again)
    }
    private var settled: DispatchWorkItem?

    /// The soft shade round each page (`PageShades`); nil: none.
    var pageShade: PageShades.Tone? {
        didSet {
            guard pageShade != oldValue else { return }
            placeShades()
            if let w = window { NotificationCenter.default.post(name: .titlebarPaperMoved, object: w) }
        }
    }

    /// What casts a shade, in window coordinates: the pages in view and one more either way, whose
    /// shade may reach into view, cut sideways to this view, as they show. Where they meet the
    /// window's edges they go on, so the shade doesn't fade towards those.
    var shaded: [NSRect] {
        guard pageShade != nil, !leaving, let doc = document, let clip = scrollView?.contentView,
              let edges = window?.contentView.map({ $0.convert($0.bounds, to: nil) }) else { return [] }
        let shown = visiblePages.compactMap { doc.index(of: $0) }
        guard let first = shown.min(), let last = shown.max() else { return [] }
        let across = clip.convert(clip.bounds, to: nil).insetBy(dx: 0, dy: -1e6), past = 2 * PageShades.reach
        return (max(0, first - 1)...min(doc.pageCount - 1, last + 1)).compactMap { i in
            guard let page = doc.page(at: i) else { return nil }
            let sheet = frame(of: page).intersection(across)
            guard !sheet.isNull, !sheet.isEmpty else { return nil }
            let left = sheet.minX < edges.minX + 1 ? past : 0, right = sheet.maxX > edges.maxX - 1 ? past : 0
            let below = sheet.minY < edges.minY + 1 ? past : 0, above = sheet.maxY > edges.maxY - 1 ? past : 0
            return NSRect(x: sheet.minX - left, y: sheet.minY - below,
                          width: sheet.width + left + right, height: sheet.height + below + above)
        }
    }

    private let shades = PageShades(zPosition: -10_000)      // under the pages (PDFKit has them at -1100)
    private func placeShades() {
        guard let pages = documentView, let layer = pages.layer else { return }
        func local(_ r: NSRect) -> CGRect { pages.convertToLayer(pages.convert(r, from: nil)) }
        // (The pages' layer is scaled by the zoom.)
        shades.place(shaded.map(local), tone: pageShade, in: layer, scale: local(NSRect(x: 0, y: 0, width: 1, height: 1)).width)
    }

    /// The page being read, if it is whole in view, else the one that shows most, the first of those that show as much.
    private var pageMostInView: PDFPage? {
        func sheet(_ page: PDFPage) -> NSRect { convert(page.bounds(for: displayBox), from: page) }
        func shown(_ page: PDFPage) -> CGFloat { sheet(page).intersection(bounds).height }
        if let page = pageInView, shown(page) > sheet(page).height - 1 { return page }
        let most = visiblePages.map(shown).max() ?? 0
        return visiblePages.first { shown($0) > most - 1 }
    }

    /// The page at the top of what can be read: just below the title bar, not under it. Near the
    /// document's end, where not every page can get there, the one the reader went to.
    var pageInView: PDFPage? {
        if let page = (held ?? keptPlace)?.page { return page }
        guard let sv = scrollView else { return currentPage }
        let below = sv.contentInsets.top + 1
        let top = convert(NSPoint(x: sv.bounds.midX, y: sv.isFlipped ? sv.bounds.minY + below : sv.bounds.maxY - below), from: sv)
        return page(for: top, nearest: true) ?? currentPage
    }

    /// The last page rests on the pane's bottom edge as the first rests on its top: PDFKit's gap
    /// between pages lies all below each page (`PDFPreview.makeNSView`), and after the last one
    /// the scrollable document ends at the page instead. (The scroll view won't scroll past the
    /// document's end, even with a negative inset.) Measured from the last page itself, so it
    /// holds however PDFKit lays the pages out, and does nothing once trimmed.
    private func restOnBottom() {
        guard let pages = documentView, let doc = document, doc.pageCount > 0,
              let last = doc.page(at: doc.pageCount - 1) else { return }
        let end = pages.convert(convert(last.bounds(for: displayBox), from: last), from: self)
        let b = pages.bounds
        let excess = pages.isFlipped ? b.maxY - end.maxY : end.minY - b.minY
        guard excess > 0.01, excess < b.height else { return }
        if pages.isFlipped {
            pages.setFrameSize(NSSize(width: pages.frame.width, height: pages.frame.height - excess))
        } else {
            pages.setFrameOrigin(NSPoint(x: pages.frame.minX, y: pages.frame.minY + excess))
            pages.setFrameSize(NSSize(width: pages.frame.width, height: pages.frame.height - excess))
            pages.setBoundsOrigin(NSPoint(x: b.minX, y: b.minY + excess))
        }
    }

    /// Pages narrower than the view lie at its side (`lean`), not in the middle as PDFKit has them: the scrollable
    /// document spans the view, with the pages at their place in it.
    private func restAside() {
        guard let pages = documentView, let clip = scrollView?.contentView, spare > 0.01, let size = largest?.size,
              let page = visiblePages.first ?? document?.page(at: 0) else { return }
        let middle = pages.convert(convert(page.bounds(for: displayBox), from: page), from: self).midX
        let x = middle - size.width * scaleFactor / 2 - lean * spare
        guard abs(pages.bounds.minX - x) > 0.01 || abs(pages.frame.width - clip.bounds.width) > 0.01 else { return }
        pages.setFrameSize(NSSize(width: clip.bounds.width, height: pages.frame.height))
        pages.setBoundsOrigin(NSPoint(x: x, y: pages.bounds.minY))
    }

    private func restPages() { restOnBottom(); restAside() }

    override func layoutDocumentView() {
        super.layoutDocumentView()
        restPages()
    }

    /// Pages move under the bar with every scroll and zoom (the clip view's bounds).
    private var scrolling: NSClipView?
    private let scrollObservers = Observers()
    private func watchScrolling() {
        guard let clip = scrollView?.contentView, clip !== scrolling else { return }
        scrolling = clip
        scrollObservers.removeAll()
        clip.postsBoundsChangedNotifications = true
        scrollObservers.observe(NSView.boundsDidChangeNotification, object: clip) { [weak self] _ in self?.scrolled() }
        if let pages = scrollView?.documentView {
            pages.postsFrameChangedNotifications = true
            scrollObservers.observe(NSView.frameDidChangeNotification, object: pages) { [weak self] _ in self?.pagesMoved() }
        }
    }

    /// Fitted, the pages never slide sideways: PDFKit makes the document a fraction
    /// of a point wider than the page, and a view that started a little scrolled showed a
    /// hairline of the pane beside the page.
    private func scrolled() {
        if !holdSideways() { pagesMoved() }       // else the scroll back moves the pages
    }

    /// Scrolls back to the pages' left edge if fitted or narrower than the view and not there; true if it did.
    @discardableResult private func holdSideways() -> Bool {
        guard fitted != nil || spare > 0, let sv = scrollView, let pages = sv.documentView,
              pages.frame.width >= sv.contentView.bounds.width - 1,
              sv.contentView.bounds.minX != pages.frame.minX else { return false }
        sv.contentView.scroll(to: NSPoint(x: pages.frame.minX, y: sv.contentView.bounds.minY))
        sv.reflectScrolledClipView(sv.contentView)
        return true
    }

    /// PDFKit makes its scroll view with the first document, and no layout pass need follow
    /// (beside the editor none did, so the first page rested under the title bar): fit it now.
    override var document: PDFDocument? {
        willSet { leavePlace() }                        // before PDFKit tells of the new document, which has no such page
        didSet { grounds = [:]; grounding = []; fitUnderTitlebar(); needsLayout = true }
    }
    func scrollToTop() { scrollView?.scrollToTop() }

    /// Where the reader is in a document, to show it, or another version of it, there again: the
    /// zoom (or the fit) at the view's width, where a zoom under way ends, and the page point at the top-left
    /// corner of what can be read (or that is to come back there, `kept`), taken from `pageInView` (`currentPage`
    /// and `currentDestination` can name different pages). A reader at the top stays at the top.
    struct Spot: Codable, Equatable {
        var fitted: Bool, scale: CGFloat, width: CGFloat, atTop: Bool, page: Int, point: NSPoint?
        /// Fitted to the page, not the width (nil in places saved before there was that).
        var whole: Bool?
        var fit: Fit? { fitted ? (whole == true ? .page : .width) : nil }
        /// A document seen for the first time: fitted, at its top.
        static let start = Spot(fitted: true, scale: 1, width: 0, atTop: true, page: 0, point: nil)
    }

    /// Whether the pages in view are drawn: PDFKit draws them in tiles, off the main thread (out of sight too), and shows
    /// blank paper meanwhile.
    private var isDrawn: Bool {
        guard let doc = document, doc.pageCount > 0 else { return true }
        guard let pages = documentView, let root = pages.layer, let clip = scrollView?.contentView, !visiblePages.isEmpty else { return false }
        let view = pages.convertToLayer(pages.convert(clip.bounds, from: clip))
        func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
        func drawn(_ layer: CALayer) -> CGFloat {
            if layer.contents != nil { return area(root.convert(layer.bounds, from: layer).intersection(view)) }
            return (layer.sublayers ?? []).reduce(0) { $0 + drawn($1) }
        }
        let paper = visiblePages.reduce(CGFloat(0)) { sum, page in
            sum + area(pages.convertToLayer(pages.convert(convert(page.bounds(for: displayBox), from: page), from: self)).intersection(view))
        }
        return drawn(root) >= 0.98 * paper
    }

    /// Runs `show` once the pages in view are drawn, a quarter of a second from now at the latest.
    func whenDrawn(by limit: Date = Date(timeIntervalSinceNow: 0.25), _ show: @escaping () -> Void) {
        // (From the next turn of the run loop on: `go(to:)` ends in that one.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.004) { [weak self] in
            guard let self, !self.isDrawn, Date() < limit else { return show() }
            self.whenDrawn(by: limit, show)
        }
    }

    /// Told to note `spot`, as the pages go out of sight or the project's places are saved.
    var keepPlace: (() -> Void)?
    func keepPlaceIfShown() { if window?.isOrderedOut == false, !isHiddenOrHasHiddenAncestor { keepPlace?() } }

    /// Where to go once the view is on screen, laid out: it had no size yet when told.
    private var due: Spot?

    var spot: Spot {
        if let due { return due }
        var corner = NSPoint(x: bounds.minX, y: topMiddle(scrollView?.contentInsets.top ?? 0).y)
        if let kept = (held ?? keptPlace)?.point { corner.y = convert(kept.at, from: kept.page).y }
        let page = document == nil ? nil : pageInView
        let fit = zooming?.fit ?? fitted
        return Spot(fitted: fit != nil, scale: zooming?.to ?? scaleFactor, width: bounds.width, atTop: scrollView?.isAtTop ?? true,
                     page: page.flatMap { document?.index(of: $0) } ?? 0, point: page.map { convert(corner, to: $0) }, whole: fit == .page)
    }

    /// Show `doc` at `spot`.
    func show(_ doc: PDFDocument, at spot: Spot) {
        due = nil
        fitted = spot.fit
        document = doc
        go(to: spot)
    }

    /// Go to a page of the document, from its top.
    func show(pageIndex: Int) {
        due = nil
        if zooming != nil { zoomFrame(1) }              // it would go on about the page left
        leavePlace()
        guard let page = document?.page(at: pageIndex) else { return }
        go(to: page)
        // Clear of the title bar, if the pages come off the pane's edges.
        let sheet = convert(page.bounds(for: displayBox), from: page)
        let top = convert(NSPoint(x: bounds.midX, y: isFlipped ? sheet.minY : sheet.maxY), to: page)
        place(top, on: page, fromTop: scrollView?.contentInsets.top ?? 0)
        keep(place(of: top, on: page))
    }

    /// Go to `spot`: the pages laid out at its zoom first (as it was, for this width, see
    /// `scaleWithWidth`), then scrolled there, and once more on the next turn of the run loop,
    /// after PDFKit's own deferred layout.
    func go(to spot: Spot) {
        stopZooming()
        guard window != nil, !bounds.isEmpty else { return due = spot }
        due = nil
        leavePlace()
        guard let doc = document else { return }
        fitted = spot.fit
        if fitted != nil { fit() } else { scaleFactor = clamped(spot.scale * (spot.width > 0 ? bounds.width / spot.width : 1)) }
        fitUnderTitlebar()
        layoutDocumentView()
        guard !spot.atTop, doc.pageCount > 0, let page = doc.page(at: min(max(spot.page, 0), doc.pageCount - 1)) else {
            scrollToTop()
            return keepingPlace {}                     // and hold it there through PDFKit's layout
        }
        let destination = spot.point.map { PDFDestination(page: page, at: $0) }
        func restore() {
            guard page.document === document else { return }
            if let destination { go(to: destination) } else { go(to: page) }
            // go(to:) puts the point at the top of the area it thinks is visible; put it back at
            // the very spot it was (see `Spot`).
            guard let point = spot.point else { return }
            place(point, on: page, fromTop: scrollView?.contentInsets.top ?? 0)
            keep(place(of: convert(NSPoint(x: bounds.midX, y: convert(point, from: page).y), to: page), on: page))
        }
        restore()
        DispatchQueue.main.async(execute: restore)
    }

    // MARK: Reading position

    // When the pages are laid out again (the view resized, which rescales them with its width,
    // or fitted again), the point of the page at the top of the visible area stays there, as
    // in Preview. (PDFKit's own anchoring doesn't count the title-bar inset, so a page drifted a
    // little with each rescale.) A reader at the top stays at the top: the point there lies in
    // the margin above the first page, which scales with the zoom. Either way the place is held
    // through the layout and PDFKit's own deferred one.

    /// A place the reader is at: its page, the point at the top of what can be read, and what puts them back there.
    private struct Place { let page: PDFPage?, point: (page: PDFPage, at: NSPoint)?, back: () -> Void }

    /// The place a `keepingPlace` change began from.
    private var held: Place?
    /// The same once that change is over, and where it left the pages: until they are moved on, a further
    /// change (the next step of a drag) keeps that place too. Near the document's end a narrow pane can't
    /// show it at the top, but it comes back there as the pane gets wider.
    private var kept: (place: Place, origin: NSPoint, scale: CGFloat)?

    /// Keep to `place` from where the pages are now.
    private func keep(_ place: Place) {
        kept = scrollView.map { (place, $0.contentView.bounds.origin, scaleFactor) }
        onPagesMoved?()
    }

    /// The pages go elsewhere on purpose.
    private func leavePlace() { held = nil; kept = nil }

    /// What `kept` holds, if the pages are still where it left them.
    private var keptPlace: Place? {
        guard let kept, let now = scrollView?.contentView.bounds.origin, abs(kept.scale - scaleFactor) < 1e-4,
              abs(kept.origin.x - now.x) < 0.5, abs(kept.origin.y - now.y) < 0.5 else { return nil }
        return kept.place
    }

    /// Make `change`, keeping the reader's place (see above): in changes that come together (a new
    /// size, then a title bar of another height), the one before the first, not one half-way.
    func keepingPlace(_ change: () -> Void) {
        let first = held == nil, place = held ?? keptPlace ?? readingPlace()
        held = place
        change()
        place.back()
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let place = self.held else { return }
            self.held = nil
            place.back()
            self.keep(place)
        }
    }

    /// Where the reader is now: the page point at the middle of the top of what can be read stays
    /// there, also as that moves with the title bar's height, both ways, so a zoomed page that
    /// scales with the width keeps the same part in view. A reader at the top stays at the top.
    private func readingPlace() -> Place {
        guard let sv = scrollView else { return Place(page: nil, point: nil) {} }
        let atTop = sv.isAtTop, top = topMiddle(sv.contentInsets.top)
        guard let page = page(for: top, nearest: true) else {
            return Place(page: nil, point: nil) { [weak self] in if atTop { self?.scrollToTop() } }
        }
        return place(of: convert(top, to: page), on: page, in: pageInView, atTop: atTop)
    }

    /// The place with point `p` on `page` at the middle of the top of what can be read, or for a
    /// reader at the top, with the pages there; `reading` a page just below it, if not that one.
    private func place(of p: NSPoint, on page: PDFPage, in reading: PDFPage? = nil, atTop: Bool = false) -> Place {
        Place(page: reading ?? page, point: (page, p)) { [weak self] in
            guard let self, let sv = self.scrollView else { return }
            if atTop { self.scrollToTop() }
            guard page.document === self.document else { return }
            self.place(p, on: page, at: self.topMiddle(sv.contentInsets.top), upAndDown: !atTop)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else { return super.setFrameSize(newSize) }
        let old = frame.width
        keepingPlace { super.setFrameSize(newSize); scaleWithWidth(from: old) }
    }

    /// The middle of this view's width, `fromTop` points below its top edge.
    private func topMiddle(_ fromTop: CGFloat) -> NSPoint {
        NSPoint(x: bounds.midX, y: isFlipped ? bounds.minY + fromTop : bounds.maxY - fromTop)
    }

    /// Scroll so that point `p` on `page` sits `fromTop` points below this view's top edge, as far
    /// as the document's ends allow. Unlike `go(to:)`, this means the same thing however PDFKit
    /// treats the title-bar inset.
    func place(_ p: NSPoint, on page: PDFPage, fromTop: CGFloat) {
        place(p, on: page, at: topMiddle(fromTop), sideways: false)
    }

    /// Scroll so that point `p` on `page` sits at `target` (in this view), as far as the
    /// document's ends allow, along the axes asked for.
    func place(_ p: NSPoint, on page: PDFPage, at target: NSPoint, sideways: Bool = true, upAndDown: Bool = true) {
        guard let sv = scrollView else { return }
        let clip = sv.contentView
        let now = clip.convert(convert(p, from: page), from: self)
        let want = clip.convert(target, from: self)
        var b = clip.bounds
        if upAndDown { b.origin.y += now.y - want.y }
        if sideways { b.origin.x += now.x - want.x }
        let o = clip.constrainBoundsRect(b).origin
        // (Exact: what is left out would add up over the steps of a resize.)
        guard abs(o.y - clip.bounds.origin.y) > 0.01 || abs(o.x - clip.bounds.origin.x) > 0.01 else { return }
        clip.scroll(to: o)
        sv.reflectScrolledClipView(clip)
    }
}

/// PDFKit view that reloads when `revision` changes, keeping the reader's page and zoom,
/// and flashes `highlight` after a forward SyncTeX search.
struct PDFPreview: NSViewRepresentable {
    let url: URL?
    let revision: Int
    /// Where the reader was in each file: one shown again opens there.
    let places: Places
    var highlight: SyncTeXTarget?
    /// The title bar's zoom buttons and page counter for this view.
    let controls: PDFControls
    /// See `LeafPDFView.holdsFit`.
    var holdsFit = true
    /// See `LeafPDFView.pageShade`.
    var pageShade: PageShades.Tone?
    var onCommandClick: ((Int, Double, Double) -> Void)?
    /// To-dos the PDF doesn't typeset, pinned at their lines, and what a click on one does.
    var pins: [TodoPin] = []
    /// The pins' ring colour (one for every page: the look is app-wide).
    var pinColor: NSColor = .systemOrange
    var onPin: ((Todo.ID) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LeafPDFView {
        let v = LeafPDFView()
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        // Fitted to the width, a page meets the pane's edges, with no strip of background beside
        // it (a dark line in dark themes), the first page meets the window's top and the last its
        // bottom (`restOnBottom`); pages keep PDFKit's own gap between them, all of it below each
        // page. No shadows, which
        // darken the page's rim.
        v.pageShadowsEnabled = false
        var margins = v.pageBreakMargins
        margins.bottom += margins.top
        margins.top = 0
        margins.left = 0
        margins.right = 0
        v.pageBreakMargins = margins
        v.backgroundColor = .clear          // the window's pane background shows around the pages
        controls.view = v
        TitlebarPaper.add(v)
        return v
    }

    func updateNSView(_ v: LeafPDFView, context: Context) {
        v.onCommandClick = onCommandClick
        v.onPin = onPin
        v.holdsFit = holdsFit
        v.pageShade = pageShade
        reloadIfNeeded(v, context.coordinator)
        pin(pins, in: v, context.coordinator)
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
        let another = c.loadedURL != url
        if another { v.keepPlaceIfShown() }        // the file left for another
        v.keepPlace = { [weak v] in if let url, let v, v.document != nil { places[pdf: url] = v.spot } }
        c.loadedRevision = revision
        c.loadedURL = url

        c.loading?.cancel()
        // The same file again (rewritten) stays where the reader is, and the pages on show stay
        // until the new ones are read, off the main thread: a book's worth takes a while. A file
        // come back to returns where it was left; one seen for the first time starts fitted, at its top.
        if !another, let url, v.document != nil {
            c.loading = Task {
                // (Unreadable while the next typeset is writing it: the old pages stay.)
                guard let doc = await PDFDocument.read(url), !Task.isCancelled else { return }
                show(doc, at: v.spot, in: v, c)
                pin(c.pins, in: v, c)
            }
        } else {
            show(url.flatMap(PDFDocument.open), at: url.flatMap { places[pdf: $0] } ?? .start, in: v, c)
        }
    }

    /// The page count and the view's visibility follow what loaded, nothing included: an empty
    /// PDFView paints a white backdrop, and setting no document again posts no change.
    private func show(_ doc: PDFDocument?, at spot: LeafPDFView.Spot, in v: LeafPDFView, _ c: Coordinator) {
        if let doc { v.show(doc, at: spot) } else { v.document = nil }
        v.isHidden = v.document == nil
        controls.refresh()
    }

    /// Put the pins on their pages: again for a new document, which has none. The view draws
    /// again when any page's pins changed (PDFKit's `annotationsChanged(on:)` redraws nothing for
    /// a page's own drawing).
    private func pin(_ pins: [TodoPin], in v: LeafPDFView, _ c: Coordinator) {
        if LeafPDFPage.ink != pinColor.cgColor { LeafPDFPage.ink = pinColor.cgColor; v.needsDisplay = true }
        let had = c.pinned === v.document ? c.pins : []
        c.pins = pins
        guard let doc = v.document, c.pinned !== doc || had != pins else { return }
        c.pinned = doc
        let byPage = Dictionary(grouping: pins, by: \.pageIndex)
        for i in Set(had.map(\.pageIndex)).union(byPage.keys) where (0..<doc.pageCount).contains(i) {
            guard let page = doc.page(at: i) as? LeafPDFPage, page.pins != byPage[i] ?? [] else { continue }
            page.pins = byPage[i] ?? []
            v.needsDisplay = true
        }
    }

    private func flash(_ target: SyncTeXTarget, in v: LeafPDFView, coordinator: Coordinator) {
        guard let page = v.document?.page(at: target.pageIndex) else { return }
        v.show(pageIndex: target.pageIndex)
        guard let first = target.rects.first else { return }   // e.g. a whole beamer slide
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
        /// The file, typeset again, being read.
        var loading: Task<Void, Never>?
        var shownHighlight: UUID?
        var marks: [PDFAnnotation] = []
        var pins: [TodoPin] = []
        weak var pinned: PDFDocument?
    }
}

/// A page that draws its to-dos' pins in its right margin, level with their lines: small dashed
/// rings, as the editor marks a to-do that isn't in the PDF. Drawn with the page (PDFKit's own way
/// to add to a page: `PDFDocumentDelegate.classForPage`), so they are as sharp as its text at any
/// zoom, and never saved into the file.
final class LeafPDFPage: PDFPage {
    /// Set on the main thread, read where PDFKit draws (any thread). PDFKit makes these pages
    /// through a private Objective-C initialiser that skips Swift's, so a stored property starts
    /// as zeroed memory: only an optional is safe there (zero reads as nil), and the lock is shared.
    var pins: [TodoPin] {
        get { Self.lock.withLock { stored ?? [] } }
        set { Self.lock.withLock { stored = newValue } }
    }
    private var stored: [TodoPin]?
    private static let lock = NSLock()
    /// The pins' colour, on every page (see `PDFPreview.pinColor`).
    static var ink: CGColor {
        get { lock.withLock { storedInk } }
        set { lock.withLock { storedInk = newValue } }
    }
    private static var storedInk = NSColor.systemOrange.cgColor

    /// Where `pin` sits, in page space.
    private func ring(_ pin: TodoPin) -> CGRect {
        let d = TodoPin.size
        return CGRect(x: bounds(for: .mediaBox).maxX - 3 * d - CGFloat(pin.column) * (d + 3), y: pin.y - d / 2, width: d, height: d)
    }

    func pin(at point: CGPoint) -> TodoPin? {
        pins.first { ring($0).insetBy(dx: -3, dy: -3).contains(point) }
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        let pins = self.pins
        guard !pins.isEmpty else { return }
        context.saveGState()
        context.setLineWidth(1.2)
        context.setLineDash(phase: 0, lengths: [1.6, 1.4])
        context.setFillColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setStrokeColor(Self.ink)
        for pin in pins {
            let r = ring(pin).insetBy(dx: 0.6, dy: 0.6)
            context.fillEllipse(in: r)
            context.strokeEllipse(in: r)
        }
        context.restoreGState()
    }
}

/// Makes the pages of the PDFs Leaf shows `LeafPDFPage`s.
private final class LeafPages: NSObject, PDFDocumentDelegate {
    static let shared = LeafPages()
    func classForPage() -> AnyClass { LeafPDFPage.self }
}

extension PDFDocument {
    /// A page's index here; nil for a page of another document, as a view may still name while this
    /// one takes that one's place (`index(for:)` gives `NSNotFound`, a number that breaks sums).
    func index(of page: PDFPage) -> Int? {
        let i = index(for: page)
        return i == NSNotFound ? nil : i
    }

    /// A PDF, or an image as a one-page document, so that one view shows both.
    static func open(_ url: URL) -> PDFDocument? {
        if let doc = PDFDocument(url: url) {
            doc.delegate = LeafPages.shared
            return doc
        }
        // An empty or damaged PDF, as a typeset cut off leaves it, makes an image too, but one that can't be
        // drawn, and PDFKit raises an exception for that.
        guard let image = NSImage(contentsOf: url), image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil,
              let page = PDFPage(image: image) else { return nil }
        let doc = ImageDocument()
        doc.insert(page, at: 0)
        return doc
    }

    /// `open`, off the main thread, with every page and its size already read (laying the pages
    /// out asks for them all).
    nonisolated static func read(_ url: URL) async -> PDFDocument? {
        guard let doc = open(url) else { return nil }
        for i in 0..<doc.pageCount { _ = doc.page(at: i)?.bounds(for: .cropBox) }
        return doc
    }
}

/// A picture shown as a one-page PDF (`PDFDocument.open`): it has an actual size, past which it
/// only blurs (`LeafPDFView.scale(of:)`).
final class ImageDocument: PDFDocument {}

/// What the title bar and the View menu show and do for one PDF view: the page in view and the
/// page count, and the zoom.
@MainActor
final class PDFControls: ObservableObject {
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 0
    /// The fit that the fit button goes to: the page's, once the pages are fitted to the width.
    @Published private(set) var nextFit = LeafPDFView.Fit.page
    private let observers = Observers()

    weak var view: LeafPDFView? {
        didSet {
            observers.removeAll()
            guard let view else { return }
            view.onPagesMoved = { [weak self] in self?.refresh() }
            for name in [Notification.Name.PDFViewPageChanged, .PDFViewDocumentChanged] {
                observers.observe(name, object: view) { [weak self] _ in
                    self?.refresh()
                }
            }
        }
    }

    func zoom(in bigger: Bool) { view?.zoom(in: bigger) }
    func zoom(to fit: LeafPDFView.Fit) { view?.zoom(to: fit) }
    /// The view has the keys (it, or a view in it, is its window's first responder).
    var hasKeys: Bool {
        guard let view, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }
    func show(pageIndex: Int) { view?.show(pageIndex: pageIndex) }

    /// View ▸ Go to Page…: asks for a page in a sheet on the PDF's window, as Preview does.
    func askForPage() {
        guard pageCount > 0, let window = view?.window else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Page"
        alert.informativeText = "Page \(page) of \(pageCount)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.stringValue = "\(page)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .alertFirstButtonReturn,
                      let n = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
                self.show(pageIndex: min(max(n, 1), self.pageCount) - 1)
            }
        }
    }

    /// Publishes only a real change, so scrolling within a page redraws nothing in the title bar.
    func refresh() {
        let doc = view?.document
        let count = doc?.pageCount ?? 0
        let now = view?.pageInView.flatMap { doc?.index(of: $0) }.map { $0 + 1 } ?? 0
        if pageCount != count { pageCount = count }
        if page != now { page = now }
        let next: LeafPDFView.Fit = view?.fitted == .width ? .page : .width
        if nextFit != next { nextFit = next }
    }
}

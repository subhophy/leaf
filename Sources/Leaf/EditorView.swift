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

extension NSTextView {
    /// The text as the text storage holds it. `string` bridges it to a Swift `String`, which
    /// copies all of it, so code that runs on every edit or redraw reads it from here.
    var nsString: NSString { textStorage?.mutableString ?? "" }
}

/// NSTextView that reports ⌘-click as "show this line in the PDF".
final class LeafTextView: NSTextView {
    var onCommandClick: ((Int) -> Void)?

    /// The text, which tells the typesetter where LaTeX may wrap (see `TeXTextStorage`). A text
    /// view made on a container of its own doesn't keep the text, so it is kept here.
    private let texStorage = TeXTextStorage()

    /// A TextKit 1 text view whose text container follows its width.
    init(size: NSSize) {
        let layout = NSLayoutManager()
        // Lay out only what is asked for (what shows, where you jump), not the whole text before
        // it: in a long file a new width, a jump to the end or a find highlight otherwise laid
        // out every line first, for seconds. Heights below are estimates until shown.
        layout.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: NSSize(width: size.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        texStorage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: NSRect(origin: .zero, size: size), textContainer: container)
        texStorage.willReplace = { [weak self] range, old, new in self?.willReplace(range, old, by: new) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Light text on a dark or see-through pane is drawn without macOS's font smoothing (which
    /// thickens strokes), so it doesn't bloom into a soft glow; dark text on light keeps it.
    var smoothsFonts = true { didSet { if smoothsFonts != oldValue { needsDisplay = true } } }
    /// Paper texture (`PaperGrain`), fixed to the text so it scrolls with it.
    var grain: PaperGrain.Texture? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        if !smoothsFonts { NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false) }
        super.draw(dirtyRect)
        suggestion.draw(in: dirtyRect)
        drawCoauthors()
    }

    /// Every redraw of the text reaches a point beyond what was invalidated, on whole points.
    /// AppKit paints a selection up to ¾ pt past the rect it invalidates for it, and rows here
    /// are fractional (27.5 pt at the default size), so clearing a selection could leave one
    /// pixel row of it behind. All of a text view's invalidations (selection, edits, marks,
    /// `setNeedsDisplay`) pass through this one method.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(NSIntegralRect(rect.insetBy(dx: -1, dy: -1)), avoidAdditionalLayout: flag)
    }

    // MARK: Changes and Undo

    /// Who is changing the text: you; someone else writing the file on this Mac; or a coauthor on Overleaf.
    enum Writer { case you, disk, coauthor }
    private var writer = Writer.you
    /// Told of each change but a coauthor's.
    var onChange: ((TextOp) -> Void)?
    /// Undo takes back what you did, and only that. The steps are the window's: the view's own `undoManager` is nil,
    /// or AppKit would add its steps to them.
    private(set) lazy var history = EditHistory({ [weak self] in self?.window?.undoManager }) { [weak self] op in self?.takeBack(op) }

    /// Every change of characters passes through here, right before it is made.
    private func willReplace(_ range: NSRange, _ old: String, by new: String) {
        let change = TextOp(at: range.location, old: old, new: new)
        guard !change.isEmpty else { return }
        if writer == .you { history.made(change, at: range.location, old: range.length, new: new) } else { history.moved(by: change) }
        if writer != .coauthor { onChange?(change) }
    }

    override func breakUndoCoalescing() {
        super.breakUndoCoalescing()
        history.close()
    }

    private func make(_ op: TextOp) {
        guard let storage = textStorage, let first = op.parts.first else { return }
        _ = shouldChangeText(in: first.range, replacementString: first.new)          // the find bar wants to know before
        // Each by itself, so that marks and folds between them stay; many at once are laid out together.
        let together = op.parts.count > 20
        if together { storage.beginEditing() }
        for p in op.parts { storage.replaceCharacters(in: p.range, with: p.new) }
        if together { storage.endEditing() }
        didChangeText()
    }

    /// Make someone else's change. The caret, the selection and your place in the text stay where they are in it.
    func take(_ op: TextOp, by writer: Writer) {
        guard !op.isEmpty else { return }
        let place = place(), caret = selectedRange()
        self.writer = writer
        make(op)
        self.writer = .you
        let start = op.moved(caret.location), end = max(start, op.moved(NSMaxRange(caret)))
        let moved = NSRange(location: start, length: end - start)
        if selectedRange() != moved { setSelectedRange(moved) }
        if let place { restore(.init(index: op.moved(place.index), offset: place.offset)) }
    }

    private func takeBack(_ op: TextOp) {
        make(op)
        guard let last = op.parts.last else { return }
        let caret = NSRange(location: last.inserts ? last.end : last.at, length: 0)
        setSelectedRange(caret)
        scrollRangeToVisible(caret)
    }

    /// The coauthors' carets here (see `CoauthorCaret`), and where they were last drawn.
    var coauthors: [CoauthorCaret] = [] { didSet { if coauthors != oldValue { redrawCoauthors() } } }
    var shownCarets: [NSRect] = []
    var caretsDue: Task<Void, Never>?, namesFade: Task<Void, Never>?

    // MARK: Margins and line numbers

    /// Space between the text (with its line numbers) and the view's left and right edges.
    var margin: CGFloat = 28 { didSet { if margin != oldValue { fitInsets() } } }
    /// The line numbers' colour; nil hides them. Each line of the file gets one number, beside its
    /// first row, so a line that wraps over several rows is still one line.
    var lineNumberColor: NSColor? {
        didSet { if lineNumberColor != oldValue { fitInsets(); marginView.needsDisplay = true } }
    }
    /// Width of the line numbers' column and the environments' bars, the gap after them included.
    private var gutter: CGFloat = 0

    /// The text sits right of the line numbers; the inset on each side is half the space they and
    /// the margins take, so the text keeps `margin` on its right.
    override var textContainerOrigin: NSPoint { NSPoint(x: margin + gutter, y: super.textContainerOrigin.y) }

    /// The margin left of the text, for the line numbers and the environments' bars: NSTextView
    /// clips its own drawing to the text container, so they are drawn by a view of their own.
    private lazy var marginView: MarginView = {
        let v = MarginView()
        v.textView = self
        addSubview(v)
        return v
    }()

    private final class MarginView: NSView {
        weak var textView: LeafTextView?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }           // clicks go to the text
        override func draw(_ dirtyRect: NSRect) { textView?.drawMargin(in: dirtyRect) }

        // The pointer over the margin shows what a click there folds.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                                  .activeInKeyWindow, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) {
            textView?.hover = textView?.convert(event.locationInWindow, from: nil)
        }
        override func mouseExited(with event: NSEvent) { textView?.hover = nil }
    }

    private func fitMarginView() {
        let f = NSRect(x: 0, y: 0, width: textContainerOrigin.x, height: bounds.height)
        if marginView.frame != f { marginView.frame = f }
    }

    /// A new width (a pane shown or hidden, the sidebar, a window resize) reflows every line:
    /// keep your place (see `Place`), as a change of margin or font does. A new height alone
    /// comes from laying out text that had only an estimated height (drawing a part not laid
    /// out yet, or background layout); until you scroll, that too keeps the place, else the
    /// clip view follows the height change and the text jumps until the next reflow.
    override func setFrameSize(_ newSize: NSSize) {
        let reflow = newSize.width != frame.width
        let place = reflow || (newSize.height != frame.height && atKept) ? self.place() : nil
        super.setFrameSize(newSize)
        fitMarginView()
        if let place {
            // Only a reflow holds the place against AppKit's own scrolling (see `holding`): a
            // height change can come from a scroll you asked for laying out where it goes.
            if reflow {
                holding = place
                if !inLiveResize { DispatchQueue.main.async { [weak self] in self?.holding = nil } }
            }
            restore(place)
            // The margin is drawn from the layout, which every line may have changed: redraw
            // all of it now, not only what AppKit finds newly exposed, so the numbers move with
            // their lines during a drag rather than catch up when it ends.
            marginView.needsDisplay = true
        }
    }

    /// The place the last reflow kept, and the scroll position it left. Until you scroll or
    /// edit, every later reflow keeps that same place, rather than the top line it happened to
    /// leave: that line, reflowed, starts a little higher or lower, so taking it afresh each time
    /// let the text creep with every step of a drag (the divider's, a window edge's) and jump
    /// when a last width or AppKit's own anchoring arrived after it. During a live resize AppKit
    /// may move the view itself, so the place is kept whatever the scroll position.
    private var kept: (place: Place, y: CGFloat)?
    private var scrollY: CGFloat? { enclosingScrollView?.readable.minY }

    /// Whether the view is still where the last reflow left it. Within a point, not exactly:
    /// AppKit rounds the clip's position when the width changes by a fraction (1675.0000000000005
    /// becomes 1675), and that alone must not count as you having scrolled.
    private var atKept: Bool {
        guard let kept, let y = scrollY else { return false }
        return abs(kept.y - y) < 1
    }

    /// Taken before AppKit starts the resize: starting one (a split view's collapse animation
    /// does) lays out the text above, which can move the view before Leaf sees a reflow.
    override func viewWillStartLiveResize() {
        if !atKept { kept = visiblePlace().map { ($0, scrollY ?? 0) } }
        super.viewWillStartLiveResize()
        if let kept { restore(kept.place) }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if let kept { restore(kept.place) }
        holding = nil
    }

    /// Where you are in the text: a character, and how far the top of the visible area is below
    /// the top of its row (negative: above it). Survives reflowing, unlike a scroll offset in
    /// points. The character is the caret's while its row is in full view, so the line you work
    /// on holds still while the lines around it rewrap (as word processors keep it); else the
    /// one at the top of the visible area.
    struct Place { let index: Int; let offset: CGFloat }

    /// Where you are, to keep across a reflow: the place the last one kept, if you haven't moved
    /// since (see `kept`), else where you are now.
    /// While the editor is hidden (PDF Only), the place it had when last shown.
    func place() -> Place? {
        if let kept, inLiveResize || atKept || isHiddenOrHasHiddenAncestor { return kept.place }
        return visiblePlace()
    }

    private func visiblePlace() -> Place? {
        guard let scroll = enclosingScrollView, let lm = layoutManager, let tc = textContainer,
              !string.isEmpty else { return nil }
        let origin = textContainerOrigin
        var top: CGFloat { scroll.readable.minY }
        // Looking the glyph up can lay out text above it, and AppKit then scrolls to hold the
        // text where it is: look again from where that left the view, until it stays.
        var at = top, glyph = 0, line = NSRect.zero
        for _ in 0..<4 {
            at = top
            glyph = lm.glyphIndex(for: NSPoint(x: 0, y: max(0, at - origin.y)), in: tc)
            line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            if top == at { break }
        }
        if let caret = caretRow(from: at) { return Place(index: caret.index, offset: at - (caret.row.minY + origin.y)) }
        return Place(index: lm.characterIndexForGlyph(at: glyph), offset: at - (line.minY + origin.y))
    }

    /// The caret (a selection's start) and its row, if the row is in full view below `top`.
    /// Only text already laid out for the screen is looked at, so this lays out nothing.
    private func caretRow(from top: CGFloat) -> (index: Int, row: NSRect)? {
        guard let scroll = enclosingScrollView, let lm = layoutManager, let tc = textContainer else { return nil }
        let origin = textContainerOrigin
        let bottom = scroll.readable.maxY
        let shown = lm.glyphRange(forBoundingRectWithoutAdditionalLayout:
                                    NSRect(x: 0, y: top - origin.y, width: tc.size.width, height: bottom - top), in: tc)
        let index = min(selectedRange().location, nsString.length - 1)
        let glyph = lm.glyphIndexForCharacter(at: index)
        guard NSLocationInRange(glyph, shown) else { return nil }
        let row = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        guard row.height > 0, row.minY + origin.y >= top, row.maxY + origin.y <= bottom else { return nil }
        return (index, row)
    }

    func restore(_ p: Place) {
        guard let scroll = enclosingScrollView, let y = scrollY(for: p) else { return }
        scrollClip(to: y)
        kept = (p, scroll.readable.minY)
    }

    /// The scroll offset that shows `p` at the top of the visible area (below the title bar).
    private func scrollY(for p: Place) -> CGFloat? {
        guard let scroll = enclosingScrollView, let lm = layoutManager, nsString.length > 0 else { return nil }
        let i = min(p.index, nsString.length - 1)
        lm.ensureLayout(forCharacterRange: NSRange(location: i, length: 1))
        let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil)
        let clip = scroll.contentView
        let minY = -clip.contentInsets.top
        let maxY = max(minY, frame.height - clip.bounds.height + clip.contentInsets.bottom)
        let y = line.minY + textContainerOrigin.y + min(p.offset, line.height) - clip.contentInsets.top
        return min(max(y, minY), maxY)
    }

    /// Scrolling by a page or a line goes by what you can read: the visible area less the title
    /// bar above it (text under the bar shows through it, so AppKit counts it as visible and
    /// paged 104 pt too far up and a line the wrong way). A page keeps the scroll view's
    /// overlap, as AppKit's own does.
    /// The amounts are AppKit's own for a text view (measured: twice the scroll view's 10 pt).
    override func scrollPageDown(_ sender: Any?) { scrollClip(by: pageHeight) }
    override func scrollPageUp(_ sender: Any?) { scrollClip(by: -pageHeight) }
    override func scrollLineDown(_ sender: Any?) { scrollClip(by: lineHeight) }
    override func scrollLineUp(_ sender: Any?) { scrollClip(by: -lineHeight) }

    private var lineHeight: CGFloat { 2 * (enclosingScrollView?.verticalLineScroll ?? 0) }
    private var pageHeight: CGFloat {
        guard let sv = enclosingScrollView else { return 0 }
        let readable = sv.readable.height
        return max(readable - 2 * sv.verticalPageScroll, readable / 2)
    }

    /// The place a reflow keeps until the window has shown it (through a live resize, to its
    /// end). Laying out only what shows, AppKit also moves the text after a new width, by its own
    /// anchor, which leaves out the title bar's inset (measured: the text rose by exactly the inset
    /// for the whole of a divider drag). Every scroll of the clip view is put to the document view
    /// here first, so the place wins.
    private var holding: Place?

    override func adjustScroll(_ newVisible: NSRect) -> NSRect {
        guard let p = holding, let y = scrollY(for: p) else { return super.adjustScroll(newVisible) }
        return NSRect(x: newVisible.minX, y: y, width: newVisible.width, height: newVisible.height)
    }

    /// The text changed (from any source), `edited` being the new text's range and `delta` the
    /// change in length: follow it with the lines, the structure and the folds, and widen the
    /// column if needed. What it costs grows with the edit, not with the file.
    func textChanged(_ edited: NSRange, delta: Int) {
        kept = nil
        suggestion.clear()
        if !issueMarks.isEmpty { issueMarks = issueMarks.compactMap { $0.moved(by: edited, delta: delta) } }
        if !todoMarks.isEmpty { todoMarks = todoMarks.compactMap { $0.moved(by: edited, delta: delta) } }
        if !coauthors.isEmpty { coauthors = coauthors.map { $0.moved(by: edited, delta: delta) } }
        lineIndex.edit(edited, delta: delta, in: nsString)
        parsed = parsed.moved(by: edited, delta: delta)
        blocks = nil
        headings = nil
        readStructure()
        if shownMatch != nil { shownMatch = nil; setNeedsDisplay(visibleRect) }   // it may have moved
        // Not while the text storage is processing the edit: the layout manager hasn't taken it yet.
        if let opened = folds.textEdited(edited, delta: delta) { DispatchQueue.main.async { self.relayout(opened) } }
        // Not while the text storage is still processing the edit: changing the inset relays it out.
        // Lines below the edit may have moved, and AppKit redraws only the text's own column.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.fitInsets()
            self.showMatch()
            // An environment that opened or closed changes the guides beyond the edited lines.
            self.marginView.setNeedsDisplay(self.marginView.visibleRect)
        }
    }

    func fitInsets() {
        barsWidth = guideColors == nil ? 0
            : Self.barStep * CGFloat(min(structureBlocks().map(\.depth).max() ?? 0, Self.barLevels - 1))
        var g = barsWidth
        if lineNumberColor != nil, let font {
            let digits = max(2, String(lines().count).count)
            let w = ("0" as NSString).size(withAttributes: [.font: numberFont(font)]).width
            g += (CGFloat(digits) * w + font.pointSize).rounded(.up)
        }
        let side = margin + g / 2
        guard g != gutter || textContainerInset.width != side else { return fitMarginView() }
        gutter = g
        textContainerInset = NSSize(width: side, height: textContainerInset.height)
        fitMarginView()
        marginView.needsDisplay = true
    }

    private func numberFont(_ font: NSFont) -> NSFont {
        NSFont(descriptor: font.fontDescriptor, size: (font.pointSize * 0.85).rounded()) ?? font
    }

    /// The file's lines, followed through every edit.
    func lines() -> LineIndex { lineIndex }
    private var lineIndex = LineIndex([UInt16]())

    // MARK: Structure

    /// The environment guides' colours (display only); nil hides them. Every environment other
    /// than `document` gets a thin bar in the margin, one column per level of nesting, as code
    /// editors draw indent guides; the innermost one around the caret is drawn in `active`.
    struct GuideColors: Equatable { let line, active: NSColor }
    var guideColors: GuideColors? {
        didSet {
            guard guideColors != oldValue else { return }
            blocks = nil
            fitInsets()
            marginView.needsDisplay = true
        }
    }
    /// Levels of nesting that get a bar; deeper environments go without.
    private static let barLevels = 8
    /// Distance between the bars of successive levels.
    private static let barStep: CGFloat = 5
    /// Room the bars need left of the text beyond the first: as many levels as the file nests
    /// (up to `barLevels`), so a shallow file keeps a narrow margin. Set by `fitInsets`.
    private var barsWidth: CGFloat = 0
    /// The hairline above each line the highlighter marks `.leafSection` (see `EditorAids.sectionLines`).
    var sectionRuleColor: NSColor? {
        didSet { if sectionRuleColor != oldValue { needsDisplay = true } }
    }
    /// An environment, from its \begin to its \end, and how deeply it is nested (0: outermost).
    private struct Block: Equatable { let range: NSRange, depth: Int }
    /// The environments that end, but `document`, in order of their \begin (see `TeXStructure`).
    private var blocks: [Block]?

    /// The file's structure: as last read, moved by the edits since (see `TeXStructure.moved`).
    func structure() -> TeXStructure { parsed }

    /// Read the structure again, off the main thread, so typing never waits for it: in a file of
    /// 50,000 lines that took longer than a frame. A frame or so later it is in place, and what
    /// it shows (the bracket pair at the caret, the guides, the folds) follows. Edits made
    /// meanwhile are read on the next pass.
    private func readStructure() {
        if reading { readAgain = true; return }
        reading = true
        let text = nsString.utf16Units
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { TeXStructure(utf16: text) }.value
            guard let self else { return }
            reading = false
            if readAgain { readAgain = false; return readStructure() }
            parsed = found
            blocks = nil
            headings = nil
            fitInsets()
            showMatch()
            marginView.setNeedsDisplay(marginView.visibleRect)
        }
    }
    private var reading = false, readAgain = false

    private func structureBlocks() -> [Block] {
        if let blocks { return blocks }
        let found = structure().environments.compactMap { e in
            e.end.flatMap { end in
                e.name == "document" ? nil
                    : Block(range: NSRange(location: e.begin.location, length: NSMaxRange(end) - e.begin.location), depth: e.depth)
            }
        }
        blocks = found
        return found
    }

    /// The innermost barred environment around the caret, and the one the margin last showed as such.
    private func activeBlock() -> Block? {
        let caret = selectedRange().location
        return structureBlocks().last {
            $0.depth < Self.barLevels && $0.range.location <= caret && caret <= NSMaxRange($0.range)
        }
    }
    private var shownActive: Block?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // The caret or a selection's end in folded lines (a search match, a jump, an arrow key): unfold them.
        let opened = folds.ranges.filter { f in ranges.contains { Self.reveals(f, $0.rangeValue) } }
        if !opened.isEmpty {
            opened.forEach(folds.remove)
            relayout(opened.reduce(opened[0], NSUnionRange))
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        kept = nil                                      // the place to keep follows the caret
        showMatch()
        completer.update(opening: false)
        suggestion.caretMoved(to: selectedRange().length == 0 ? selectedRange().location : -1)
        guard guideColors != nil, activeBlock() != shownActive else { return }
        marginView.setNeedsDisplay(marginView.visibleRect)
    }

    /// The characters on the rows `rect` covers, across the whole width (it may cover only the margin).
    func shownCharacters(in rect: NSRect) -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let rows = NSRect(x: 0, y: rect.minY - textContainerOrigin.y, width: tc.size.width, height: rect.height)
        return lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rows, in: tc), actualGlyphRange: nil)
    }

    /// The whole row (line fragment) of a character, in this view.
    func row(of char: Int) -> NSRect {
        guard let lm = layoutManager else { return .zero }
        let o = textContainerOrigin
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: char), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
    }

    /// The baseline of a character's row, in this view.
    func baseline(of char: Int) -> CGFloat {
        guard let lm = layoutManager else { return 0 }
        return row(of: char).minY + lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: char)).y
    }

    /// The area `chars` takes on each row it covers, with that row's baseline, in this view: as
    /// tall as the row and as wide as the glyphs of `chars` on it, less spaces at the row's end
    /// (never on to the edge, as a selection's rect runs). Asking for rows lays out the text down to them:
    /// drawing asks only for the part of a range on the rows it draws
    /// (`NSRange.clipped(to: shownCharacters(in:))`), so that a redraw costs what is shown, never
    /// what the file holds.
    func rowRects(_ chars: NSRange) -> [(rect: NSRect, baseline: CGFloat)] {
        guard let lm = layoutManager, let tc = textContainer else { return [] }
        let o = textContainerOrigin
        var out: [(rect: NSRect, baseline: CGFloat)] = []
        let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        guard glyphs.length > 0 else {         // a caret: where it stands on its row
            guard lm.numberOfGlyphs > 0 else { return [] }
            let row = self.row(of: chars.location)
            let x = lm.location(forGlyphAt: min(glyphs.location, lm.numberOfGlyphs - 1)).x + row.minX
            return [(NSRect(x: x, y: row.minY, width: 0, height: row.height), baseline(of: chars.location))]
        }
        let text = nsString
        lm.enumerateLineFragments(forGlyphRange: glyphs) { row, used, _, rowGlyphs, _ in
            var part = NSIntersectionRange(rowGlyphs, glyphs)
            // Not the spaces where the row wraps or ends, unless they are all it holds.
            while part.length > 1, TeXChar.isBlank(text.character(at: lm.characterIndexForGlyph(at: NSMaxRange(part) - 1))) {
                part.length -= 1
            }
            guard part.length > 0 else { return }
            let ink = lm.boundingRect(forGlyphRange: part, in: tc)
            let minX = max(ink.minX, used.minX), maxX = max(minX, min(ink.maxX, used.maxX))
            out.append((NSRect(x: minX + o.x, y: row.minY + o.y, width: maxX - minX, height: row.height),
                        self.baseline(of: lm.characterIndexForGlyph(at: part.location))))
        }
        return out
    }

    /// The environments with a guide on the rows `rect` covers, with the top and bottom of their
    /// part on those rows.
    private func shownBlocks(in rect: NSRect) -> [(block: Block, top: CGFloat, bottom: CGFloat)] {
        guard let shown = shownCharacters(in: rect) else { return [] }
        return structureBlocks().compactMap { b in
            guard b.depth < Self.barLevels, !folds.hides(b.range.location), let part = b.range.clipped(to: shown),
                  part.length > 0 else { return nil }
            return (b, row(of: part.location).minY, row(of: NSMaxRange(part) - 1).maxY)
        }
    }

    /// Behind the text: the paper's grain, a placeholder after each fold's first line, and the
    /// rules above sections.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        // See-through, the pane behind carries the paper's texture; opaque, the text view does.
        if let grain, drawsBackground { grain.draw(in: rect) }
        drawMatch(in: rect)
        drawMarkUnderlines(in: rect)
        for f in folds.ranges {
            guard let r = placeholder(for: f), r.intersects(rect) else { continue }
            foldColor.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            foldColor.setFill()
            for dx in [-1, 0, 1] as [CGFloat] {
                NSBezierPath(ovalIn: NSRect(x: r.midX + dx * 4.5 - 1.25, y: r.midY - 1.25, width: 2.5, height: 2.5)).fill()
            }
        }
        guard let rule = sectionRuleColor, let tc = textContainer, let storage = textStorage,
              let shown = shownCharacters(in: rect) else { return }
        let left = textContainerOrigin.x, width = tc.size.width
        rule.setFill()
        let hairline = 1 / max(window?.backingScaleFactor ?? 2, 1)
        let text = nsString
        var ruled = -1
        storage.enumerateAttribute(.leafSection, in: shown) { v, r, _ in
            // The rule sits above a heading's first row. A run found here can begin on a later
            // row (a redraw that starts on a wrapped row, as in scrolling), so start from its line.
            let line = text.lineRange(for: NSRange(location: r.location, length: 0)).location
            guard v != nil, line != ruled, !folds.hides(line) else { return }
            ruled = line
            let space = (storage.attribute(.paragraphStyle, at: line, effectiveRange: nil) as? NSParagraphStyle)?
                .paragraphSpacingBefore ?? 0
            NSRect(x: left, y: (row(of: line).minY + space / 2).rounded(), width: width, height: hairline).fill()
        }
    }

    /// In the margin: the environments' bars, outermost leftmost, then the line numbers,
    /// right-aligned a font size before the bars, on the baseline of each line's first row.
    fileprivate func drawMargin(in rect: NSRect) {
        let textLeft = textContainerOrigin.x
        let target = hover.flatMap(foldTarget)
        if let colors = guideColors {
            let active = activeBlock()
            shownActive = active
            for b in shownBlocks(in: rect) {
                let fold = foldRange(b.block)
                let lit = b.block == active || fold.map { $0 == target || folds.contains($0) } == true
                (lit ? colors.active : colors.line).setFill()
                let x = textLeft - 5 - barsWidth + Self.barStep * CGFloat(b.block.depth)
                let width: CGFloat = fold != nil && fold == target ? 2.5 : 1.5
                NSRect(x: x - (width - 1.5) / 2, y: b.top, width: width, height: b.bottom - b.top).fill()
            }
        }
        drawChevrons(in: rect, target: target)
        if lineNumberColor == nil { drawMarkDots(in: rect) }
        guard let color = lineNumberColor, let font, let lm = layoutManager,
              let chars = shownCharacters(in: rect) else { return }
        let starts = lines().starts, n = nsString.length
        let nf = numberFont(font)
        let attrs: [NSAttributedString.Key: Any] = [.font: nf, .foregroundColor: color]
        let flagged = markedLines(in: chars)
        var baseline = font.ascender
        // From the first line that starts at or before the drawn text.
        for i in (lines().line(at: chars.location) - 1)..<starts.count {
            let s = starts[i]
            guard s <= NSMaxRange(chars) else { break }
            if folds.hides(s) { continue }
            var frag: NSRect
            if s < n {
                let g = lm.glyphIndexForCharacter(at: s)
                frag = row(of: s)
                baseline = lm.location(forGlyphAt: g).y
            } else {
                frag = lm.extraLineFragmentRect.offsetBy(dx: textLeft, dy: textContainerOrigin.y)   // the empty last line
                if lm.extraLineFragmentRect.isEmpty { break }
            }
            let label = String(i + 1) as NSString
            let size = label.size(withAttributes: attrs)
            var a = attrs
            if let mark = flagged[s], mark.tintsNumber { a[.foregroundColor] = mark.color(signals) }   // see `markedLines`
            label.draw(at: NSPoint(x: textLeft - font.pointSize - barsWidth - size.width, y: frag.minY + baseline - nf.ascender),
                       withAttributes: a)
        }
    }

    // MARK: Compile issues

    /// The last typeset's issues in this file, at the characters each points at; drawn, followed
    /// through edits and clicked in `IssueMarks.swift`.
    var issueMarks: [IssueMark] = [] {
        didSet { if issueMarks != oldValue { needsDisplay = true; marginView.needsDisplay = true } }
    }
    /// The to-dos in this file, at their places (see `TodoMark`).
    var todoMarks: [TodoMark] = [] {
        didSet { if todoMarks != oldValue { needsDisplay = true; marginView.needsDisplay = true } }
    }
    /// A click on a mark's underline or its dot in the margin.
    var onMarkClick: ((EditorMark) -> Void)?

    // MARK: Matching delimiters

    /// The colour behind the delimiter the caret touches and its partner (see `TeXStructure`):
    /// the theme's selection colour, which every code colour stays legible on; nil shows none. Shown and drawn in `TeXStructure.swift`.
    var matchColor: NSColor? { didSet { if matchColor != oldValue { shownMatch = nil; needsDisplay = true; showMatch() } } }
    /// The file's structure (see `structure()`), and the pair shown.
    private var parsed = TeXStructure(utf16: [])
    var shownMatch: TeXStructure.Mark?

    // MARK: Completion

    /// Names offered as you type (see `Completer`), and ghost text that finishes the line (see `InlineSuggestion`).
    lazy var completer = Completer(self)
    lazy var suggestion = InlineSuggestion(self)

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        completer.update(opening: true)
        suggestion.update()
    }

    /// While the list is open, ↑ ↓ Tab Return and Esc are its keys; while ghost text shows, Tab and Esc are its.
    override func doCommand(by selector: Selector) {
        if !suggestion.handle(selector), !completer.handle(selector) { super.doCommand(by: selector) }
    }

    /// Esc (or F5): put ghost text away, else the list of names for what is typed at the caret,
    /// else the system's word completion.
    override func complete(_ sender: Any?) {
        if !suggestion.handle(#selector(complete(_:))), !completer.toggle() { super.complete(sender) }
    }

    override func resignFirstResponder() -> Bool {
        completer.close()
        suggestion.clear()
        return super.resignFirstResponder()
    }

    // MARK: Folding

    /// The folded lines; the layout manager's delegate, which hides them.
    let folds = Folds()
    /// The colour of fold placeholders and the headings' fold chevrons.
    var foldColor: NSColor = .secondaryLabelColor {
        didSet { if foldColor != oldValue { needsDisplay = true; marginView.needsDisplay = true } }
    }
    /// The theme's error, warning and note colours, for issue and to-do marks.
    var signals: Signals = .system {
        didSet { if signals != oldValue { needsDisplay = true; marginView.needsDisplay = true } }
    }
    /// The pointer over the margin, in this view; nil when it is elsewhere.
    fileprivate var hover: NSPoint? {
        didSet {
            guard (hover == nil) != (oldValue == nil) || hover.flatMap(foldTarget) != oldValue.flatMap(foldTarget) else { return }
            marginView.setNeedsDisplay(marginView.visibleRect)
        }
    }

    /// The lines an environment's fold hides: those between its \begin line and its \end line.
    private func foldRange(_ b: Block) -> NSRange? {
        let ns = nsString
        let start = NSMaxRange(ns.lineRange(for: NSRange(location: b.range.location, length: 0)))
        let end = ns.lineRange(for: NSRange(location: NSMaxRange(b.range) - 1, length: 0)).location
        return end > start ? NSRange(location: start, length: end - start) : nil
    }

    /// A sectioning command's line, and the lines its fold hides: up to the next heading of the
    /// same rank or higher, or \end{document}.
    private struct Heading { let line: NSRange, fold: NSRange? }
    private var headings: [Heading]?

    private func sectionHeadings() -> [Heading] {
        if let headings { return headings }
        let found = structure().headings, n = nsString.length
        // Each heading's fold stops at the next heading of its rank or higher (lower number):
        // from the last to the first, keeping only the headings that may still be such a stop.
        var list: [Heading] = [], stops: [TeXStructure.Heading] = []
        for h in found.reversed() {
            while let s = stops.last, s.rank > h.rank { stops.removeLast() }
            if h.rank > 0 {
                let start = NSMaxRange(h.line), stop = stops.last?.line.location ?? n
                list.append(Heading(line: h.line, fold: stop > start ? NSRange(location: start, length: stop - start) : nil))
            }
            stops.append(h)
        }
        let result = Array(list.reversed())
        headings = result
        return result
    }

    /// Everything that folds: each environment and section, from its first line to its end,
    /// with the lines its fold hides.
    private func foldables() -> [(extent: NSRange, fold: NSRange)] {
        let environments = structureBlocks().compactMap { b in foldRange(b).map { (extent: b.range, fold: $0) } }
        let sections = sectionHeadings().compactMap { h in
            h.fold.map { (extent: NSRange(location: h.line.location, length: NSMaxRange($0) - h.line.location), fold: $0) }
        }
        return environments + sections
    }

    /// Where the headings' chevrons sit: between the line numbers and the environments' bars.
    private var chevronX: CGFloat { textContainerOrigin.x - barsWidth - ((font?.pointSize ?? 13) + 5) / 2 }

    /// What a click at `p` in the margin folds or unfolds: a heading's chevron, or an environment's bar.
    private func foldTarget(at p: NSPoint) -> NSRange? {
        guard let chars = shownCharacters(in: NSRect(x: 0, y: p.y, width: 1, height: 1)) else { return nil }
        if abs(p.x - chevronX) <= 6 {
            return sectionHeadings().first { NSLocationInRange(chars.location, $0.line) }?.fold
        }
        guard guideColors != nil else { return nil }
        let left = textContainerOrigin.x - 5 - barsWidth
        guard p.x >= left - 3, p.x <= left + barsWidth + 4 else { return nil }
        let depth = (p.x - left) / Self.barStep
        return shownBlocks(in: NSRect(x: 0, y: p.y, width: 1, height: 1))
            .filter { $0.top <= p.y && p.y <= $0.bottom && foldRange($0.block) != nil }
            .min { abs(CGFloat($0.block.depth) - depth) < abs(CGFloat($1.block.depth) - depth) }
            .flatMap { foldRange($0.block) }
    }

    /// Beside each heading that folds: a chevron, pointing right while it is folded (always
    /// shown) or down while it is open (shown with the pointer over the margin), as in Xcode.
    private func drawChevrons(in rect: NSRect, target: NSRange?) {
        guard let chars = shownCharacters(in: rect), let font else { return }
        let x = chevronX, s: CGFloat = 3
        for h in sectionHeadings() where NSIntersectionRange(h.line, chars).length > 0 || NSLocationInRange(chars.location, h.line) {
            guard let fold = h.fold, !folds.hides(h.line.location) else { continue }
            let folded = folds.contains(fold)
            guard folded || hover != nil else { continue }
            let y = baseline(of: h.line.location) - font.capHeight / 2
            let path = NSBezierPath()
            if folded {
                path.move(to: NSPoint(x: x - s / 2, y: y - s)); path.line(to: NSPoint(x: x + s / 2, y: y))
                path.line(to: NSPoint(x: x - s / 2, y: y + s))
            } else {
                path.move(to: NSPoint(x: x - s, y: y - s / 2)); path.line(to: NSPoint(x: x, y: y + s / 2))
                path.line(to: NSPoint(x: x + s, y: y - s / 2))
            }
            path.lineWidth = 1.3
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            foldColor.withAlphaComponent(fold == target ? 1 : 0.6).setStroke()
            path.stroke()
        }
    }

    /// The placeholder drawn after a fold's first line (the line before the folded ones); a click
    /// on it unfolds. Nil when that line is itself folded away.
    private func placeholder(for f: NSRange) -> NSRect? {
        guard f.location > 0, !folds.hides(f.location - 1), let lm = layoutManager, let tc = textContainer,
              let font else { return nil }
        let end = f.location - 1                                 // the first line's line break
        let g = lm.glyphIndexForCharacter(at: end)
        let used = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
        let baseline = self.baseline(of: end)
        let h = (font.capHeight + 7).rounded(), w = (font.pointSize * 2).rounded()
        let left = textContainerOrigin.x
        let x = min(left + used.maxX + 6, left + tc.size.width - w)
        return NSRect(x: x, y: (baseline - font.capHeight / 2 - h / 2).rounded(), width: w, height: h)
    }

    /// Whether a selection shows text inside fold `f`: one of its ends lies among the folded lines.
    private static func reveals(_ f: NSRange, _ s: NSRange) -> Bool {
        NSLocationInRange(s.location, f) || (NSMaxRange(s) > f.location && NSMaxRange(s) < NSMaxRange(f))
    }

    private func toggleFold(_ f: NSRange) {
        let place = self.place()
        if folds.contains(f) {
            folds.remove(f)
        } else {
            // The caret moves out of the lines that fold, to the end of the line before them.
            if selectedRanges.contains(where: { Self.reveals(f, $0.rangeValue) }) {
                setSelectedRange(NSRange(location: f.location - 1, length: 0))
            }
            folds.insert(f)
        }
        relayout(f)
        if let place { restore(place) }
    }

    /// Lay `r` out again after folds in it changed.
    private func relayout(_ r: NSRange) {
        guard let lm = layoutManager else { return }
        let n = nsString.length
        let start = min(r.location, n), range = NSRange(location: start, length: min(NSMaxRange(r), n) - start)
        lm.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
        lm.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        lm.ensureLayout(forCharacterRange: range)
        sizeToFit()
        needsDisplay = true
        marginView.setNeedsDisplay(marginView.visibleRect)
    }

    /// Editor ▸ Fold (⌥⌘←): fold the innermost environment or section around the caret that is
    /// still open; again, the one around that.
    @objc func fold(_ sender: Any?) {
        let caret = selectedRange().location
        let open = foldables().filter {
            !folds.contains($0.fold) && (NSLocationInRange(caret, $0.extent) || caret == NSMaxRange($0.extent))
        }
        if let f = open.min(by: { $0.extent.length < $1.extent.length }) { toggleFold(f.fold) }
    }

    /// Editor ▸ Unfold (⌥⌘→): unfold the folds that follow the caret's line.
    @objc func unfold(_ sender: Any?) {
        let line = nsString.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        folds.ranges.filter { $0.location == NSMaxRange(line) }.forEach(toggleFold)
    }

    /// Editor ▸ Unfold All (⇧⌥⌘→).
    @objc func unfoldAll(_ sender: Any?) {
        guard !folds.isEmpty else { return }
        let place = self.place()
        folds.removeAll()
        relayout(NSRange(location: 0, length: nsString.length))
        if let place { restore(place) }
    }

    /// New text, with the caret at its start, where a file opens (setting `string` alone leaves
    /// the caret at the end, where typing would land out of sight).
    func load(_ text: String) {
        let told = texStorage.willReplace
        texStorage.willReplace = nil                          // another text, not a change to this one
        string = text
        texStorage.willReplace = told
        history.close()
        setSelectedRange(NSRange(location: 0, length: 0))
    }

    /// Edit ▸ Promote to Macro (⌃⌘M): make the selection a command (see `PromoteCard`); nil
    /// where the file isn't a LaTeX source.
    var onPromote: (() -> Void)?
    @objc func promoteToMacro(_ sender: Any?) {
        guard selectedRange().length > 0, let onPromote else { return NSSound.beep() }
        onPromote()
    }

    /// How the document loads the to-do packages: what Insert To-Do writes.
    var todoSetup = TodoSetup()

    /// Edit ▸ Insert To-Do: a note after the caret (or the selection) with the caret in it: its
    /// package's note when the document loads one, else a `% TODO:` comment at the line's end.
    @objc func insertTodo(_ sender: Any?) {
        let at = NSMaxRange(selectedRange())
        let command = todoSetup.loads(.todonotes) || todoSetup.loads(.easyTodo) ? "todo"
            : todoSetup.loads(.fixme) ? "fxnote" : nil
        if let command { return insert("\\\(command){}", at: at, caret: command.utf16.count + 2, name: "Insert To-Do") }
        let line = nsString.lineRange(for: NSRange(location: at, length: 0))
        let content = nsString.substring(with: line).trimmingCharacters(in: .newlines)
        let end = line.location + (content as NSString).length
        let comment = content.trimmingCharacters(in: .whitespaces).isEmpty ? "% TODO: " : " % TODO: "
        insert(comment, at: end, caret: comment.utf16.count, name: "Insert To-Do")
    }

    /// Edit ▸ Insert Missing Figure: todonotes' placeholder, with the caret in its text.
    @objc func insertMissingFigure(_ sender: Any?) {
        guard todoSetup.loads(.todonotes) else { return NSSound.beep() }
        insert("\\missingfigure{}", at: NSMaxRange(selectedRange()), caret: 15, name: "Insert Missing Figure")
    }

    private func insert(_ s: String, at: Int, caret: Int, name: String) {
        guard replace(NSRange(location: at, length: 0), with: s, actionName: name) else { return }
        setSelectedRange(NSRange(location: at + caret, length: 0))
    }

    /// The standard menu, with Promote to Macro first when there is a selection in a LaTeX source.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if let menu, onPromote != nil, selectedRange().length > 0 {
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(NSMenuItem(title: "Promote to Macro…", action: #selector(promoteToMacro(_:)), keyEquivalent: ""), at: 0)
        }
        return menu
    }

    /// Edit ▸ Toggle Comment (⌘/): comment out the lines the selection touches (the caret's line
    /// if nothing is selected), or uncomment them if every non-blank one is already a comment.
    /// As in Xcode and VS Code, "% " goes in at the block's smallest indentation, so indentation
    /// is kept, and uncommenting removes the first "%" and one space after it. One undo step.
    @objc func toggleComment(_ sender: Any?) {
        let ns = nsString
        let sel = selectedRange()
        // a selection that ends just after a newline doesn't take in the next line
        let ends = sel.length > 0 && ns.character(at: NSMaxRange(sel) - 1) == 10
        let range = ns.lineRange(for: ends ? NSRange(location: sel.location, length: sel.length - 1) : sel)
        let block = ns.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        func indent(_ l: String) -> Int { l.prefix { $0 == " " || $0 == "\t" }.count }
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !content.isEmpty else { return }
        let commented = content.allSatisfy { $0.dropFirst(indent($0)).hasPrefix("%") }
        let column = content.map(indent).min() ?? 0
        let out = lines.map { l -> String in
            if l.trimmingCharacters(in: .whitespaces).isEmpty { return l }
            if commented {
                var rest = l.dropFirst(indent(l)).dropFirst()            // drop "%"
                if rest.first == " " { rest = rest.dropFirst() }
                return String(l.prefix(indent(l))) + rest
            }
            return String(l.prefix(column)) + "% " + l.dropFirst(column)
        }
        let replacement = out.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        guard replace(range, with: replacement, actionName: "Toggle Comment") else { return }
        let length = (replacement as NSString).length - (trailingNewline ? 1 : 0)
        if sel.length == 0 {
            // keep the caret on the same character: shift it by the change if it sat past the marker
            let delta = (replacement as NSString).length - range.length
            let col = sel.location - range.location
            let at = col > (commented ? indent(lines[0]) : column) ? sel.location + delta : sel.location
            setSelectedRange(NSRange(location: min(max(at, range.location), range.location + length), length: 0))
        } else {
            setSelectedRange(NSRange(location: range.location, length: length))
        }
    }

    /// Replace `range` with `text` as one step of undo named `actionName`, as typing would (the
    /// delegate may refuse it). False when it was refused.
    @discardableResult
    func replace(_ range: NSRange, with text: String, actionName: String) -> Bool {
        guard shouldChangeText(in: range, replacementString: text) else { return false }
        history.close()
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        history.close()
        window?.undoManager?.setActionName(actionName)
        return true
    }

    /// Shows `range` at once, clear of the title bar and the find bar. The caret, moving a row at
    /// a time, is followed by the least scroll that puts its line fully in view. AppKit animates
    /// this scroll, and a held arrow key restarted the animation on every repeat: the view lagged
    /// behind the caret, then sprang after it. What lies wholly out of view (a search match, an
    /// undone edit) is a jump, and lands in the middle, not on the edge it came in by.
    override func scrollRangeToVisible(_ range: NSRange) {
        guard let r = rect(for: range), let sv = enclosingScrollView else { return super.scrollRangeToVisible(range) }
        // The row after one in view starts at the bottom edge at the latest, to within rounding.
        if r.minY > sv.readable.maxY + 1 || r.maxY < sv.readable.minY - 1 { return centre(range) }
        settle(range) { r, seen in r.maxY > seen.maxY ? min(r.maxY - seen.maxY, r.minY - seen.minY) : min(r.minY - seen.minY, 0) }
    }

    /// Scroll so that `range` sits in the middle of the readable text, as far as the document's
    /// ends allow (one taller than that shows from its start): where a jump from the PDF, to an
    /// error or to a match lands, so the lines around it are in view too.
    func centre(_ range: NSRange) {
        guard rect(for: range) != nil, enclosingScrollView != nil else { return super.scrollRangeToVisible(range) }
        settle(range) { r, seen in min(r.midY - seen.midY, r.minY - seen.minY) }
    }

    /// Scroll by `distance` (from `range`'s rect and the readable part of the text) until it is
    /// zero. Far from what is laid out, the rect is placed by estimated line heights; scrolling
    /// there lays the text out, which moves it (by screens, in a long file), so each step looks
    /// again. A few steps settle it; one that can't move stops.
    private func settle(_ range: NSRange, distance: (NSRect, NSRect) -> CGFloat) {
        for _ in 0..<5 {
            guard let r = rect(for: range), let sv = enclosingScrollView else { return }
            let y = sv.contentView.bounds.minY
            let d = distance(r, sv.readable)
            guard abs(d) > 0.5 else { return }
            scrollClip(by: d)
            if sv.contentView.bounds.minY == y { return }
        }
    }

    /// The area `range` takes in this view: for a caret, its whole line.
    private func rect(for range: NSRange) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let n = nsString.length
        var r: NSRect
        if range.location >= n && !lm.extraLineFragmentRect.isEmpty {
            r = lm.extraLineFragmentRect                    // the caret on the empty last line
        } else {
            let chars = NSRange(location: min(range.location, max(n - 1, 0)), length: max(range.length, 1))
            r = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil), in: tc)
            if range.length == 0 {                          // a caret: its whole line
                r = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: chars.location), effectiveRange: nil)
            }
        }
        return r.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// Scroll at once (no animation) by `dy`, within the document's ends.
    private func scrollClip(by dy: CGFloat) {
        guard let sv = enclosingScrollView, abs(dy) > 0.5 else { return }
        scrollClip(to: sv.contentView.bounds.minY + dy)
    }

    /// Scroll at once to `y`, on a whole point, within the document's ends. Every scroll Leaf
    /// makes itself comes here. A whole point because AppKit's wheel scrolling from a half point
    /// loses one point per event (measured: 1 pt events moved nothing down, double up).
    private func scrollClip(to y: CGFloat) {
        guard let sv = enclosingScrollView else { return }
        let clip = sv.contentView
        var b = clip.bounds
        b.origin.y = y.rounded()
        clip.scroll(to: clip.constrainBoundsRect(b).origin)
        sv.reflectScrolledClipView(clip)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let f = folds.ranges.first(where: { placeholder(for: $0)?.contains(p) == true })
            ?? (p.x < textContainerOrigin.x ? foldTarget(at: p) : nil) {
            return toggleFold(f)
        }
        if let mark = mark(inMarginAt: p) { return onMarkClick?(mark) ?? () }
        guard event.modifierFlags.contains(.command), let onCommandClick else {
            super.mouseDown(with: event)
            // A plain click (not a drag) on a mark's underline opens its card.
            if event.clickCount == 1, selectedRange().length == 0, let mark = mark(inTextAt: p) { onMarkClick?(mark) }
            return
        }
        let idx = min(characterIndexForInsertion(at: p), nsString.length)
        setSelectedRange(NSRange(location: idx, length: 0))
        onCommandClick(lines().line(at: idx))
    }
}

/// Plain text editor for SwiftUI, with LaTeX (and BibTeX) highlighting and no "smart" substitutions.
struct EditorView: NSViewRepresentable {
    /// The text to show when `revision` changes; edits go back through `onEdit`.
    var text: String
    var revision: Int
    /// Which file the text belongs to: new text for the same file keeps your place in it.
    var document: URL?
    /// Told the text after each edit, and the `revision` it was made in.
    var onEdit: (String, Int) -> Void
    /// Hands over the editor's end of what changes the open file from elsewhere, or follows its changes.
    var connect: (Coordinator) -> Void
    /// 1-based line to scroll to and select; reset to nil once handled.
    @Binding var jumpToLine: Int?
    var palette: EditorPalette
    var font: EditorFontChoice
    var fontSize: CGFloat
    /// Space between the text and the editor's left and right edges; lines wrap within it.
    var margin = CGFloat(EditorMargin.regular.rawValue)
    var aids: EditorAids = []
    /// Leave the background to the view behind (a material) instead of painting the theme colour.
    var translucent = false
    var onCommandClick: (Int) -> Void
    /// The caret moved: where it is now (UTF-16 offset).
    var onCaret: ((Int) -> Void)? = nil
    /// The last typeset's issues in this file, marked in the text.
    var issues: [CompileIssue] = []
    /// An issue to go to and open the card of; reset to nil once handled.
    @Binding var shownIssue: CompileIssue?
    /// The card for an issue, given its line in the editor and a way to close it.
    var issueCard: (CompileIssue, IssueLine?, @escaping () -> Void) -> AnyView
    /// This file's to-dos, marked in the text, and how the document loads their packages.
    var todos: [Todo] = []
    var todoSetup = TodoSetup()
    /// A to-do to go to and open the card of; reset to nil once handled.
    @Binding var shownTodo: Todo.ID?
    /// The card for a to-do, given a way to close it.
    var todoCard: (Todo, @escaping () -> Void) -> AnyView
    /// Edits to make in this file, as one change you can undo; reset to nil once made.
    @Binding var edits: TodoEdits?
    /// The names completion offers.
    var names: NameIndex?
    /// The project and its main file, for Promote to Macro.
    var root: URL?
    var mainFile: URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView(frame: .zero)
        scroll.softEdge = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let size = scroll.contentSize
        // TextKit 1, laid out in full: every line's height is known, so the view scrolls by exactly
        // the lines the caret moves (TextKit 2 estimates the lines it hasn't laid out yet, and
        // corrects them as they come into view, so holding ↓ made the text jump). Leaf also
        // measures lines through the layout manager, which would switch TextKit 2 off anyway.
        let tv = LeafTextView(size: size)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false                            // `EditHistory` instead
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        // No text checking at all (grammar, links, data detection, completion, inline predictions):
        // it suits prose, not LaTeX, and its per-keystroke work grows with the paragraph.
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.enabledTextCheckingTypes = 0
        tv.inlinePredictionType = .no
        tv.textContainerInset = NSSize(width: margin, height: 12)     // the title bar's inset is on top of this
        tv.margin = margin
        // Search: the standard macOS find bar (Edit ▸ Find: ⌘F find, ⌥⌘F find & replace, ⌘G / ⇧⌘G
        // next / previous, ⌘E use selection), with matches highlighted as you type.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true

        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.25
        tv.defaultParagraphStyle = para

        tv.layoutManager?.delegate = tv.folds
        scroll.documentView = tv
        tv.textStorage?.delegate = context.coordinator
        tv.load(text)
        context.coordinator.revision = revision
        context.coordinator.document = document
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        context.coordinator.textView = tv
        connect(context.coordinator)
        tv.onChange = { [weak coordinator = context.coordinator] in coordinator?.onChange?($0) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? LeafTextView else { return }
        tv.onCommandClick = onCommandClick
        tv.foldColor = palette.comment
        tv.signals = palette.signals
        let numbers = aids.contains(.lineNumbers) ? palette.comment : nil
        let guides = aids.contains(.environmentGuides)
            ? LeafTextView.GuideColors(line: palette.environment.withAlphaComponent(0.3),
                                       active: palette.environment.withAlphaComponent(0.75)) : nil
        // A change in the margin's width reflows the text: keep your place.
        let reflows = tv.margin != margin || (tv.lineNumberColor == nil) != (numbers == nil)
            || (tv.guideColors == nil) != (guides == nil)
        let place = reflows ? tv.place() : nil
        tv.margin = margin
        tv.lineNumberColor = numbers
        tv.guideColors = guides
        if let place { tv.restore(place) }
        tv.sectionRuleColor = aids.contains(.sectionLines) ? palette.brace.withAlphaComponent(0.45) : nil
        tv.matchColor = aids.contains(.matchingBrackets) ? palette.selection : nil
        tv.completer.automatic = aids.contains(.autocomplete)
        tv.completer.table = { [weak names] in names?.completions }
        tv.suggestion.enabled = aids.contains(.inlineSuggestions) && Syntax(document) == .latex
        tv.suggestion.table = tv.completer.table
        tv.suggestion.color = palette.text.withAlphaComponent(0.4)
        let c = context.coordinator
        // The same text under another name: the open file was moved. (Another file is always new text.)
        if revision == c.revision, document != c.document { c.document = document }
        let newText = revision != c.revision
        tv.isEditable = document != nil                  // with no file open, typing would go nowhere
        if newText {   // another file, or new text (a pull…)
            let sameFile = document == c.document
            // A file left for another keeps its place and caret, to come back to.
            if !sameFile, let old = c.document, let place = tv.place() { c.places[old] = (place, tv.selectedRange()) }
            let (place, caret) = sameFile ? (tv.place(), tv.selectedRange())
                : document.flatMap { c.places[$0] }.map { ($0.place, $0.caret) } ?? (nil, NSRange())
            tv.load(text)
            c.revision = revision
            c.document = document
            tv.window?.undoManager?.removeAllActions()
            c.rehighlight(tv)
            if let place {                             // the same file, or one come back to: where you were
                let n = (text as NSString).length
                tv.setSelectedRange(NSRange(location: min(caret.location, n), length: 0))
                tv.restore(place)
            } else {                                   // a file opened for the first time: at its top
                scroll.scrollToTop()
                scroll.flashScrollers()                // show where you are in the new file
            }
            DispatchQueue.main.async { c.onLoad?() }
        }
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        tv.completer.style = .init(font: c.highlighter.theme.font, background: palette.background,
                                   text: palette.text, detail: palette.comment, mark: palette.command, selection: palette.selection)
        if let line = jumpToLine {
            context.coordinator.select(line: line, in: tv)
            DispatchQueue.main.async { jumpToLine = nil }
        }
        if newText || issues != c.issues {
            c.issues = issues
            tv.issueMarks = IssueMark.marks(for: issues, in: tv.nsString)
        }
        if newText || todos != c.todos || todoSetup != c.todoSetup {
            c.todos = todos
            c.todoSetup = todoSetup
            // Read from the text as it was a moment ago: only those still in place (each starts
            // with its `\` or `%`); the rest follow once the outline reads the text again.
            let text = tv.nsString
            tv.todoMarks = todos.filter { t in
                NSMaxRange(t.range) <= text.length && [TeXChar.backslash, TeXChar.percent].contains(text.character(at: t.range.location))
            }.map { TodoMark($0, inPDF: $0.isInPDF(todoSetup)) }
        }
        tv.todoSetup = todoSetup
        tv.onMarkClick = { [weak tv, weak c] mark in if let tv { c?.show(mark, in: tv) } }
        tv.onPromote = Promote.isSource(document?.path ?? "") ? { [weak tv, weak c] in if let tv { c?.promote(in: tv) } } : nil
        if let batch = edits, let root, batch.file == document?.path(inside: root) {
            c.make(batch, in: tv)
            DispatchQueue.main.async { edits = nil }
        }
        if let issue = shownIssue {
            if let mark = tv.issueMarks.first(where: { $0.issue.id == issue.id }) {
                c.go(to: .issue(mark), in: tv)
            } else {
                c.select(line: issue.line, in: tv)
            }
            DispatchQueue.main.async { shownIssue = nil }
        }
        if let id = shownTodo {
            if let mark = tv.todoMarks.first(where: { $0.todo.id == id }) { c.go(to: .todo(mark), in: tv) }
            DispatchQueue.main.async { shownTodo = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: EditorView
        weak var textView: LeafTextView?
        /// Told of each change made here, of a new text shown, and of the caret.
        var onChange: ((TextOp) -> Void)?, onLoad: (() -> Void)?, onCaret: (() -> Void)?
        let highlighter = SyntaxHighlighter()
        private var appliedKey = ""
        /// The store's text revision the view shows, and the file it belongs to.
        var revision = -1
        var document: URL?
        /// Where each file left for another was, and its caret.
        var places: [URL: (place: LeafTextView.Place, caret: NSRange)] = [:]
        /// The issues the marks were made from, and the open card.
        var issues: [CompileIssue] = []
        var todos: [Todo] = []
        var todoSetup = TodoSetup()
        private var card: NSPopover?
        /// Characters edited since the last highlight, in current coordinates.
        private var pending: NSRange?

        init(_ parent: EditorView) { self.parent = parent }

        /// Every change of characters (typing, paste, undo, find & replace) passes through here.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range edited: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            (storage.layoutManagers.first?.firstTextView as? LeafTextView)?.textChanged(edited, delta: delta)
            guard let p = pending else { pending = edited; return }
            // Carry the earlier range across this edit: positions after the replaced text shift by
            // delta, positions inside it collapse to its end.
            let oldEnd = NSMaxRange(edited) - delta
            func map(_ x: Int) -> Int {
                x <= edited.location ? x : (x >= oldEnd ? x + delta : NSMaxRange(edited))
            }
            let a = map(p.location), b = max(map(NSMaxRange(p)), a)
            pending = NSUnionRange(NSRange(location: a, length: b - a), edited)
        }

        func textViewDidChangeSelection(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            parent.onCaret?(tv.selectedRange().location)
            onCaret?()
        }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView, let storage = tv.textStorage else { return }
            if let r = pending {
                pending = nil
                highlighter.highlight(storage, around: r)
            }
            parent.onEdit(tv.string, revision)
        }

        /// New text for the open file from elsewhere (another program, a pull, a merge). Only what differs is
        /// replaced, so the caret, your place and Undo carry on around it. False if `file` isn't shown.
        func take(_ text: String, for file: URL) -> Bool {
            guard document == file, let tv = textView else { return false }
            let old = Array(tv.string.utf16)
            tv.take(TextOp(LineEdit.between(tv.string, text).map { $0.trimmed(in: old) }, in: old), by: .disk)
            return true
        }

        /// Re-theme only when theme, font or size actually changed, keeping your place: a new
        /// font size reflows every line, and the same offset would show other text.
        func applyAppearance(to tv: LeafTextView, scroll: NSScrollView) {
            let key = "\(parent.palette.name)|\(parent.font.rawValue)|\(parent.fontSize)|\(parent.translucent)|\(parent.aids.intersection(SyntaxHighlighter.aids).rawValue)"
            guard key != appliedKey else { return }
            let place = appliedKey.isEmpty ? nil : tv.place()
            defer { if let place { tv.restore(place) } }
            appliedKey = key
            let p = parent.palette
            highlighter.theme = .init(palette: p, font: parent.font, size: parent.fontSize)
            highlighter.aids = parent.aids

            tv.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
            scroll.appearance = tv.appearance             // overlay scroller contrasts with the background
            tv.drawsBackground = !parent.translucent
            // A textured paper lies over its base colour; the two average the palette's paper.
            let ground = p.grain ? PaperGrain.base(ink: p.text, paper: p.background) : p.background
            tv.backgroundColor = ground
            scroll.drawsBackground = !parent.translucent
            scroll.backgroundColor = ground
            scroll.scrollerKnobStyle = p.isDark ? .light : .dark
            tv.insertionPointColor = p.cursor
            tv.smoothsFonts = !p.isDark
            tv.grain = p.grain ? PaperGrain.texture(ink: p.text, paper: p.background) : nil
            tv.selectedTextAttributes = [.backgroundColor: p.selection]
            tv.font = highlighter.theme.font
            tv.fitInsets()            // the numbers' width follows the font
            tv.typingAttributes = [
                .font: highlighter.theme.font,
                .foregroundColor: p.text,
                .paragraphStyle: tv.defaultParagraphStyle ?? NSParagraphStyle.default,
            ]
            rehighlight(tv)
        }

        func rehighlight(_ tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            pending = nil
            highlighter.syntax = Syntax(document)
            highlighter.paragraphStyle = tv.defaultParagraphStyle ?? .default
            highlighter.highlight(storage)
        }

        /// Put the caret at a mark, show exactly where it is, and open its card.
        func go(to mark: EditorMark, in tv: LeafTextView) {
            let r = mark.underlined ?? mark.range
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: r.location, length: 0))
            tv.centre(r)
            if r.length > 0 { tv.showFindIndicator(for: r) }
            show(mark, in: tv)
        }

        /// The mark's card, pointing at its first row of text.
        func show(_ mark: EditorMark, in tv: LeafTextView) {
            card?.close()
            let popover = NSPopover()
            popover.behavior = .transient
            let close = { [weak popover] in popover?.performClose(nil) ?? () }
            let content = switch mark {
            case .issue(let m): parent.issueCard(m.issue, line(of: m, in: tv), close)
            case .todo(let m): parent.todoCard(m.todo, close)
            }
            let host = NSHostingController(rootView: content)
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            popover.show(relativeTo: tv.anchor(for: mark.underlined ?? mark.range), of: tv, preferredEdge: .maxY)
            card = popover
        }

        /// The last batch made (see `make`).
        private var made: UUID?

        /// Make `batch`'s edits, last first, as one change to undo; none if the text has changed
        /// under any of them.
        func make(_ batch: TodoEdits, in tv: LeafTextView) {
            // The edit updates the view again before the binding clears: make each batch once.
            guard batch.id != made else { return }
            made = batch.id
            card?.close()
            let text = tv.nsString
            let list = batch.edits.sorted { $0.range.location > $1.range.location }
            guard list.allSatisfy({ e in NSMaxRange(e.range) <= text.length && (e.old.map { text.substring(with: e.range) == $0 } ?? true) })
            else { return NSSound.beep() }
            tv.breakUndoCoalescing()
            tv.window?.undoManager?.beginUndoGrouping()
            for e in list { _ = tv.replace(e.range, with: e.new, actionName: batch.name) }
            tv.window?.undoManager?.endUndoGrouping()
            tv.window?.undoManager?.setActionName(batch.name)
            tv.breakUndoCoalescing()
        }

        /// The Promote to Macro card, under the selection.
        @MainActor func promote(in tv: LeafTextView) {
            guard let root = parent.root, let file = parent.document?.path(inside: root), let names = parent.names else {
                return NSSound.beep()
            }
            card?.close()
            let selection = tv.selectedRange()
            let model = MacroPromotion(root: root, main: parent.mainFile?.path(inside: root),
                                       open: Promote.Source(file: file, text: tv.string), selection: selection, names: names.names)
            let popover = NSPopover()
            popover.behavior = .transient
            let host = NSHostingController(rootView: PromoteCard(model: model, commit: { [weak tv, weak popover] in
                popover?.performClose(nil)
                guard let tv else { return }
                tv.breakUndoCoalescing()
                let placed = model.commit(current: tv.string, undo: tv.window?.undoManager) { edits in
                    edits.allSatisfy { tv.replace($0.0, with: $0.1, actionName: "Promote to Macro") }
                }
                if let placed { tv.setSelectedRange(placed) } else { NSSound.beep() }
            }, close: { [weak popover] in popover?.performClose(nil) }))
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            let anchor = tv.rowRects(selection).last?.rect ?? .zero
            popover.show(relativeTo: anchor, of: tv, preferredEdge: .maxY)
            card = popover
        }

        /// The mark's line as it is now, the lines around it, and a way to replace it (one undo step).
        private func line(of mark: IssueMark, in tv: LeafTextView) -> IssueLine? {
            guard mark.range.location <= tv.nsString.length else { return nil }
            let index = tv.lines(), number = index.line(at: mark.range.location)
            let first = max(1, number - IssueLine.reach), last = min(index.count, number + IssueLine.reach)
            let lines = (first...last).compactMap { n in index.range(ofLine: n).map { tv.nsString.substring(with: $0) } }
            return IssueLine(number: number, lines: lines, first: first) { [weak tv] fix in
                // The line, if it still reads as it did.
                guard let tv, lines.indices.contains(fix.number - first), let range = tv.lines().range(ofLine: fix.number),
                      tv.nsString.substring(with: range) == lines[fix.number - first],
                      tv.replace(range, with: fix.line, actionName: "Apply Fix") else { return NSSound.beep() }
                tv.issueMarks.removeAll { $0.issue.id == mark.issue.id }
                tv.setSelectedRange(NSRange(location: range.location + (fix.line as NSString).length, length: 0))
            }
        }

        func select(line: Int, in tv: LeafTextView) {
            let index = tv.lines()
            let start = index.starts[min(max(line, 1), index.count) - 1]
            let range = tv.nsString.lineRange(for: NSRange(location: start, length: 0))
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(range)
            tv.centre(range)
            tv.showFindIndicator(for: range)
        }
    }
}

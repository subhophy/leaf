import AppKit
import SwiftUI

/// Scroll view with thin overlay scrollers that fade out when idle and reappear while you
/// scroll or move the pointer near the right edge, even if System Settings says
/// "Show scroll bars: Always" or a mouse is connected.
final class OverlayScrollView: NSScrollView {
    private var tracking: NSTrackingArea?
    private var styleObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollerStyle = .overlay
        // macOS resets the style when the user plugs in a mouse or changes the setting.
        styleObserver = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scrollerStyle = .overlay }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) } }

    // The text scrolls up under the title bar, but at rest the first line sits below it.
    override func layout() {
        super.layout()
        fitUnderTitlebar(self)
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

/// NSTextView that reports ⌘-click as "show this line in the PDF".
final class LeafTextView: NSTextView {
    var onCommandClick: ((Int) -> Void)?

    /// Light text on a dark or see-through pane is drawn without macOS's font smoothing (which
    /// thickens strokes), so it doesn't bloom into a soft glow; dark text on light keeps it.
    var smoothsFonts = true { didSet { if smoothsFonts != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        if !smoothsFonts { NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false) }
        super.draw(dirtyRect)
    }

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
    /// Where each line of the file starts (UTF-16 offsets); nil after a change, found again when needed.
    private var lineStarts: [Int]?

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
    }

    private func fitMarginView() {
        let f = NSRect(x: 0, y: 0, width: textContainerOrigin.x, height: bounds.height)
        if marginView.frame != f { marginView.frame = f }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitMarginView()
    }

    /// The text changed (from any source): count lines again, and widen the column if needed.
    func textChanged() {
        lineStarts = nil
        let oldBlocks = blocks
        blocks = nil
        // Not while the text storage is still processing the edit: changing the inset relays it out.
        // Lines below the edit may have moved, and AppKit redraws only the text's own column.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.fitInsets()
            let v = self.visibleRect
            // An environment that opened or closed changes the wash beyond the edited lines.
            self.marginView.setNeedsDisplay(self.marginView.visibleRect)
            if self.environmentColors != nil, self.structureBlocks() != oldBlocks ?? [] { self.setNeedsDisplay(v) }
        }
    }

    func fitInsets() {
        var g = barsWidth
        if lineNumberColor != nil, let font {
            let digits = max(2, String(starts().count).count)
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

    private func starts() -> [Int] {
        if let lineStarts { return lineStarts }
        var s = [0], i = 0
        for u in string.utf16 { i += 1; if u == 10 { s.append(i) } }
        lineStarts = s
        return s
    }

    // MARK: Structure

    /// The environment tint (display only); nil hides it. Each outermost environment other than
    /// `document` gets a faint wash. Every environment gets a thin bar in the margin, one column per
    /// level of nesting, as code editors draw indent guides; the innermost one around the caret
    /// has the stronger `activeBar`.
    struct EnvironmentColors: Equatable { let wash, bar, activeBar: NSColor }
    var environmentColors: EnvironmentColors? {
        didSet {
            guard environmentColors != oldValue else { return }
            blocks = nil
            fitInsets()
            needsDisplay = true
            marginView.needsDisplay = true
        }
    }
    /// Levels of nesting that get a bar; deeper environments go without.
    private static let barLevels = 4
    /// Distance between the bars of successive levels.
    private static let barStep: CGFloat = 3
    /// Room the bars need left of the text beyond the first.
    private var barsWidth: CGFloat { environmentColors == nil ? 0 : Self.barStep * CGFloat(Self.barLevels - 1) }
    /// The hairline above each line the highlighter marks `.leafSection` (see `EditorAids.sectionLines`).
    var sectionRuleColor: NSColor? {
        didSet { if sectionRuleColor != oldValue { needsDisplay = true } }
    }
    /// An environment, from its \begin to its \end, and how deeply it is nested (0: outermost).
    private struct Block: Equatable { let range: NSRange, depth: Int }
    /// The environments, in order of their \begin.
    private var blocks: [Block]?
    private static let environment = try! NSRegularExpression(pattern: #"(?<!\\)\\(begin|end)\{([^}\n]*)\}"#)

    private func structureBlocks() -> [Block] {
        if let blocks { return blocks }
        let ns = string as NSString
        var open: [(name: String, at: Int)] = [], found: [Block] = []
        Self.environment.enumerateMatches(in: string, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            // Not inside a comment: no unescaped % earlier on the line.
            let line = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
            let before = ns.substring(with: NSRange(location: line.location, length: m.range.location - line.location))
            if before.range(of: #"(?<!\\)%"#, options: .regularExpression) != nil { return }
            let name = ns.substring(with: m.range(at: 2))
            if name == "document" { return }
            if ns.substring(with: m.range(at: 1)) == "begin" {
                open.append((name, m.range.location))
            } else if let i = open.lastIndex(where: { $0.name == name }) {
                let start = open[i].at
                open.removeSubrange(i...)
                found.append(Block(range: NSRange(location: start, length: NSMaxRange(m.range) - start), depth: open.count))
            }
        }
        found.sort { $0.range.location < $1.range.location }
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
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard environmentColors != nil, activeBlock() != shownActive else { return }
        marginView.setNeedsDisplay(marginView.visibleRect)
    }

    /// The characters on the rows `rect` covers, across the whole width (it may cover only the margin).
    private func shownCharacters(in rect: NSRect) -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let rows = NSRect(x: 0, y: rect.minY - textContainerOrigin.y, width: tc.size.width, height: rect.height)
        return lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: rows, in: tc), actualGlyphRange: nil)
    }

    /// The whole row (line fragment) of a character, in this view.
    private func row(of char: Int) -> NSRect {
        guard let lm = layoutManager else { return .zero }
        let o = textContainerOrigin
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: char), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
    }

    /// The environments less than `depth` deep on the rows `rect` covers, with their top and bottom.
    private func shownBlocks(in rect: NSRect, depth: Int) -> [(block: Block, top: CGFloat, bottom: CGFloat)] {
        guard environmentColors != nil, let shown = shownCharacters(in: rect) else { return [] }
        return structureBlocks()
            .filter { $0.depth < depth
                && (NSIntersectionRange($0.range, shown).length > 0 || NSLocationInRange(shown.location, $0.range)) }
            .map { ($0, row(of: $0.range.location).minY, row(of: NSMaxRange($0.range) - 1).maxY) }
    }

    /// Behind the text: the environments' wash, and the rules above sections.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let tc = textContainer, let storage = textStorage, let shown = shownCharacters(in: rect) else { return }
        let left = textContainerOrigin.x, width = tc.size.width
        environmentColors?.wash.setFill()
        for b in shownBlocks(in: rect, depth: 1) {
            NSBezierPath(roundedRect: NSRect(x: left, y: b.top, width: width, height: b.bottom - b.top),
                         xRadius: 4, yRadius: 4).fill()
        }
        guard let rule = sectionRuleColor else { return }
        rule.setFill()
        let hairline = 1 / max(window?.backingScaleFactor ?? 2, 1)
        storage.enumerateAttribute(.leafSection, in: shown) { v, r, _ in
            guard v != nil else { return }
            let space = (storage.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle)?
                .paragraphSpacingBefore ?? 0
            NSRect(x: left, y: (row(of: r.location).minY + space / 2).rounded(), width: width, height: hairline).fill()
        }
    }

    /// In the margin: the environments' bars, outermost leftmost, then the line numbers,
    /// right-aligned a font size before the bars, on the baseline of each line's first row.
    fileprivate func drawMargin(in rect: NSRect) {
        let textLeft = textContainerOrigin.x
        if let colors = environmentColors {
            let active = activeBlock()
            shownActive = active
            for b in shownBlocks(in: rect, depth: Self.barLevels) {
                (b.block == active ? colors.activeBar : colors.bar).setFill()
                let x = textLeft - 5 - barsWidth + Self.barStep * CGFloat(b.block.depth)
                NSRect(x: x, y: b.top, width: 1.5, height: b.bottom - b.top).fill()
            }
        }
        guard let color = lineNumberColor, let font, let lm = layoutManager,
              let chars = shownCharacters(in: rect) else { return }
        let starts = starts(), n = (string as NSString).length
        let nf = numberFont(font)
        let attrs: [NSAttributedString.Key: Any] = [.font: nf, .foregroundColor: color]
        // The first line that starts at or before the drawn text.
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= chars.location { lo = mid } else { hi = mid - 1 } }
        var baseline = font.ascender
        for i in lo..<starts.count {
            let s = starts[i]
            guard s <= NSMaxRange(chars) else { break }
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
            label.draw(at: NSPoint(x: textLeft - font.pointSize - barsWidth - size.width, y: frag.minY + baseline - nf.ascender),
                       withAttributes: attrs)
        }
    }

    /// Edit ▸ Toggle Comment (⌘/): comment out the lines the selection touches (the caret's line
    /// if nothing is selected), or uncomment them if every non-blank one is already a comment.
    /// As in Xcode and VS Code, "% " goes in at the block's smallest indentation, so indentation
    /// is kept, and uncommenting removes the first "%" and one space after it. One undo step.
    @objc func toggleComment(_ sender: Any?) {
        let ns = string as NSString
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
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        undoManager?.setActionName("Toggle Comment")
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

    /// Follows the caret (or a found match) at once, by the least scroll that puts its line fully
    /// in view, clear of the title bar. AppKit animates this scroll, and a held arrow key restarted
    /// the animation on every repeat: the view lagged behind the caret, then sprang after it.
    override func scrollRangeToVisible(_ range: NSRange) {
        guard let r = rect(for: range), let sv = enclosingScrollView else { return super.scrollRangeToVisible(range) }
        let b = sv.contentView.bounds
        let top = b.minY + sv.contentInsets.top, bottom = b.maxY - sv.contentInsets.bottom
        if r.maxY > bottom { scrollClip(by: min(r.maxY - bottom, r.minY - top)) }
        else if r.minY < top { scrollClip(by: r.minY - top) }
    }

    /// Scroll so that `range` sits in the middle of the visible text (below the title bar), as
    /// far as the document's ends allow: where a jump from the PDF or to an error lands, so the
    /// lines around it are in view too.
    func centre(_ range: NSRange) {
        guard let r = rect(for: range), let sv = enclosingScrollView else { return scrollRangeToVisible(range) }
        let b = sv.contentView.bounds
        let middle = (b.minY + sv.contentInsets.top + b.maxY - sv.contentInsets.bottom) / 2
        scrollClip(by: r.midY - middle)
    }

    /// The area `range` takes in this view: for a caret, its whole line.
    private func rect(for range: NSRange) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let n = (string as NSString).length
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
        let clip = sv.contentView
        var b = clip.bounds
        b.origin.y += dy
        clip.scroll(to: clip.constrainBoundsRect(b).origin)
        sv.reflectScrolledClipView(clip)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let onCommandClick else {
            super.mouseDown(with: event); return
        }
        let idx = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let ns = string as NSString
        var line = 1
        ns.substring(to: min(idx, ns.length)).utf16.forEach { if $0 == 10 { line += 1 } }   // count "\n"
        setSelectedRange(NSRange(location: min(idx, ns.length), length: 0))
        onCommandClick(line)
    }
}

/// Plain text editor for SwiftUI, with LaTeX (and BibTeX) highlighting and no "smart" substitutions.
struct EditorView: NSViewRepresentable {
    /// The text to show when `revision` changes; edits go back through `onEdit`.
    var text: String
    var revision: Int
    /// Which file the text belongs to: new text for the same file keeps your place in it.
    var document: URL?
    var onEdit: (String) -> Void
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

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let size = scroll.contentSize
        // TextKit 1, laid out in full: every line's height is known, so the view scrolls by exactly
        // the lines the caret moves (TextKit 2 estimates the lines it hasn't laid out yet, and
        // corrects them as they come into view, so holding ↓ made the text jump). Leaf also
        // measures lines through the layout manager, which would switch TextKit 2 off anyway.
        let tv = LeafTextView(usingTextLayoutManager: false)
        tv.frame = NSRect(origin: .zero, size: size)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: size.width, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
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
        if #available(macOS 14.0, *) { tv.inlinePredictionType = .no }
        tv.textContainerInset = NSSize(width: margin, height: 12)     // the title bar's inset is on top of this
        tv.margin = margin
        // Search: the standard macOS find bar (Edit ▸ Find: ⌘F find, ⌥⌘F find & replace, ⌘G / ⇧⌘G
        // next / previous, ⌘E use selection), with matches highlighted as you type.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true

        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.25
        tv.defaultParagraphStyle = para

        scroll.documentView = tv
        tv.textStorage?.delegate = context.coordinator
        tv.string = text
        context.coordinator.revision = revision
        context.coordinator.document = document
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? LeafTextView else { return }
        tv.onCommandClick = onCommandClick
        let numbers = aids.contains(.lineNumbers) ? palette.comment : nil
        let environments = aids.contains(.environmentTint)
            ? LeafTextView.EnvironmentColors(wash: palette.environment.withAlphaComponent(0.06),
                                             bar: palette.environment.withAlphaComponent(0.3),
                                             activeBar: palette.environment.withAlphaComponent(0.75)) : nil
        // A change in the margin's width reflows the text: keep your place.
        if tv.margin != margin || (tv.lineNumberColor == nil) != (numbers == nil)
            || (tv.environmentColors == nil) != (environments == nil) {
            let place = context.coordinator.place(in: tv, scroll)
            tv.margin = margin
            tv.lineNumberColor = numbers
            tv.environmentColors = environments
            if let place { context.coordinator.restore(place, in: tv, scroll) }
        }
        tv.lineNumberColor = numbers                     // a new theme
        tv.environmentColors = environments
        tv.sectionRuleColor = aids.contains(.sectionLines) ? palette.brace.withAlphaComponent(0.45) : nil
        let c = context.coordinator
        if revision != c.revision || document != c.document {   // another file, or new text (a pull…)
            let sameFile = document == c.document
            let place = sameFile ? c.place(in: tv, scroll) : nil
            let caret = tv.selectedRange()
            tv.string = text
            c.revision = revision
            c.document = document
            tv.undoManager?.removeAllActions()
            c.rehighlight(tv)
            if let place {                             // the same file, changed: stay where you were
                let n = (text as NSString).length
                tv.setSelectedRange(NSRange(location: min(caret.location, n), length: 0))
                c.restore(place, in: tv, scroll)
            } else {
                tv.scroll(.zero)
                scroll.flashScrollers()                // show where you are in the new file
            }
        }
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        if let line = jumpToLine {
            context.coordinator.select(line: line, in: tv)
            DispatchQueue.main.async { jumpToLine = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: EditorView
        let highlighter = SyntaxHighlighter()
        private var appliedKey = ""
        /// The store's text revision the view shows, and the file it belongs to.
        var revision = -1
        var document: URL?
        /// Characters edited since the last highlight, in current coordinates.
        private var pending: NSRange?

        init(_ parent: EditorView) { self.parent = parent }

        /// Every change of characters (typing, paste, undo, find & replace) passes through here.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range edited: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            (storage.layoutManagers.first?.firstTextView as? LeafTextView)?.textChanged()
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

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView, let storage = tv.textStorage else { return }
            if let r = pending {
                pending = nil
                highlighter.highlight(storage, around: r)
            }
            parent.onEdit(tv.string)
        }

        /// Where you are in the text: the character at the top of the visible area, and how far
        /// above the top its line starts. Survives reflowing, unlike a scroll offset in points.
        struct Place { let index: Int; let offset: CGFloat }

        func place(in tv: NSTextView, _ scroll: NSScrollView) -> Place? {
            guard let lm = tv.layoutManager, let tc = tv.textContainer, !tv.string.isEmpty else { return nil }
            let top = scroll.contentView.bounds.minY + scroll.contentInsets.top
            let origin = tv.textContainerOrigin
            let glyph = lm.glyphIndex(for: NSPoint(x: 0, y: max(0, top - origin.y)), in: tc)
            let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            return Place(index: lm.characterIndexForGlyph(at: glyph), offset: top - (line.minY + origin.y))
        }

        func restore(_ p: Place, in tv: NSTextView, _ scroll: NSScrollView) {
            guard let lm = tv.layoutManager else { return }
            let n = (tv.string as NSString).length
            guard n > 0 else { return }
            let i = min(p.index, n - 1)
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: i + 1))
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil)
            let clip = scroll.contentView
            let minY = -scroll.contentInsets.top
            let maxY = max(minY, tv.frame.height - clip.bounds.height + scroll.contentInsets.bottom)
            let y = line.minY + tv.textContainerOrigin.y + min(max(p.offset, 0), line.height) - scroll.contentInsets.top
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(max(y, minY), maxY)))
            scroll.reflectScrolledClipView(clip)
        }

        /// Re-theme only when theme, font or size actually changed, keeping your place: a new
        /// font size reflows every line, and the same offset would show other text.
        func applyAppearance(to tv: NSTextView, scroll: NSScrollView) {
            let key = "\(parent.palette.name)|\(parent.font.rawValue)|\(parent.fontSize)|\(parent.translucent)|\(parent.aids.intersection(SyntaxHighlighter.aids).rawValue)"
            guard key != appliedKey else { return }
            let place = appliedKey.isEmpty ? nil : self.place(in: tv, scroll)
            defer { if let place { restore(place, in: tv, scroll) } }
            appliedKey = key
            let p = parent.palette
            highlighter.theme = .init(palette: p, font: parent.font, size: parent.fontSize)
            highlighter.aids = parent.aids

            tv.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
            scroll.appearance = tv.appearance             // overlay scroller contrasts with the background
            tv.drawsBackground = !parent.translucent
            tv.backgroundColor = p.background
            scroll.drawsBackground = !parent.translucent
            scroll.backgroundColor = p.background
            scroll.scrollerKnobStyle = p.isDark ? .light : .dark
            tv.insertionPointColor = p.cursor
            (tv as? LeafTextView)?.smoothsFonts = !p.isDark
            tv.selectedTextAttributes = [.backgroundColor: p.selection]
            tv.font = highlighter.theme.font
            (tv as? LeafTextView)?.fitInsets()            // the numbers' width follows the font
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

        func select(line: Int, in tv: LeafTextView) {
            let ns = tv.string as NSString
            var current = 1, location = 0
            while current < line && location < ns.length {
                location = NSMaxRange(ns.lineRange(for: NSRange(location: location, length: 0)))
                current += 1
            }
            let range = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(range)
            tv.centre(range)
            tv.showFindIndicator(for: range)
        }
    }
}

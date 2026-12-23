import AppKit

/// Ghost text after the caret: the likeliest way to finish the line, learned from the project's
/// own LaTeX (`Predictor`), drawn dimmed as you type. Tab takes it (one undo step), Esc puts it
/// away, and anything else (typing on, deleting, a click, an arrow key) makes a new guess or none.
/// It shows only at a line's end and while the list of names is closed, so it never covers text
/// and never competes with the list for Tab; taking a name from the list shows what usually
/// follows it (`\includegraphics`, Tab, then Tab again for its usual `[width=…]{`). Turned off with Inline Suggestions in Settings.
@MainActor
final class InlineSuggestion {
    private weak var textView: LeafTextView?
    /// What can be offered, as it is now.
    var table: () -> Completions? = { nil }
    var enabled = true { didSet { if !enabled { clear() } } }
    var color = NSColor.tertiaryLabelColor { didSet { if color != oldValue { redraw() } } }
    /// The text shown, and the caret it follows.
    private var shown: (text: String, at: Int)?
    /// Where it was last put; cleared from here, as an edit may have changed the layout.
    private var area: NSRect?

    /// The line's characters before the caret that a guess reads: plenty for the tokens it looks at,
    /// and a bound on the work per keystroke in a very long line.
    private static let window = 256

    init(_ textView: LeafTextView) { self.textView = textView }

    /// After typing (or taking a name from the list): guess again.
    func update() {
        clear()
        guard enabled, let tv = textView, !tv.completer.isShowing, tv.selectedRange().length == 0,
              let predictor = table()?.predictor else { return }
        let ns = tv.nsString, caret = tv.selectedRange().location
        var lineStart = 0, contentsEnd = 0
        ns.getLineStart(&lineStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        for i in caret..<contentsEnd where ![TeXChar.space, TeXChar.tab].contains(ns.character(at: i)) { return }
        let from = max(lineStart, caret - Self.window)
        guard caret > from else { return }
        var line = [UInt16](repeating: 0, count: caret - from)
        ns.getCharacters(&line, range: NSRange(location: from, length: caret - from))
        // Nothing in a comment (as for the list): a % that no backslash escapes.
        var i = 0
        while i < line.count {
            if line[i] == TeXChar.backslash { i += 2; continue }
            if line[i] == TeXChar.percent { return }
            i += 1
        }
        guard let text = predictor.suggestion(after: line, startsLine: from == lineStart) else { return }
        shown = (text, caret)
        area = frame()?.0
        redraw()
    }

    /// The text or the caret changed: the guess no longer applies.
    func clear() {
        guard shown != nil else { return }
        redraw()
        shown = nil
        area = nil
    }

    /// The caret moved to `caret`; a guess for elsewhere goes.
    func caretMoved(to caret: Int) { if shown?.at != caret { clear() } }

    /// A key's command while a guess shows: Tab takes it, Esc puts it away. True if taken.
    func handle(_ selector: Selector) -> Bool {
        guard let shown, let tv = textView else { return false }
        switch selector {
        case #selector(NSResponder.insertTab(_:)):
            clear()
            guard tv.replace(NSRange(location: shown.at, length: 0), with: shown.text, actionName: "Suggestion") else { return true }
            tv.setSelectedRange(NSRange(location: shown.at + shown.text.utf16.count, length: 0))
            tv.scrollRangeToVisible(tv.selectedRange())
            update()                                                // it may go on (a guess stops at 12 tokens)
            return true
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
            clear()
            return true
        default:
            return false
        }
    }

    /// Draw the guess after the caret, in the editor's font, up to the text's right edge.
    func draw(in dirty: NSRect) {
        guard let shown, let (rect, baseline) = frame(), let font = textView?.font else { return }
        area = rect
        guard rect.intersects(dirty) else { return }
        NSGraphicsContext.saveGraphicsState()
        rect.clip()
        NSAttributedString(string: shown.text, attributes: [.font: font, .foregroundColor: color])
            .draw(with: NSRect(x: rect.minX, y: baseline, width: .greatestFiniteMagnitude, height: 0), options: [])   // origin on the baseline, as the text's
        NSGraphicsContext.restoreGraphicsState()
    }

    private func redraw() { if let area { textView?.setNeedsDisplay(area) } }

    /// Where the guess goes: from the caret along its row to the text's right edge, and the row's baseline.
    private func frame() -> (NSRect, CGFloat)? {
        guard let shown, let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, let font = tv.font,
              shown.at > 0, shown.at <= tv.nsString.length else { return nil }
        // After the last character typed, which is on the caret's row (the caret is at the line's end).
        let glyph = lm.glyphIndexForCharacter(at: shown.at - 1)
        let origin = tv.textContainerOrigin
        let x = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).maxX + origin.x
        let row = tv.row(of: shown.at - 1)
        let right = origin.x + tc.size.width - tc.lineFragmentPadding
        let width = min((shown.text as NSString).size(withAttributes: [.font: font]).width + 2, right - x)
        guard width > 0 else { return nil }
        return (NSRect(x: x, y: row.minY, width: width, height: row.height), tv.baseline(of: shown.at - 1))
    }
}

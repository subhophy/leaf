import AppKit

/// A compile issue at the characters of the open file it points at. The range follows edits
/// elsewhere; an edit that touches it takes the mark away (you are fixing it) until the next
/// typeset says otherwise.
struct IssueMark: Equatable {
    let issue: CompileIssue
    var range: NSRange
    /// Underlined in the text: everything but layout issues, which mark their line in the margin only.
    var underlined: Bool { issue.severity != .layout && range.length > 0 }

    /// Marks for the issues of one file in `text`: each at its span, or at its line's text (its
    /// indentation and trailing spaces left out) when it has none, or the span no longer fits.
    static func marks(for issues: [CompileIssue], in text: NSString) -> [IssueMark] {
        let index = LineIndex(text)
        return issues.compactMap { issue in
            guard let range = index.range(ofLine: issue.line) else { return nil }
            let start = range.location, line = text.substring(with: range) as NSString
            if let span = issue.span, NSMaxRange(span) <= line.length {
                return IssueMark(issue: issue, range: NSRange(location: start + span.location, length: span.length))
            }
            let content = line.range(of: #"\S(.*\S)?"#, options: .regularExpression)
            return IssueMark(issue: issue, range: content.location == NSNotFound
                             ? NSRange(location: start, length: 0)
                             : NSRange(location: start + content.location, length: content.length))
        }
    }

    /// The mark after an edit that replaced `edited.length - delta` characters at `edited.location`
    /// with `edited`: shifted by `delta` if the edit came before it, nil if the edit touched it.
    func moved(by edited: NSRange, delta: Int) -> IssueMark? {
        let oldEnd = NSMaxRange(edited) - delta
        if oldEnd < range.location { return IssueMark(issue: issue, range: NSRange(location: range.location + delta, length: range.length)) }
        return edited.location > NSMaxRange(range) ? self : nil
    }
}

/// A to-do at its place in the open file, followed through edits until the outline reads the
/// file again. One not in the PDF (hidden by its option, or a comment) is drawn fainter.
struct TodoMark: Equatable {
    let todo: Todo
    var range: NSRange
    var words: NSRange
    let inPDF: Bool

    init(_ todo: Todo, inPDF: Bool) {
        self.todo = todo
        range = todo.range
        words = todo.words
        self.inPDF = inPDF
    }

    /// As `IssueMark.moved`.
    func moved(by edited: NSRange, delta: Int) -> TodoMark? {
        let oldEnd = NSMaxRange(edited) - delta
        if oldEnd < range.location {
            var m = self
            m.range.location += delta
            m.words.location += delta
            return m
        }
        return edited.location > NSMaxRange(range) ? self : nil
    }
}

/// What the editor marks: a compile issue, a to-do, or a comment or tracked change (see `ReviewMarks.swift`). The first two have a dot in the margin (or tint the
/// line number) and a line under their text; a click on either opens the mark's card.
enum EditorMark {
    case issue(IssueMark)
    case todo(TodoMark)
    case review(ReviewMark)

    var range: NSRange {
        switch self {
        case .issue(let m): return m.range
        case .todo(let m): return m.range
        case .review(let m): return m.range
        }
    }
    /// The text underlined, if any.
    var underlined: NSRange? {
        switch self {
        case .issue(let m): return m.underlined ? m.range : nil
        case .todo(let m): return m.words.length > 0 ? m.words : nil
        case .review: return nil
        }
    }
    func color(_ s: Signals) -> NSColor {
        switch self {
        case .issue(let m): return m.issue.severity.color(s)
        case .todo(let m): return m.todo.color(s)
        case .review(let m): return m.pieces[0].kind.color(s)
        }
    }
    /// How strongly its underline and margin dot are drawn: fainter for a to-do kept only in a
    /// comment (not in the PDF). Its line number keeps full strength, to stay readable.
    var strength: CGFloat {
        if case .todo(let m) = self, !m.inPDF { return 0.55 }
        return 1
    }
    /// Which of a line's marks it shows: errors and warnings, then to-dos, then layout advice.
    var rank: Int {
        switch self {
        case .issue(let m): return m.issue.severity == .layout ? 9 : m.issue.severity.rawValue
        case .todo(let m): return 2 + m.todo.level.rawValue
        case .review: return 10
        }
    }
    /// Whether its line number has dots under it: for layout advice, whose quiet colour is close to the numbers' own.
    var dotsNumber: Bool {
        if case .issue(let m) = self { return m.issue.severity == .layout }
        return false
    }
}

extension LeafTextView {
    /// Where the issue dots sit, without line numbers: at the inner end of the margin.
    private var dotX: CGFloat { max(margin - 10, 5) }

    var marks: [EditorMark] { issueMarks.map(EditorMark.issue) + todoMarks.map(EditorMark.todo) }

    /// The start of each line with marks that starts among the characters `shown`, and its most
    /// serious mark: with line numbers shown, its number takes the mark's colour instead of a dot
    /// beside it. Offsets only, so nothing is laid out, however many marks the file has.
    func markedLines(in shown: NSRange) -> [Int: EditorMark] {
        let index = lines(), n = nsString.length
        var found: [Int: EditorMark] = [:]
        for mark in marks where mark.range.location < n {
            let start = index.start(ofLineAt: mark.range.location)
            guard NSLocationInRange(start, shown), !folds.hides(start) else { continue }
            if let seen = found[start], seen.rank <= mark.rank { continue }
            found[start] = mark
        }
        return found
    }

    /// Under each issue a row of dots, as macOS marks a misspelling; under each to-do's words a
    /// hairline. In the mark's colour.
    func drawMarkUnderlines(in rect: NSRect) {
        guard let font, let shown = shownCharacters(in: rect.insetBy(dx: 0, dy: -4)) else { return }
        for mark in marks {
            guard let range = mark.underlined, !folds.hides(range.location), let part = range.clipped(to: shown) else { continue }
            mark.color(signals).withAlphaComponent(0.8 * mark.strength).setFill()
            for (line, baseline) in rowRects(part) where line.intersects(rect.insetBy(dx: 0, dy: -4)) {
                let y = baseline + max(2, -font.descender * 0.7)
                guard case .issue = mark else {
                    NSRect(x: line.minX, y: (y - 0.5).rounded(), width: line.width, height: 1).fill()
                    continue
                }
                let d: CGFloat = 2.2
                var x = line.minX
                while x + d <= line.maxX + 0.5 {
                    NSBezierPath(ovalIn: NSRect(x: x, y: y - d / 2, width: d, height: d)).fill()
                    x += d * 1.75
                }
            }
        }
    }

    /// Without line numbers, a small dot in the margin beside each row with marks, for the most
    /// serious: filled for an error or warning, a ring for a to-do (dashed when it isn't in the
    /// PDF) and for layout advice.
    func drawMarkDots(in rect: NSRect) {
        guard let font, let shown = shownCharacters(in: rect) else { return }
        let d: CGFloat = 6
        for (char, mark) in markedLines(in: shown) where row(of: char).intersects(rect) {
            let baseline = self.baseline(of: char)
            let dot = NSBezierPath(ovalIn: NSRect(x: dotX - d / 2, y: (baseline - font.xHeight / 2 - d / 2).rounded(),
                                                  width: d, height: d).insetBy(dx: 0.5, dy: 0.5))
            switch mark {
            case .issue(let m) where m.issue.severity != .layout:
                mark.color(signals).setFill()
                dot.fill()
            case .todo(let m) where !m.inPDF:
                mark.color(signals).withAlphaComponent(mark.strength).setStroke()
                dot.lineWidth = 1.2
                dot.setLineDash([1.6, 1.4], count: 2, phase: 0)
                dot.stroke()
            default:
                mark.color(signals).setStroke()
                dot.lineWidth = 1.2
                dot.stroke()
            }
        }
    }

    /// The most serious mark on the row at `p`, in the margin (its dot or line number).
    func mark(inMarginAt p: NSPoint) -> EditorMark? {
        guard !issueMarks.isEmpty || !todoMarks.isEmpty, p.x < textContainerOrigin.x,
              let shown = shownCharacters(in: NSRect(x: 0, y: p.y, width: 1, height: 1)) else { return nil }
        return markedLines(in: shown).first { (char, _) in
            let r = row(of: char)
            return r.minY <= p.y && p.y < r.maxY
        }?.value
    }

    /// The mark underlined at `p` in the text.
    func mark(inTextAt p: NSPoint) -> EditorMark? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let q = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        let g = lm.glyphIndex(for: q, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -1, dy: -2).contains(q) else { return nil }
        let i = lm.characterIndexForGlyph(at: g)
        return marks.filter { $0.underlined.map { NSLocationInRange(i, $0) } ?? false }.min { $0.rank < $1.rank }
    }

    /// The rectangle of a mark's first row of text, for a popover to point at.
    func anchor(for range: NSRange) -> NSRect {
        rowRects(NSRange(location: range.location, length: max(range.length, 1))).first?.rect ?? .zero
    }
}

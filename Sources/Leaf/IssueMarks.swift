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

extension LeafTextView {
    /// Where the issue dots sit, without line numbers: at the inner end of the margin.
    private var dotX: CGFloat { max(margin - 10, 5) }

    /// The start of each line with issues that starts among the characters `shown`, and its most
    /// serious issue: with line numbers shown, an error's or a warning's number takes its colour
    /// instead of a dot beside it. Offsets only, so nothing is laid out, however many issues the
    /// file has.
    func issueLines(in shown: NSRange) -> [Int: IssueMark] {
        let index = lines(), n = nsString.length
        var found: [Int: IssueMark] = [:]
        for mark in issueMarks where mark.range.location < n {
            let start = index.start(ofLineAt: mark.range.location)
            guard NSLocationInRange(start, shown), !folds.hides(start) else { continue }
            if let seen = found[start], seen.issue.severity <= mark.issue.severity { continue }
            found[start] = mark
        }
        return found
    }

    /// A row of dots under each underlined issue, as macOS marks a misspelling, in its colour.
    func drawIssueUnderlines(in rect: NSRect) {
        guard let font, let shown = shownCharacters(in: rect.insetBy(dx: 0, dy: -4)) else { return }
        for mark in issueMarks where mark.underlined && !folds.hides(mark.range.location) {
            guard let part = mark.range.clipped(to: shown) else { continue }
            mark.issue.severity.color.withAlphaComponent(0.8).setFill()
            for (line, baseline) in rowRects(part) where line.intersects(rect.insetBy(dx: 0, dy: -4)) {
                let y = baseline + max(2, -font.descender * 0.7), d: CGFloat = 2.2
                var x = line.minX
                while x + d <= line.maxX + 0.5 {
                    NSBezierPath(ovalIn: NSRect(x: x, y: y - d / 2, width: d, height: d)).fill()
                    x += d * 1.75
                }
            }
        }
    }

    /// Without line numbers, a small dot in the margin beside each row with issues, in the colour of the most serious;
    /// a ring for layout issues, which are only advice.
    func drawIssueDots(in rect: NSRect) {
        guard let font, let shown = shownCharacters(in: rect) else { return }
        let d: CGFloat = 6
        for (char, mark) in issueLines(in: shown) where row(of: char).intersects(rect) {
            let baseline = self.baseline(of: char)
            let dot = NSBezierPath(ovalIn: NSRect(x: dotX - d / 2, y: (baseline - font.xHeight / 2 - d / 2).rounded(),
                                                  width: d, height: d).insetBy(dx: 0.5, dy: 0.5))
            if mark.issue.severity == .layout {
                mark.issue.severity.color.setStroke()
                dot.lineWidth = 1
                dot.stroke()
            } else {
                mark.issue.severity.color.setFill()
                dot.fill()
            }
        }
    }

    /// The most serious issue on the row at `p`, in the margin (its dot or line number).
    func issueMark(inMarginAt p: NSPoint) -> IssueMark? {
        guard !issueMarks.isEmpty, p.x < textContainerOrigin.x,
              let shown = shownCharacters(in: NSRect(x: 0, y: p.y, width: 1, height: 1)) else { return nil }
        return issueLines(in: shown).first { (char, _) in
            let r = row(of: char)
            return r.minY <= p.y && p.y < r.maxY
        }?.value
    }

    /// The issue underlined at `p` in the text.
    func issueMark(inTextAt p: NSPoint) -> IssueMark? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let q = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
        let g = lm.glyphIndex(for: q, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).insetBy(dx: -1, dy: -2).contains(q) else { return nil }
        let i = lm.characterIndexForGlyph(at: g)
        return issueMarks.filter { $0.underlined && NSLocationInRange(i, $0.range) }.min { $0.issue.severity < $1.issue.severity }
    }

    /// The rectangle of a mark's first row of text, for a popover to point at.
    func anchor(for mark: IssueMark) -> NSRect {
        rowRects(NSRange(location: mark.range.location, length: max(mark.range.length, 1))).first?.rect ?? .zero
    }
}

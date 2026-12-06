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
        var starts = [0]
        for i in 0..<text.length where text.character(at: i) == 10 { starts.append(i + 1) }
        return issues.compactMap { issue in
            guard issue.line > 0, issue.line <= starts.count else { return nil }
            let start = starts[issue.line - 1]
            let end = issue.line < starts.count ? starts[issue.line] - 1 : text.length
            let line = text.substring(with: NSRange(location: start, length: end - start)) as NSString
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

    /// The start of each line with issues, and the most serious: with line numbers shown, an
    /// error's or a warning's number takes its colour instead of a dot beside it.
    func issueLines() -> [Int: CompileIssue.Severity] {
        Dictionary(uniqueKeysWithValues: issueRows().map { ($0.char, $0.mark.issue.severity) })
    }

    /// A row of dots under each underlined issue, as macOS marks a misspelling, in its colour.
    func drawIssueUnderlines(in rect: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, let font else { return }
        let o = textContainerOrigin
        for mark in issueMarks where mark.underlined && !folds.hides(mark.range.location) {
            let glyphs = lm.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
            mark.issue.severity.color.withAlphaComponent(0.8).setFill()
            lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                       in: tc) { r, _ in
                let line = r.offsetBy(dx: o.x, dy: o.y)
                guard line.intersects(rect.insetBy(dx: 0, dy: -4)) else { return }
                let g = lm.glyphIndex(for: NSPoint(x: r.minX + 1, y: r.midY), in: tc)
                let baseline = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + o.y + lm.location(forGlyphAt: g).y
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
        guard let lm = layoutManager, let font else { return }
        let d: CGFloat = 6
        for (row, char, mark) in issueRows() where row.intersects(rect) {
            let baseline = row.minY + lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: char)).y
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

    /// The first row of each line that has issues (where its number is), the line's first
    /// character, and its most serious issue.
    private func issueRows() -> [(row: NSRect, char: Int, mark: IssueMark)] {
        let ns = string as NSString
        var rows: [Int: (row: NSRect, char: Int, mark: IssueMark)] = [:]
        for mark in issueMarks where mark.range.location < ns.length {
            let start = ns.lineRange(for: NSRange(location: mark.range.location, length: 0)).location
            guard !folds.hides(start) else { continue }
            if let seen = rows[start], seen.mark.issue.severity <= mark.issue.severity { continue }
            rows[start] = (row(of: start), start, mark)
        }
        return Array(rows.values)
    }

    /// The most serious issue on the row at `p`, in the margin (its dot or line number).
    func issueMark(inMarginAt p: NSPoint) -> IssueMark? {
        guard !issueMarks.isEmpty, p.x < textContainerOrigin.x else { return nil }
        return issueRows().first { $0.row.minY <= p.y && p.y < $0.row.maxY }?.mark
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
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: mark.range.location, length: max(mark.range.length, 1)),
                                   actualCharacterRange: nil)
        var first: NSRect?
        lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                   in: tc) { r, stop in first = r; stop.pointee = true }
        return (first ?? .zero).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
}

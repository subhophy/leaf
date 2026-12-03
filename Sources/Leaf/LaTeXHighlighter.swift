import AppKit

/// Regex-based LaTeX syntax highlighter that paints attributes directly on an NSTextStorage.
/// Rules are applied in order; later rules win (so comments override everything).
final class LaTeXHighlighter {
    struct Theme {
        var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        var bold = NSFont.monospacedSystemFont(ofSize: 14, weight: .semibold)
        var text = NSColor.textColor
        var command = NSColor.systemIndigo
        var environment = NSColor.systemTeal
        var math = NSColor.systemOrange
        var brace = NSColor.secondaryLabelColor
        var comment = NSColor.tertiaryLabelColor
        var heading = NSColor.labelColor

        init() {}

        init(palette: EditorPalette, font choice: EditorFontChoice, size: CGFloat) {
            font = choice.font(size: size)
            bold = choice.font(size: size, bold: true)
            text = palette.text
            command = palette.command
            environment = palette.environment
            math = palette.math
            brace = palette.brace
            comment = palette.comment
            heading = palette.heading
        }
    }

    var theme = Theme()

    private struct Rule {
        let regex: NSRegularExpression
        let group: Int
        let attributes: (Theme) -> [NSAttributedString.Key: Any]
    }

    /// Compiled once and shared by every window's editor.
    private static let rules: [Rule] = {
        func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
            // Patterns are compile-time constants; a failure here is a programming error.
            try! NSRegularExpression(pattern: p, options: o)
        }
        return [
            // Display and inline math: $$…$$, $…$, \[…\], \(…\). None of them may cross a blank
            // line: TeX ends a paragraph there and refuses math that spans it ("Missing $ inserted"),
            // which is also what lets `highlight(_:around:)` repaint one paragraph at a time.
            Rule(regex: re(#"\$\$(?:(?!\n[ \t\r]*\n)[\s\S])*?\$\$|(?<!\\)\$(?:\\.|(?!\n[ \t\r]*\n)[^$\\])+?\$|\\\[(?:(?!\n[ \t\r]*\n)[\s\S])*?\\\]|\\\((?:(?!\n[ \t\r]*\n)[\s\S])*?\\\)"#),
                 group: 0, attributes: { [.foregroundColor: $0.math] }),
            // Control sequences: \foo, \foo*, and control symbols like \\ or \{
            Rule(regex: re(#"\\[A-Za-z@]+\*?|\\[^A-Za-z@\s]"#),
                 group: 0, attributes: { [.foregroundColor: $0.command] }),
            // Grouping characters
            Rule(regex: re(#"[{}\[\]]"#),
                 group: 0, attributes: { [.foregroundColor: $0.brace] }),
            // Environment names inside \begin{…} / \end{…}
            Rule(regex: re(#"\\(?:begin|end)\{([^}\n]*)\}"#),
                 group: 1, attributes: { [.foregroundColor: $0.environment] }),
            // Sectioning titles in semibold
            Rule(regex: re(#"\\(?:part|chapter|section|subsection|subsubsection|paragraph)\*?\{([^}\n]*)\}"#),
                 group: 1, attributes: { [.font: $0.bold, .foregroundColor: $0.heading] }),
            // Comments: % to end of line, unless escaped as \%
            Rule(regex: re(#"(?<!\\)%.*$"#, [.anchorsMatchLines]),
                 group: 0, attributes: { [.foregroundColor: $0.comment] }),
        ]
    }()

    /// Paragraph style applied to all text (line spacing).
    var paragraphStyle: NSParagraphStyle = .default

    /// Re-highlight the whole storage (on load and when the theme changes).
    func highlight(_ storage: NSTextStorage) {
        highlight(storage, in: NSRange(location: 0, length: storage.length))
    }

    /// Re-highlight after an edit of `edited` (in current coordinates): the paragraphs it touches,
    /// each extended to the blank lines around it. Every rule's match is confined to one such
    /// paragraph (math by its regex, the rest by being single-line), so this repaints exactly what
    /// a full pass would, at the cost of one paragraph instead of the whole document.
    func highlight(_ storage: NSTextStorage, around edited: NSRange) {
        highlight(storage, in: Self.paragraphs(around: edited, in: storage.string as NSString))
    }

    static func paragraphs(around edited: NSRange, in ns: NSString) -> NSRange {
        let n = ns.length
        // the same notion of "blank line" as the math regex: only spaces, tabs, CR, LF
        func isBlank(_ r: NSRange) -> Bool {
            (r.location..<NSMaxRange(r)).allSatisfy { [32, 9, 13, 10].contains(ns.character(at: $0)) }
        }
        let a = min(max(edited.location, 0), n)
        let b = min(max(NSMaxRange(edited), a), n)
        var start = ns.lineRange(for: NSRange(location: a, length: 0)).location
        var end = NSMaxRange(ns.lineRange(for: NSRange(location: b, length: 0)))
        while start > 0 {
            let prev = ns.lineRange(for: NSRange(location: start - 1, length: 0))
            if isBlank(prev) { break }
            start = prev.location
        }
        while end < n {
            let next = ns.lineRange(for: NSRange(location: end, length: 0))
            if isBlank(next) { break }
            end = NSMaxRange(next)
        }
        return NSRange(location: start, length: end - start)
    }

    private func highlight(_ storage: NSTextStorage, in range: NSRange) {
        guard range.length > 0 else { return }
        let string = storage.string
        storage.beginEditing()
        storage.setAttributes([.font: theme.font, .foregroundColor: theme.text, .paragraphStyle: paragraphStyle],
                              range: range)
        for rule in Self.rules {
            let attrs = rule.attributes(theme)
            rule.regex.enumerateMatches(in: string, range: range) { match, _, _ in
                guard let m = match else { return }
                let r = m.range(at: rule.group)
                if r.location != NSNotFound, r.length > 0 { storage.addAttributes(attrs, range: r) }
            }
        }
        storage.endEditing()
    }
}

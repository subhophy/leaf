import AppKit
import LeafTextKit
import SwiftUI

/// The languages the editor highlights: BibTeX for `.bib` files, LaTeX for the rest.
enum Syntax {
    case latex, bibtex
    init(_ file: URL?) { self = file?.pathExtension.lowercased() == "bib" ? .bibtex : .latex }
}

/// The editor's colours as its text holds them: one lasting object for each role, whose colour is
/// looked up in `palette` whenever it is drawn. So a change of theme only draws again what shows;
/// setting new colours on the text took 0.8 s in a paper of 10,000 lines.
final class SyntaxInks {
    private final class Shown: @unchecked Sendable {      // (drawing is the main thread's)
        var palette: EditorPalette
        init(_ palette: EditorPalette) { self.palette = palette }
    }
    private let shown: Shown
    private var made: [KeyPath<EditorPalette, NSColor>: NSColor] = [:]
    var palette: EditorPalette {
        get { shown.palette }
        set { shown.palette = newValue }
    }

    init(_ palette: EditorPalette) { shown = Shown(palette) }

    func ink(_ role: KeyPath<EditorPalette, NSColor>) -> NSColor {
        if let ink = made[role] { return ink }
        let ink = NSColor(name: nil) { [shown] _ in shown.palette[keyPath: role] }
        made[role] = ink
        return ink
    }
}

/// Regex-based syntax highlighter that paints attributes directly on an NSTextStorage.
/// Rules are applied in order; later rules win (so comments override everything).
final class SyntaxHighlighter {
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

        /// `color`: each role's.
        init(font choice: EditorFontChoice, size: CGFloat, color: (KeyPath<EditorPalette, NSColor>) -> NSColor) {
            font = choice.font(size: size)
            bold = choice.font(size: size, bold: true)
            text = color(\.text)
            command = color(\.command)
            environment = color(\.environment)
            math = color(\.math)
            brace = color(\.brace)
            comment = color(\.comment)
            heading = color(\.heading)
        }
    }

    var theme = Theme()
    var syntax = Syntax.latex

    private struct Rule {
        let regex: NSRegularExpression
        let group: Int
        let attributes: (Theme) -> [NSAttributedString.Key: Any]
    }

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Patterns are compile-time constants; a failure here is a programming error.
        try! NSRegularExpression(pattern: p, options: o)
    }

    // Shared by both languages (a .bib file's titles hold LaTeX too).

    /// Display and inline math: $$…$$, $…$, \[…\], \(…\). None of them may cross a blank line:
    /// TeX ends a paragraph there and refuses math that spans it ("Missing $ inserted"), which is
    /// also what lets `highlight(_:around:)` repaint one paragraph at a time.
    private static let math = Rule(regex: re(#"\$\$(?:(?!\n[ \t\r]*\n)[\s\S])*?\$\$|(?<!\\)\$(?:\\.|(?!\n[ \t\r]*\n)[^$\\])+?\$|\\\[(?:(?!\n[ \t\r]*\n)[\s\S])*?\\\]|\\\((?:(?!\n[ \t\r]*\n)[\s\S])*?\\\)"#),
                                   group: 0, attributes: { [.foregroundColor: $0.math] })
    /// Control sequences: \foo, \foo*, and control symbols like \\ or \{
    private static let command = Rule(regex: re(#"\\[A-Za-z@]+\*?|\\[^A-Za-z@\s]"#),
                                      group: 0, attributes: { [.foregroundColor: $0.command] })

    /// Compiled once and shared by every window's editor.
    private static let latex: [Rule] = [
        math,
        command,
        // Grouping characters
        Rule(regex: re(#"[{}\[\]]"#), group: 0, attributes: { [.foregroundColor: $0.brace] }),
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

    /// BibTeX, in the same roles: the entry type as a command, the citation key as a heading
    /// (what the text cites), field names as environments, and the LaTeX in the values as LaTeX.
    private static let bibtex: [Rule] = [
        math,
        // Delimiters: braces, quotes and the # that joins strings
        Rule(regex: re(##"[{}"#]"##), group: 0, attributes: { [.foregroundColor: $0.brace] }),
        command,
        // Field names: author = …
        Rule(regex: re(#"^[ \t]*([A-Za-z][\w:.+-]*)[ \t]*="#, [.anchorsMatchLines]),
             group: 1, attributes: { [.foregroundColor: $0.environment] }),
        // Entry types: @article, @book, @string, …
        Rule(regex: re(#"^[ \t]*(@[A-Za-z]+)"#, [.anchorsMatchLines]),
             group: 1, attributes: { [.font: $0.bold, .foregroundColor: $0.command] }),
        // Citation keys: @article{key,
        Rule(regex: re(#"^[ \t]*@[A-Za-z]+[ \t]*[{(][ \t]*([^,\s{}()]+)"#, [.anchorsMatchLines]),
             group: 1, attributes: { [.font: $0.bold, .foregroundColor: $0.heading] }),
        // Comments: % lines (biber's), and @comment
        Rule(regex: re(#"^[ \t]*(?:%|@comment\b).*$"#, [.anchorsMatchLines, .caseInsensitive]),
             group: 0, attributes: { [.foregroundColor: $0.comment] }),
    ]

    /// Paragraph style applied to all text (line spacing).
    var paragraphStyle: NSParagraphStyle = .default
    /// The editor aids drawn by the highlighter, in LaTeX files (display only): a little air after
    /// blank lines, and room above sectioning commands, which `NSAttributedString.Key.leafSection`
    /// marks for the view to draw a rule over.
    static let aids: EditorAids = [.paragraphSpacing, .sectionLines]
    var aids: EditorAids = []

    private static let blankLine = re(#"^[ \t]*\n"#, [.anchorsMatchLines])
    private static let sectionLine = re(#"^[ \t]*\\(?:part|chapter|section|subsection)\*?[\[{].*\n?"#, [.anchorsMatchLines])

    private var blankStyle: NSParagraphStyle { spaced(after: 0.4) }
    private var sectionStyle: NSParagraphStyle { spaced(before: 1) }
    private func spaced(before: CGFloat = 0, after: CGFloat = 0) -> NSParagraphStyle {
        let p = paragraphStyle.mutableCopy() as! NSMutableParagraphStyle
        p.paragraphSpacingBefore = before * theme.font.pointSize
        p.paragraphSpacing = after * theme.font.pointSize
        return p
    }

    /// Re-highlight the whole storage (on load and when the font changes): a few paragraphs at a
    /// time, from the start, so that each run of attributes goes in near the end of the list the
    /// text keeps them in (see `highlight(_:in:)`). Rule by rule over all of it, each went into
    /// the middle, and a 2 MB file took half a minute.
    func highlight(_ storage: LeafTextStorage) {
        let ns = storage.mutableString, n = ns.length
        storage.beginEditing()
        var start = 0
        while start < n {
            let end = NSMaxRange(Self.paragraphs(around: NSRange(location: min(start + 4096, n), length: 0), in: ns))
            highlight(storage, in: NSRange(location: start, length: end - start))
            start = end
        }
        storage.endEditing()
    }

    /// Set highlighted text in `theme`'s font instead of that of `old`: what is what in it stays, so nothing is read again.
    func refont(_ storage: LeafTextStorage, from old: Theme) {
        storage.mapAttributes { had in
            var a = had
            // (A character that the font lacks holds another, and the font it was given beside it.)
            let was = (a.removeValue(forKey: .givenFont) ?? had[.font]) as? NSFont
            a[.font] = was == old.bold ? theme.bold : theme.font
            let style = had[.paragraphStyle] as? NSParagraphStyle
            a[.paragraphStyle] = had[.leafSection] != nil ? sectionStyle : (style?.paragraphSpacing ?? 0) > 0 ? blankStyle : paragraphStyle
            return a
        }
    }

    /// Re-highlight after an edit of `edited` (in current coordinates): the paragraphs it touches,
    /// each extended to the blank lines around it. Every rule's match is confined to one such
    /// paragraph (math by its regex, the rest by being single-line), so this repaints exactly what
    /// a full pass would, at the cost of one paragraph instead of the whole document.
    func highlight(_ storage: LeafTextStorage, around edited: NSRange) {
        highlight(storage, in: Self.paragraphs(around: edited, in: storage.mutableString))
    }

    static func paragraphs(around edited: NSRange, in ns: NSString) -> NSRange {
        let n = ns.length
        // the same notion of "blank line" as the math regex: only spaces, tabs and CR between two LF
        func isBlank(_ r: NSRange) -> Bool {
            (r.location == 0 || ns.character(at: r.location - 1) == 10) && ns.character(at: NSMaxRange(r) - 1) == 10
                && (r.location..<NSMaxRange(r)).allSatisfy { [32, 9, 13, 10].contains(ns.character(at: $0)) }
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

    /// Highlight `range`, whole paragraphs: the rules read only those characters. They paint a
    /// copy of it, and only the stretches whose attributes differ from the text's are set: the text
    /// keeps its attributes as one list of runs for the whole file, and each change moves the
    /// runs after it, so repainting a paragraph whole cost in proportion to the rest of the file.
    private func highlight(_ storage: LeafTextStorage, in range: NSRange) {
        guard range.length > 0 else { return }
        let string = storage.mutableString.substring(with: range)
        let painted = NSMutableAttributedString(string: string, attributes: [
            .font: theme.font, .foregroundColor: theme.text, .paragraphStyle: paragraphStyle])
        func paint(_ regex: NSRegularExpression, _ group: Int, _ attrs: [NSAttributedString.Key: Any]) {
            regex.enumerateMatches(in: string, range: NSRange(location: 0, length: range.length)) { match, _, _ in
                guard let r = match?.range(at: group), r.location != NSNotFound, r.length > 0 else { return }
                painted.addAttributes(attrs, range: r)
            }
        }
        for rule in syntax == .bibtex ? Self.bibtex : Self.latex { paint(rule.regex, rule.group, rule.attributes(theme)) }
        if syntax == .latex {
            if aids.contains(.paragraphSpacing) { paint(Self.blankLine, 0, [.paragraphStyle: blankStyle]) }
            if aids.contains(.sectionLines) {
                paint(Self.sectionLine, 0, [.paragraphStyle: sectionStyle, .leafSection: true])
            }
        }
        storage.takeAttributes(of: painted, at: range.location)
    }
}

extension SyntaxHighlighter {
    /// `latex` as the editor paints it with `theme`, for SwiftUI (Settings' preview).
    static func painted(_ latex: String, theme: Theme) -> AttributedString {
        let storage = LeafTextStorage()
        storage.replaceCharacters(in: NSRange(), with: latex)
        let h = SyntaxHighlighter()
        h.theme = theme
        h.highlight(storage)
        var out = AttributedString()
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attrs, r, _ in
            var run = AttributedString(storage.attributedSubstring(from: r).string)
            if let f = attrs[.font] as? NSFont { run.font = Font(f as CTFont) }
            if let c = attrs[.foregroundColor] as? NSColor { run.foregroundColor = Color(nsColor: c) }
            out += run
        }
        return out
    }
}

extension NSAttributedString.Key {
    /// A sectioning command's line (see `EditorAids.sectionLines`).
    static let leafSection = NSAttributedString.Key("LeafSection")
    /// The font AppKit was given for a character it shows in another, as the font lacks it (`fixAttributes`).
    fileprivate static let givenFont = NSAttributedString.Key("NSOriginalFont")
}

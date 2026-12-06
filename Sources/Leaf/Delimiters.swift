import AppKit

/// The paired delimiters of a LaTeX file: ( ) [ ] { }, \{ \}, \[ \], \( \), \left … \right and
/// \begin{x} … \end{x}. Each kind pairs only with its own kind, innermost first, so an interval
/// such as [0, 1) or a stray bracket leaves the other kinds' pairs intact. Comments hold none,
/// and an escaped character (\% \\ \{) is never a plain one.
///
/// The same reading gives the file's environments, which the editor's guides, folds and
/// completion take from here.
struct Delimiters {
    /// One delimiter (all its characters, e.g. `\left(` or `\end{proof}`) and its partner.
    struct Mark: Equatable { let range, partner: NSRange }
    /// Every delimiter that has a partner, in order.
    private let marks: [Mark]

    /// An environment: its `\begin{name}`, its `\end{name}` (nil while it has none), and how
    /// many environments other than `document` it sits inside.
    struct Environment: Equatable {
        let name: String
        let begin: NSRange
        let end: NSRange?
        let depth: Int
    }
    /// Every environment, in order of its `\begin`.
    let environments: [Environment]

    private static func code(_ s: Unicode.Scalar) -> UInt16 { UInt16(s.value) }
    /// Each bracket character, and the opening one of its pair.
    private static let pairs: [UInt16: UInt16] = {
        let p: [Unicode.Scalar: Unicode.Scalar] = ["(": "(", ")": "(", "[": "[", "]": "[", "{": "{", "}": "{"]
        return Dictionary(uniqueKeysWithValues: p.map { (code($0.key), code($0.value)) })
    }()

    init(_ text: NSString) {
        let u = Array((text as String).utf16), n = u.count
        let backslash = TeXChar.backslash, newline = TeXChar.newline, isLetter = TeXChar.isLetter
        func string(_ from: Int, _ to: Int) -> String { String(utf16CodeUnits: Array(u[from..<to]), count: to - from) }

        var i = 0, open: [String: [NSRange]] = [:], found: [Mark] = []
        func add(_ kind: String, opening: Bool, _ start: Int) {
            let r = NSRange(location: start, length: i - start)
            if opening { open[kind, default: []].append(r) }
            else if let o = open[kind]?.popLast() { found += [Mark(range: o, partner: r), Mark(range: r, partner: o)] }
        }
        // The environments begun, as (name, \begin, depth), and which of them are still open.
        var begun: [(name: String, begin: NSRange, depth: Int)] = [], ends: [Int: NSRange] = [:], unclosed: [Int] = []
        func environment(_ name: String, opening: Bool, _ start: Int) {
            let r = NSRange(location: start, length: i - start)
            if opening {
                unclosed.append(begun.count)
                begun.append((name, r, unclosed.dropLast().filter { begun[$0].name != "document" }.count))
            } else if let k = unclosed.lastIndex(where: { begun[$0].name == name }) {
                ends[unclosed.remove(at: k)] = r
            }
        }
        /// A bracket character's kind (its opening character after `prefix`), nil for any other.
        func bracket(_ c: UInt16, _ prefix: String = "") -> (kind: String, opening: Bool)? {
            guard let o = Self.pairs[c], let scalar = Unicode.Scalar(o) else { return nil }
            return (kind: prefix + String(scalar), opening: o == c)
        }

        while i < n {
            let start = i, c = u[i]
            i += 1
            if c == TeXChar.percent {                              // a comment, to the end of the line
                while i < n, u[i] != newline { i += 1 }
            } else if let b = bracket(c) {
                add(b.kind, opening: b.opening, start)
            } else if c == backslash, i < n, !isLetter(u[i]) {     // a control symbol: \{ \[ \( … or \% \\
                i += 1
                if let b = bracket(u[i - 1], "\\") { add(b.kind, opening: b.opening, start) }
            } else if c == backslash, i < n {                      // a command
                while i < n, isLetter(u[i]) { i += 1 }
                let name = string(start + 1, i)
                if name == "begin" || name == "end", i < n, u[i] == TeXChar.openBrace {   // \begin{x}, paired by x
                    var j = i + 1
                    while j < n, u[j] != TeXChar.closeBrace, u[j] != newline { j += 1 }
                    guard j < n, u[j] == TeXChar.closeBrace else { continue }
                    let env = string(i + 1, j)
                    i = j + 1
                    add("begin " + env, opening: name == "begin", start)
                    environment(env, opening: name == "begin", start)
                } else if name == "left" || name == "right" {     // \left( … \right], whatever the delimiters
                    while i < n, u[i] == TeXChar.space { i += 1 }
                    guard i < n else { continue }
                    i += 1
                    if u[i - 1] == backslash, i < n {              // \left\{ or \left\langle
                        if isLetter(u[i]) { while i < n, isLetter(u[i]) { i += 1 } } else { i += 1 }
                    }
                    add("\\left", opening: name == "left", start)
                }
            }
        }
        marks = found.sorted { $0.range.location < $1.range.location }
        environments = begun.indices.map { Environment(name: begun[$0].name, begin: begun[$0].begin, end: ends[$0], depth: begun[$0].depth) }
    }

    /// The innermost environment open at `location`: begun before it, and not ended before it.
    func environment(openAt location: Int) -> Environment? {
        environments.last { NSMaxRange($0.begin) <= location && ($0.end.map { NSMaxRange($0) > location } ?? true) }
    }

    /// The delimiter the caret touches (just after it, inside it, or just before it), with its
    /// partner. Where two touch, the one before the caret wins: the one just typed or passed.
    func mark(at caret: Int) -> Mark? {
        var lo = 0, hi = marks.count            // lo: the first mark that starts after the caret
        while lo < hi { let mid = (lo + hi) / 2; if marks[mid].range.location <= caret { lo = mid + 1 } else { hi = mid } }
        return [lo - 2, lo - 1].lazy.filter { $0 >= 0 }.map { self.marks[$0] }
            .first { caret <= NSMaxRange($0.range) }
    }
}

extension LeafTextView {
    /// Show the pair the caret touches (see `Delimiters.mark(at:)`), if any, in place of the
    /// one shown: only while nothing is selected, and only when it changed.
    func showMatch() {
        let selection = selectedRange()
        var mark: Delimiters.Mark?
        if matchColor != nil, selection.length == 0 {
            mark = structure().mark(at: selection.location)
        }
        guard mark != shownMatch else { return }
        for r in [shownMatch, mark].compactMap({ $0 }).flatMap({ [$0.range, $0.partner] }) {
            matchBoxes(r).forEach { setNeedsDisplay($0.insetBy(dx: -1, dy: -1)) }
        }
        shownMatch = mark
    }

    /// Behind the text: a soft box around both delimiters of the pair shown.
    func drawMatch(in rect: NSRect) {
        guard let color = matchColor, let m = shownMatch else { return }
        color.setFill()
        for box in matchBoxes(m.range) + matchBoxes(m.partner) where box.intersects(rect) {
            NSBezierPath(roundedRect: box, xRadius: 2.5, yRadius: 2.5).fill()
        }
    }

    /// The boxes around a delimiter's characters, one per row it covers: as wide as its glyphs
    /// and as tall as the font (not the row, which may hold space above a paragraph).
    private func matchBoxes(_ chars: NSRange) -> [NSRect] {
        guard let font, NSMaxRange(chars) <= (string as NSString).length, !folds.hides(chars.location) else { return [] }
        return rowRects(chars).map {
            NSRect(x: $0.rect.minX - 1, y: ($0.baseline - font.ascender).rounded(.down) - 1,
                   width: $0.rect.width + 2, height: (font.ascender - font.descender).rounded(.up) + 2)
        }
    }
}

import AppKit

/// The paired delimiters of a LaTeX file: ( ) [ ] { }, \{ \}, \[ \], \( \), \left … \right and
/// \begin{x} … \end{x}. Each kind pairs only with its own kind, innermost first, so an interval
/// such as [0, 1) or a stray bracket leaves the other kinds' pairs intact. Comments hold none,
/// and an escaped character (\% \\ \{) is never a plain one.
struct Delimiters {
    /// One delimiter (all its characters, e.g. `\left(` or `\end{proof}`) and its partner.
    struct Mark: Equatable { let range, partner: NSRange }
    /// Every delimiter that has a partner, in order.
    private let marks: [Mark]

    private static func code(_ s: Unicode.Scalar) -> UInt16 { UInt16(s.value) }
    /// Each bracket character, and the opening one of its pair.
    private static let pairs: [UInt16: UInt16] = {
        let p: [Unicode.Scalar: Unicode.Scalar] = ["(": "(", ")": "(", "[": "[", "]": "[", "{": "{", "}": "{"]
        return Dictionary(uniqueKeysWithValues: p.map { (code($0.key), code($0.value)) })
    }()

    init(_ text: NSString) {
        let u = Array((text as String).utf16), n = u.count
        let backslash = Self.code("\\"), percent = Self.code("%"), newline = Self.code("\n")
        func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 64 }   // A–Z a–z @
        func string(_ from: Int, _ to: Int) -> String { String(utf16CodeUnits: Array(u[from..<to]), count: to - from) }

        var i = 0, open: [String: [NSRange]] = [:], found: [Mark] = []
        func add(_ kind: String, opening: Bool, _ start: Int) {
            let r = NSRange(location: start, length: i - start)
            if opening { open[kind, default: []].append(r) }
            else if let o = open[kind]?.popLast() { found += [Mark(range: o, partner: r), Mark(range: r, partner: o)] }
        }
        /// A bracket character's kind (its opening character after `prefix`), nil for any other.
        func bracket(_ c: UInt16, _ prefix: String = "") -> (kind: String, opening: Bool)? {
            guard let o = Self.pairs[c], let scalar = Unicode.Scalar(o) else { return nil }
            return (kind: prefix + String(scalar), opening: o == c)
        }

        while i < n {
            let start = i, c = u[i]
            i += 1
            if c == percent {                                      // a comment, to the end of the line
                while i < n, u[i] != newline { i += 1 }
            } else if let b = bracket(c) {
                add(b.kind, opening: b.opening, start)
            } else if c == backslash, i < n, !isLetter(u[i]) {     // a control symbol: \{ \[ \( … or \% \\
                i += 1
                if let b = bracket(u[i - 1], "\\") { add(b.kind, opening: b.opening, start) }
            } else if c == backslash, i < n {                      // a command
                while i < n, isLetter(u[i]) { i += 1 }
                let name = string(start + 1, i)
                if name == "begin" || name == "end", i < n, u[i] == Self.code("{") {   // \begin{x}, paired by x
                    var j = i + 1
                    while j < n, u[j] != Self.code("}"), u[j] != newline { j += 1 }
                    guard j < n, u[j] == Self.code("}") else { continue }
                    let env = string(i + 1, j)
                    i = j + 1
                    add("begin " + env, opening: name == "begin", start)
                } else if name == "left" || name == "right" {     // \left( … \right], whatever the delimiters
                    while i < n, u[i] == Self.code(" ") { i += 1 }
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
            if delimiters == nil { delimiters = Delimiters(string as NSString) }
            mark = delimiters?.mark(at: selection.location)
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
        guard let lm = layoutManager, let tc = textContainer, let font,
              NSMaxRange(chars) <= (string as NSString).length, !folds.hides(chars.location) else { return [] }
        let o = textContainerOrigin
        var boxes: [NSRect] = []
        let glyphs = lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
        lm.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                   in: tc) { r, _ in
            let g = lm.glyphIndex(for: NSPoint(x: r.minX + 1, y: r.midY), in: tc)
            let baseline = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + o.y + lm.location(forGlyphAt: g).y
            boxes.append(NSRect(x: r.minX + o.x - 1, y: (baseline - font.ascender).rounded(.down) - 1,
                                width: r.width + 2, height: (font.ascender - font.descender).rounded(.up) + 2))
        }
        return boxes
    }
}

import AppKit

/// What the editor knows of a LaTeX file's structure, read in one pass: its paired delimiters,
/// its environments and its sectioning headings.
///
/// Delimiters: ( ) [ ] { }, \{ \}, \[ \], \( \), \left … \right and \begin{x} … \end{x}. Each kind
/// pairs only with its own kind, innermost first, so an interval such as [0, 1) or a stray
/// bracket leaves the other kinds' pairs intact. Comments hold none, and an escaped character
/// (\% \\ \{) is never a plain one. The editor's bracket marks, guides, folds and completion all
/// take their reading from here.
struct TeXStructure: Sendable {
    /// One delimiter (all its characters, e.g. `\left(` or `\end{proof}`) and its partner.
    struct Mark: Equatable, Sendable { let range, partner: NSRange }
    /// Every delimiter that has a partner, in order.
    private let marks: [Mark]

    /// An environment: its `\begin{name}`, its `\end{name}` (nil while it has none), and how
    /// many environments other than `document` it sits inside.
    struct Environment: Equatable, Sendable {
        let name: String
        let begin: NSRange
        let end: NSRange?
        let depth: Int
    }
    /// Every environment, in order of its `\begin`.
    let environments: [Environment]

    /// A line that starts (after any indent) with a sectioning command, `\part` (rank 1) to
    /// `\subsubsection` (rank 5), or with `\end{document}` (rank 0, where the last section ends).
    struct Heading: Sendable { let line: NSRange, rank: Int }
    /// Every heading, in order.
    let headings: [Heading]

    /// The kind of an opening or closing bracket character (`(` `[` `{` and their partners), if it is one.
    private static func bracket(_ c: UInt16) -> (kind: Int, opening: Bool)? {
        switch c {
        case 40: (0, true)
        case 41: (0, false)
        case TeXChar.openBracket: (1, true)
        case TeXChar.closeBracket: (1, false)
        case TeXChar.openBrace: (2, true)
        case TeXChar.closeBrace: (2, false)
        default: nil
        }
    }
    /// Kinds 0–2 are the plain brackets, 3–5 the escaped ones (\( \[ \{), 6 is \left … \right,
    /// and each environment's name gets a kind of its own from 7 on.
    private static let escaped = 3, leftRight = 6, firstEnvironment = 7
    /// The sectioning commands, by rank from 1.
    private static let ranks: [StaticString] = ["part", "chapter", "section", "subsection", "subsubsection"]

    init(_ text: NSString) { self.init(utf16: text.utf16Units) }

    /// One pass over the text (UTF-16), in time proportional to its length: no strings are made
    /// but the environments' names, and the delimiters are found in order, so nothing is sorted.
    init(utf16 u: [UInt16]) {
        let n = u.count
        let backslash = TeXChar.backslash, newline = TeXChar.newline, isLetter = TeXChar.isLetter
        /// Whether `u[from..<to]` spells `word` (ASCII).
        func spells(_ word: StaticString, _ from: Int, _ to: Int) -> Bool {
            guard to - from == word.utf8CodeUnitCount else { return false }
            let w = word.utf8Start
            for k in 0..<(to - from) where u[from + k] != UInt16(w[k]) { return false }
            return true
        }

        // Every delimiter met, in order, with its partner's index once it has one; and for each
        // kind, the delimiters still open.
        var tokens: [NSRange] = [], partners: [Int] = []
        var open = [[Int]](repeating: [], count: Self.firstEnvironment), kinds: [String: Int] = [:]
        var i = 0
        func add(_ kind: Int, opening: Bool, _ start: Int) {
            let t = tokens.count
            tokens.append(NSRange(location: start, length: i - start))
            partners.append(-1)
            if opening { open[kind].append(t) }
            else if let o = open[kind].popLast() { partners[o] = t; partners[t] = o }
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

        var found: [Heading] = []
        /// Whether only spaces and tabs come before `start` on its line.
        func startsLine(_ start: Int) -> Bool {
            var k = start - 1
            while k >= 0, u[k] == TeXChar.space || u[k] == TeXChar.tab { k -= 1 }
            return k < 0 || u[k] == newline
        }
        func heading(_ rank: Int, _ start: Int) {
            var a = start, b = start
            while a > 0, u[a - 1] != newline { a -= 1 }
            while b < n, u[b] != newline { b += 1 }
            found.append(Heading(line: NSRange(location: a, length: min(b + 1, n) - a), rank: rank))
        }

        while i < n {
            let start = i, c = u[i]
            i += 1
            if c == TeXChar.percent {                              // a comment, to the end of the line
                while i < n, u[i] != newline { i += 1 }
            } else if let b = Self.bracket(c) {
                add(b.kind, opening: b.opening, start)
            } else if c == backslash, i < n, !isLetter(u[i]) {     // a control symbol: \{ \[ \( … or \% \\
                i += 1
                if let b = Self.bracket(u[i - 1]) { add(Self.escaped + b.kind, opening: b.opening, start) }
            } else if c == backslash, i < n {                      // a command
                while i < n, isLetter(u[i]) { i += 1 }
                if let rank = Self.ranks.firstIndex(where: { spells($0, start + 1, i) }), startsLine(start) {
                    let k = i < n && u[i] == TeXChar.star ? i + 1 : i
                    if k < n, u[k] == TeXChar.openBrace || u[k] == TeXChar.openBracket { heading(rank + 1, start) }
                }
                let begin = spells("begin", start + 1, i)
                if begin || spells("end", start + 1, i), i < n, u[i] == TeXChar.openBrace {   // \begin{x}, paired by x
                    var j = i + 1
                    while j < n, u[j] != TeXChar.closeBrace, u[j] != newline { j += 1 }
                    guard j < n, u[j] == TeXChar.closeBrace else { continue }
                    let env = String(utf16CodeUnits: Array(u[(i + 1)..<j]), count: j - i - 1)
                    i = j + 1
                    let kind = kinds[env] ?? open.count
                    if kind == open.count { kinds[env] = kind; open.append([]) }
                    add(kind, opening: begin, start)
                    environment(env, opening: begin, start)
                    if !begin, env == "document", startsLine(start) { heading(0, start) }
                } else if spells("left", start + 1, i) || spells("right", start + 1, i) {   // \left( … \right], whatever the delimiters
                    let left = u[start + 1] == 108          // l
                    while i < n, u[i] == TeXChar.space { i += 1 }
                    guard i < n else { continue }
                    i += 1
                    if u[i - 1] == backslash, i < n {              // \left\{ or \left\langle
                        if isLetter(u[i]) { while i < n, isLetter(u[i]) { i += 1 } } else { i += 1 }
                    }
                    add(Self.leftRight, opening: left, start)
                }
            }
        }
        headings = found
        marks = tokens.indices.compactMap { t in partners[t] < 0 ? nil : Mark(range: tokens[t], partner: tokens[partners[t]]) }
        environments = begun.indices.map { Environment(name: begun[$0].name, begin: begun[$0].begin, end: ends[$0], depth: begun[$0].depth) }
    }

    private init(marks: [Mark], environments: [Environment], headings: [Heading]) {
        self.marks = marks
        self.environments = environments
        self.headings = headings
    }

    /// The structure as it stands after an edit (`edited`, the new text's range; `delta`, the
    /// change in length) until the text is read again: environments and headings where the edit
    /// moved them, and no delimiter pairs, which are shown only as read.
    func moved(by edited: NSRange, delta: Int) -> TeXStructure {
        let oldEnd = NSMaxRange(edited) - delta
        func map(_ x: Int) -> Int { x <= edited.location ? x : (x >= oldEnd ? x + delta : NSMaxRange(edited)) }
        func map(_ r: NSRange) -> NSRange {
            let a = map(r.location)
            return NSRange(location: a, length: max(map(NSMaxRange(r)) - a, 0))
        }
        return TeXStructure(marks: [],
                            environments: environments.map { Environment(name: $0.name, begin: map($0.begin), end: $0.end.map(map), depth: $0.depth) },
                            headings: headings.map { Heading(line: map($0.line), rank: $0.rank) })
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
    /// Show the pair the caret touches (see `TeXStructure.mark(at:)`), if any, in place of the
    /// one shown: only while nothing is selected, and only when it changed.
    func showMatch() {
        let selection = selectedRange()
        var mark: TeXStructure.Mark?
        if matchColor != nil, selection.length == 0 {
            mark = structure().mark(at: selection.location)
        }
        guard mark != shownMatch else { return }
        for r in [shownMatch, mark].compactMap({ $0 }).flatMap({ [$0.range, $0.partner] }) {
            matchBoxes(r, in: visibleRect).forEach { setNeedsDisplay($0.insetBy(dx: -1, dy: -1)) }
        }
        shownMatch = mark
    }

    /// Behind the text: a soft box around both delimiters of the pair shown, in the selection's
    /// colour with a hairline in the caret's, so it reads as a match rather than a selection.
    func drawMatch(in rect: NSRect) {
        guard let color = matchColor, let m = shownMatch else { return }
        color.setFill()
        insertionPointColor.withAlphaComponent(0.6).setStroke()
        for box in matchBoxes(m.range, in: rect) + matchBoxes(m.partner, in: rect) where box.intersects(rect) {
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 2.5, yRadius: 2.5)
            path.lineWidth = 1
            path.fill()
            path.stroke()
        }
    }

    /// The boxes around a delimiter's characters, one per row it covers, among the rows `area`
    /// shows: as wide as its glyphs and as tall as the font (not the row, which may hold space
    /// above a paragraph). Only rows among those shown are measured (see `rowRects`).
    private func matchBoxes(_ chars: NSRange, in area: NSRect) -> [NSRect] {
        guard let font, NSMaxRange(chars) <= nsString.length, !folds.hides(chars.location),
              let shown = shownCharacters(in: area), let part = chars.clipped(to: shown) else { return [] }
        return rowRects(part).map {
            NSRect(x: $0.rect.minX - 1, y: ($0.baseline - font.ascender).rounded(.down) - 1,
                   width: $0.rect.width + 2, height: (font.ascender - font.descender).rounded(.up) + 2)
        }
    }
}

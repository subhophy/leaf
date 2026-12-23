import Foundation

/// What TeX says of a box it couldn't fill well: a line or display wider than its column, a line
/// or page stretched too far to fill it.
struct Box: Hashable, Sendable {
    /// Too much in it (else too little).
    let over: Bool
    /// A line or a display (else a page).
    let horizontal: Bool
    /// How far it sticks out, in points; for one stretched too far, its badness.
    let amount: Double
    /// Whether it is a line of a paragraph, not a display or a table's row.
    var inParagraph = false
    /// How many lines of source its paragraph has before and after the issue's.
    var above = 0, rows = 0
    /// The line as typeset, in the log's notation; it ends at the last thing that TeX put on it.
    var text = ""
    /// For a page, its number.
    var page: Int?
}

/// A box issue beside the source it comes from: which thing there sticks out of the line, or
/// kept TeX from filling it.
struct BoxScene {
    enum Subject {
        /// `\\` or `\newline` with nothing after it in its paragraph.
        case emptyLine
        /// Pictures or minipages meant to stand beside each other, which don't fit on one line.
        case sideBySide
        case picture, table, display
        /// The word, formula or code at the end of the line (for a loose line, the one after it,
        /// which TeX couldn't break to fill it).
        case piece(Piece)
        /// Narrow text: a table's fixed-width column or a minipage.
        case narrow
        case page
        /// A paragraph, without knowing where in it.
        case text
    }

    /// Something TeX sets in a paragraph without breaking it, or breaking it only at hyphens.
    struct Piece {
        enum Kind { case word, math, code }
        var kind: Kind
        var range: NSRange
        /// Its letters and digits, to find it by in the log.
        var key = ""
    }

    struct Environment {
        let name: String
        let begin, end: NSRange
        var range: NSRange { NSUnionRange(begin, end) }
        var inside: NSRange { NSRange(location: NSMaxRange(begin), length: end.location - NSMaxRange(begin)) }
    }

    let box: Box
    /// The source around the issue, whose line is `number` in it.
    let text: NSString
    let index: LineIndex
    let number: Int
    /// The paragraph, or the line of the issue.
    let place: NSRange
    let atoms: [TeXAtom]
    /// Those that end after the issue's paragraph begins, innermost first.
    let environments: [Environment]
    private(set) var subject = Subject.text
    /// The characters it is about.
    private(set) var range: NSRange

    init?(_ issue: CompileIssue, lines: [String], number: Int) {
        guard let box = issue.box, lines.indices.contains(number - 1) else { return nil }
        // The lines around it, from a paragraph's start, so that math is read as math.
        var first = max(0, number - 1 - IssueLine.reach)
        while first > 0, first < number - 1, !lines[first].allSatisfy(\.isWhitespace) { first += 1 }
        let last = min(lines.count - 1, number - 1 + max(box.rows, IssueLine.reach))
        self.box = box
        self.number = number - first
        text = lines[first...last].joined(separator: "\n") as NSString
        index = LineIndex(text)
        let start = index.range(ofLine: max(1, self.number - box.above))!, end = index.range(ofLine: min(self.number + box.rows, index.count))!
        place = NSUnionRange(start, end)
        range = index.range(ofLine: self.number)!
        atoms = TeXAtom.read(text as String)
        environments = Self.environments(in: atoms, around: place)
        find()
    }

    // MARK: Finding it

    static let displays: Set<String> = TeXAtom.mathEnvironments.subtracting(["math"]).union(["[", "$$"])
    static let tables: Set<String> = ["tabular", "tabular*", "tabularx", "tabulary", "longtable", "array"]
    static let picture = try! NSRegularExpression(pattern: #"\\includegraphics\*?\s*(\[[^\]]*\])?\s*\{[^{}]*\}"#)

    func environment(_ names: Set<String>) -> Environment? {
        environments.first { names.contains($0.name.hasSuffix("*") && !names.contains($0.name) ? String($0.name.dropLast()) : $0.name) }
    }

    private mutating func find() {
        guard box.horizontal else {
            if let shown = pictures(in: environment(["figure"])?.range ?? place).first { (subject, range) = (.picture, shown) } else { subject = .page }
            return
        }
        let typeset = Typeset(box.text)
        if !box.inParagraph, let display = environment(Self.displays) { (subject, range) = (.display, widestRow(of: display)); return }
        if typeset.isEmpty {
            if !box.over {
                if let broken = emptyLine { (subject, range) = (.emptyLine, broken) }
                else if let row = sideBySide { (subject, range) = (.sideBySide, row) }
            } else if let shown = pictures(in: place).first {
                (subject, range) = (.picture, shown)
            } else if let table = environment(Self.tables) {
                (subject, range) = (.table, table.begin)
            }
            return
        }
        if !box.over, environment(Self.tables.union(["minipage"])) != nil { subject = .narrow }
        else if !box.inParagraph, let table = environment(Self.tables) { (subject, range) = (.table, table.begin); return }
        if case .narrow = subject { range = piece(at: typeset, itself: true)?.range ?? range; return }
        if let piece = piece(at: typeset, itself: box.over) {
            range = piece.range
            subject = .piece(piece)
        }
    }

    /// The environments, displays included, that touch `place`, innermost first.
    private static func environments(in atoms: [TeXAtom], around place: NSRange) -> [Environment] {
        var open: [(String, NSRange)] = [], found: [Environment] = []
        func walk(_ list: [TeXAtom]) {
            for a in list {
                if a.isGroup { walk(a.children); continue }
                let dollars = a.kind == .char(TeXChar.dollar) && a.range.length == 2
                guard let name = dollars ? "$$" : a.command else { continue }
                if name.hasPrefix("begin:") || name == "[" || (dollars && open.last?.0 != "$$") {
                    open.append((name.hasPrefix("begin:") ? String(name.dropFirst(6)) : name, a.range))
                } else if name.hasPrefix("end:") || name == "]" || dollars {
                    let closed = name.hasPrefix("end:") ? String(name.dropFirst(4)) : name == "]" ? "[" : name
                    guard let k = open.lastIndex(where: { $0.0 == closed }) else { continue }
                    let e = Environment(name: closed, begin: open[k].1, end: a.range)
                    open.removeSubrange(k...)
                    if NSMaxRange(e.range) > place.location, e.begin.location < NSMaxRange(place) { found.append(e) }
                }
            }
        }
        walk(atoms)
        return found
    }

    func pictures(in range: NSRange) -> [NSRange] {
        Self.picture.matches(in: TeXChar.uncommented(text as String), range: range).map(\.range)
    }

    /// Two of them with only a line's end between, which TeX reads as a space.
    static let neighbours = try! NSRegularExpression(
        pattern: #"(?:\\includegraphics\*?(?:\[[^\]]*\])?\{[^{}]*\}|\\end\{(?:minipage|subfigure)\})([ \t]*)(?=\n[ \t]*\\(?:includegraphics|begin\{(?:minipage|subfigure)\}))"#)
    private var sideBySide: NSRange? { Self.neighbours.firstMatch(in: text as String, range: place)?.range }

    /// The `\\` that ends the paragraph, or comes before something that ends it.
    private static let endingBreak = try! NSRegularExpression(
        pattern: #"[ \t]*(?:\\\\\*?|\\newline(?![A-Za-z]))\s*(\[[^\]]*\])?(?=\s*?(?:\n[ \t]*\n|\\(?:end|par|begin|\[|section|subsection|item)|\\\\|$(?![\s\S])))"#)
    private var emptyLine: NSRange? {
        let upTo = NSRange(location: 0, length: min(NSMaxRange(place) + 1, text.length))
        return Self.endingBreak.matches(in: TeXChar.uncommented(text as String), range: NSRange(location: 0, length: text.length))
            .map(\.range).first { $0.location >= place.location && $0.location < NSMaxRange(upTo) }
    }

    // MARK: The end of the line

    /// Stands for a formula among the letters and digits of a line.
    private static let formula: UInt16 = 1

    /// A line of the log's box: the letters and digits on it, with `formula` for each formula.
    private struct Typeset {
        var key: [UInt16] = []
        var isEmpty: Bool { key.isEmpty }

        private static let font = try! NSRegularExpression(pattern: #"\\[A-Za-z0-9]+/[^ /]*/[^ /]*/[^ /]*/[0-9.]+ ?"#)
        private static let mathFont = try! NSRegularExpression(pattern: #"\\(?:OML|OMS|OMX|U)/"#)
        /// What the OT1 and T1 fonts' ligatures print as.
        private static let ligatures = ["^^K": "ff", "^^L": "fi", "^^M": "fl", "^^N": "ffi", "^^O": "ffl",
                                        "^^[": "ff", "^^\\": "fi", "^^]": "fl", "^^^": "ffi", "^^_": "ffl"]

        init(_ log: String) {
            func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }
            let parts = log.components(separatedBy: "$")
            // A line can begin inside a formula broken across lines.
            var math = parts.count > 1 && Self.mathFont.firstMatch(in: parts[0], range: whole(parts[0])) != nil
            for part in parts {
                defer { math.toggle() }
                if math { if part.contains(where: { !"[] ".contains($0) }) { key.append(BoxScene.formula) }; continue }
                var s = Self.font.stringByReplacingMatches(in: part, range: whole(part), withTemplate: "")
                if s.contains("^^") { for (code, letters) in Self.ligatures { s = s.replacingOccurrences(of: code, with: letters) } }
                key += s.utf16.filter(BoxScene.isKey)
            }
        }
    }

    private static func isKey(_ c: UInt16) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
    private static func key(_ s: String) -> String { String(decoding: s.utf16.filter(isKey), as: UTF16.self) }

    /// The piece at the end of the line `typeset`: where the paragraph's letters and digits agree
    /// with the most of the line's, counted back from its end. (Macros and citations print what
    /// the source doesn't have, so all of the line rarely agrees.)
    /// `itself`: that piece, not the one after it.
    private func piece(at typeset: Typeset, itself: Bool) -> Piece? {
        let pieces = pieces(in: place), line = typeset.key
        let all = pieces.enumerated().flatMap { k, p in (p.kind == .math ? [Self.formula] : Array(p.key.utf16)).map { (c: $0, piece: k) } }
        var best = (length: 0, end: 0)
        for end in all.indices {
            var n = 0
            while n < line.count, n <= end, all[end - n].c == line[line.count - 1 - n] { n += 1 }
            if n > best.length { best = (n, end) }
        }
        guard best.length >= min(6, line.count) else { return nil }
        let last = all[best.end].piece, broken = best.end + 1 < all.count && all[best.end + 1].piece == last
        if itself || broken { return pieces[last] }
        return last + 1 < pieces.count ? pieces[last + 1] : nil
    }

    /// Commands that set their argument as code.
    private static let code: Set<String> = ["texttt", "url", "path", "nolinkurl", "lstinline"]

    /// The words, formulas and code of the paragraph in `place`, in order. Citations, references
    /// and the like are left out: what they print isn't in the source.
    private func pieces(in place: NSRange) -> [Piece] {
        var out: [Piece] = [], word: Piece?, math: Int?, display = 0
        func finish() { if let w = word, !w.key.isEmpty { out.append(w) }; word = nil }
        func add(_ range: NSRange, key: String) {
            word = Piece(kind: .word, range: word.map { NSUnionRange($0.range, range) } ?? range, key: (word?.key ?? "") + key)
        }
        func walk(_ list: [TeXAtom]) {
            var k = 0
            while k < list.count {
                let a = list[k]
                k += 1
                guard a.isGroup || NSIntersectionRange(a.range, place).length > 0 else { continue }
                if display == 0, a.kind == .char(TeXChar.dollar) && a.range.length == 1 || a.command == "(" || a.command == ")" {
                    if let from = math {
                        out.append(Piece(kind: .math, range: NSRange(location: from, length: NSMaxRange(a.range) - from)))
                        math = nil
                    } else { finish(); math = a.range.location }
                    continue
                }
                if a.math { finish(); continue }
                switch a.kind {
                case .group(let children): walk(children)
                case .char(let c) where TeXChar.isBlank(c) || c == 126 || c == 38: finish()        // ~ &
                case .char(let c): add(a.range, key: Self.isKey(c) ? String(decoding: [c], as: UTF16.self) : "")
                case .command("verb"), .command("verb*"):
                    finish()
                    guard k < list.count, let end = list[(k + 1)...].firstIndex(where: { $0.kind == list[k].kind }) else { continue }
                    let r = NSUnionRange(a.range, list[end].range)
                    out.append(Piece(kind: .code, range: r, key: Self.key(String(text.substring(with: r).dropFirst(5)))))
                    k = end + 1
                case .command(let name) where Self.code.contains(name):
                    finish()
                    guard k < list.count, list[k].isGroup else { continue }
                    out.append(Piece(kind: .code, range: NSUnionRange(a.range, list[k].range), key: Self.key(text.substring(with: list[k].inner))))
                    k += 1
                case .command(let name) where TeXChar.isLetter(name.utf16.first ?? 0):
                    // Its argument is text it prints, unless it names something.
                    if name.hasPrefix("begin:") || name.hasPrefix("end:") || name == "newline" || name == "par" { finish() }
                    if name.contains("cite") || name.hasSuffix("ref") || ["label", "index", "vspace", "hspace", "input", "footnote"].contains(name) {
                        while k < list.count, list[k].isGroup { k += 1 }
                    }
                case .command(let name): if [" ", "\\", ",", "/", ";", ":"].contains(name) { finish() } else { add(a.range, key: "") }
                case .opaque: finish()
                }
            }
        }
        walk(atoms)
        finish()
        return out
    }

    // MARK: Displays

    /// The rows of an environment, and in each the atoms at its own level: not those inside
    /// braces or environments within it. A row's range leaves out blanks around it.
    func rows(of e: Environment) -> [[TeXAtom]] {
        var rows: [[TeXAtom]] = [[]], depth = 0
        func walk(_ list: [TeXAtom]) {
            for a in list where NSLocationInRange(a.range.location, e.inside) || a.isGroup && NSIntersectionRange(a.range, e.inside).length > 0 {
                if a.range.location < e.inside.location { walk(a.children); continue }      // the group `e` is in
                if a.command?.hasPrefix("begin:") == true { depth += 1 }
                if a.command?.hasPrefix("end:") == true { depth -= 1 }
                if depth == 0, a.command == "\\" { rows.append([]) } else { rows[rows.count - 1].append(a) }
            }
        }
        walk(atoms)
        return rows.filter { !$0.isEmpty }
    }

    /// TeX says which display is too wide but not which of its rows: the one with the most in it.
    private func widestRow(of e: Environment) -> NSRange {
        let row = rows(of: e).max { TeXAtom.width($0) < TeXAtom.width($1) }
        return row.map { NSUnionRange($0[0].range, $0.last!.range) } ?? e.range
    }

    // MARK: Saying it

    /// The issue, pinned to what it is about and named for it.
    static func located(_ issue: CompileIssue, lines: [String]) -> CompileIssue {
        guard let box = issue.box, let scene = BoxScene(issue, lines: lines, number: issue.line) else { return issue }
        var issue = issue
        let pt = String(format: "%.1f pt", box.amount)
        /// The start of `range`'s text, on one line.
        func quoted(_ range: NSRange) -> String {
            let s = scene.text.substring(with: range).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "“" + (s.count > 32 ? s.prefix(30) + "…" : s[...]) + "”"
        }
        switch scene.subject {
        case .emptyLine: issue.message = "\(quoted(scene.range)) at the end of a paragraph adds an empty line"
        case .sideBySide: issue.message = "Too wide to stand side by side"
        case .picture: issue.message = box.horizontal ? "Picture too wide by \(pt)" : "Figure too tall for its page by \(pt)"
        case .table: issue.message = "Table too wide by \(pt)"
        case .display: issue.message = "Equation too wide by \(pt)"
        case .piece: issue.message = box.over ? "\(quoted(scene.range)) sticks out of its line by \(pt)" : "Loosely spaced line, before \(quoted(scene.range))"
        case .narrow: issue.message = "Loosely spaced line in a narrow column"
        case .page, .text: return issue
        }
        // Pinned to its first line's characters.
        let row = scene.index.line(at: scene.range.location), line = scene.index.range(ofLine: row)!
        let shown = NSIntersectionRange(scene.range, line)
        issue.span = NSRange(location: shown.location - line.location, length: shown.length)
        issue.token = scene.text.substring(with: shown)
        // `rows` counts from the issue's line, which moves to the span's.
        let moved = row - scene.number
        issue.line += moved
        issue.box?.rows = max(0, box.rows - moved)
        issue.box?.above = max(0, moved)
        return issue
    }
}

extension TeXAtom {
    /// Commands that print nothing of their own.
    private static let silent: Set<String> = ["left", "right", "big", "Big", "bigl", "bigr", "Bigl", "Bigr", "mathcal", "mathrm", "mathbf",
                                              "mathbb", "mathsf", "mathfrak", "text", "label", "notag", "nonumber", "displaystyle", ",", "!", "quad"]

    /// Roughly how many characters wide atoms are, side by side, in math.
    static func width(_ atoms: [TeXAtom]) -> Double {
        var total = 0.0, k = 0
        while k < atoms.count {
            let a = atoms[k]
            k += 1
            switch a.kind {
            case .char(94), .char(95):                                  // ^ _
                if k < atoms.count { total += 0.7 * width([atoms[k]]); k += 1 }
            case .char, .opaque: total += 1
            case .group(let c): total += width(c)
            case .command("label"): if k < atoms.count, atoms[k].isGroup { k += 1 }
            case .command(let n) where n.hasSuffix("frac") && k + 1 < atoms.count:
                total += (n == "tfrac" ? 0.7 : 1) * max(width([atoms[k]]), width([atoms[k + 1]]))
                k += 2
            case .command(let n): total += silent.contains(n) || n.contains(":") ? 0 : 1.2
            }
        }
        return total
    }
}

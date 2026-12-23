import Foundation

/// A stretch of text, in UTF-16 units, and what takes its place.
struct TextEdit: Hashable, Sendable {
    let range: NSRange, new: String
}

/// A fix for an issue: a line of its file, or a few in a row, rewritten.
struct IssueFix: Hashable, Sendable {
    /// The file, when it isn't the issue's own.
    var file: String?
    /// The first line rewritten, 1-based.
    var number: Int
    var count = 1
    /// What it (or they) become.
    let line: String
    /// What the button says it does, in words, before `label`.
    var action: String?
    /// What it puts in, to choose it by: the name, or the edited text around the change.
    let label: String
    /// How many other issues of its kind it clears too.
    var others = 0
    /// The lines as they were when the fix was worked out ahead of its card: it is good only for those.
    var was: String?
    /// What it changes within those lines, counted from the start of the first, when it leaves the rest
    /// alone: such fixes can be made together.
    var edits: [TextEdit]?

    /// What turns `old`, the text of `file`, into `new`: the lines from the first that differs to
    /// the last. Nil if nothing does.
    static func rewriting(_ file: String, from old: String, to new: String, action: String, label: String) -> IssueFix? {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let head = zip(a, b).prefix { $0 == $1 }.count
        // At least one line on either side.
        let tail = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count) - head - 1)
        guard old != new, tail >= 0 else { return nil }
        return IssueFix(file: file, number: head + 1, count: a.count - head - tail, line: b[head..<(b.count - tail)].joined(separator: "\n"), action: action, label: label)
    }

    /// `text` with the fix made; nil if it doesn't have those lines.
    func applied(to text: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard number >= 1, count >= 1, number + count - 1 <= lines.count,
              was == nil || lines[(number - 1)..<(number + count - 1)].joined(separator: "\n") == was else { return nil }
        lines.replaceSubrange((number - 1)..<(number + count - 1), with: [line])
        return lines.joined(separator: "\n")
    }
}

/// Fixes for a name TeX couldn't find (a command, environment, label, citation key or file),
/// from the names the project knows: each one a typo away.
enum NameFixes {
    /// `lines`: the issue's file as it is now, where its line is `number`.
    static func fixes(for issue: CompileIssue, lines: [String], number: Int, names: ProjectNames) -> [IssueFix] {
        guard let (name, kind) = missing(issue), let span = issue.span, !names.contains(name, kind),
              lines.indices.contains(number - 1) else { return [] }
        let ns = lines[number - 1] as NSString
        guard NSMaxRange(span) <= ns.length else { return [] }
        let at = ns.range(of: name, range: span)
        guard at.location != NSNotFound else { return [] }
        return names.nearest(name, kind).prefix(3).map {
            IssueFix(number: number, line: ns.replacingCharacters(in: at, with: $0), label: kind == .command ? "\\" + $0 : $0)
        }
    }

    private static let environment = try! NSRegularExpression(pattern: #"^Environment (\S+) undefined|ended by \\end\{([^}]+)\}"#)

    /// The name TeX couldn't find, as the line has it, and what kind of name that is.
    private static func missing(_ issue: CompileIssue) -> (String, ProjectNames.Kind)? {
        guard let token = issue.token else { return nil }
        let m = issue.said ?? issue.message
        let ns = m as NSString
        if let env = environment.firstMatch(in: m, range: NSRange(location: 0, length: ns.length)) {
            return (ns.substring(with: env.range(at: env.range(at: 1).location != NSNotFound ? 1 : 2)), .environment)
        }
        let kinds: [(String, ProjectNames.Kind)] = [("Undefined control sequence", .command), ("Citation ", .citation),
                                                    ("Reference ", .label), ("File ", .file)]
        guard let kind = kinds.first(where: { m.hasPrefix($0.0) })?.1 else { return nil }
        // The token is the name itself: the control sequence, or the term the message quotes.
        // One that a package has isn't misspelt.
        return kind == .command ? (token.hasPrefix("\\") && Preamble.packages[String(token.dropFirst())] == nil ? (String(token.dropFirst()), kind) : nil) : (token, kind)
    }
}

/// Fixes for a missing or extra `$`, `{` or `}`: `$…$` around the spot TeX stopped at, and the
/// edits of one delimiter that balance the paragraph it stopped in, nearest the imbalance first. Balance is all they promise: the caller keeps those TeX accepts.
enum DelimiterFixes {
    /// `lines`: the issue's file as it is now, where its line is `number`.
    static func candidates(for issue: CompileIssue, lines: [String], number: Int, limit: Int = 8) -> [IssueFix] {
        guard lines.indices.contains(number - 1) else { return [] }
        // The paragraph: the lines around the issue's, up to blank lines. At a paragraph's end
        // (a blank line), TeX stops after the paragraph it is about.
        func blank(_ i: Int) -> Bool { lines[i].allSatisfy(\.isWhitespace) }
        var end = number - 1, spotLine = end
        while blank(spotLine) && spotLine > 0 && number - 1 - spotLine < 12 { spotLine -= 1 }
        guard !blank(spotLine) else { return [] }
        if blank(end) { end = spotLine } else { while end + 1 < lines.count, !blank(end + 1), end - spotLine < 12 { end += 1 } }
        var start = spotLine
        while start > 0, !blank(start - 1), spotLine - start < 12 { start -= 1 }
        let region = lines[start...end].joined(separator: "\n")
        let text = Array(region.utf16)

        // Where TeX stopped, in the paragraph.
        var spot = lines[start..<spotLine].reduce(0) { $0 + $1.utf16.count + 1 }
        spot += spotLine == number - 1 ? (issue.span?.location ?? 0) : lines[spotLine].utf16.count

        let scan = Scan(text)
        func insert(_ d: UInt16, at i: Int) -> [UInt16] { Array(text[..<i]) + [d] + text[i...] }
        // Each edit, with how far it is from what it pairs or removes (removing a `}` comes first:
        // an extra `}` is likelier than a missing `{`).
        var edits: [(distance: Int, text: [UInt16])] = []
        // `$…$` around the spot, first: math typed as text. Its paragraph may be unbalanced
        // elsewhere, so this one isn't held to balance.
        var wrapped: [UInt16]?
        if let wrap = scan.chunk(around: spot), !text[wrap].contains(dollar) {
            wrapped = Array(text[..<wrap.lowerBound]) + [dollar] + text[wrap] + [dollar] + text[wrap.upperBound...]
        }
        if let lone = scan.unmatched.first {
            let d = text[lone], partner = d == open ? close : d == close ? open : dollar
            // Its partner, hugging the text it closes or opens (never next to a space or another
            // brace, which makes an empty or doubled group): after a `{`, before a `}`, and for a
            // `$` on the side TeX stopped on, at the start or end of a word.
            for at in scan.boundaries where at != lone && at != lone + 1 {
                let opens = d == dollar ? at < lone : partner == open
                guard d == dollar ? (spot == lone || (spot < lone) == opens) : (d == open) == (at > lone) else { continue }
                let inner = opens ? (at < text.count ? text[at] : 10) : (at > 0 ? text[at - 1] : 10)
                let outer = opens ? (at > 0 ? text[at - 1] : 10) : (at < text.count ? text[at] : 10)
                let edge: Bool = d == dollar ? Scan.space(outer) && !Scan.space(inner) || !opens && ".,;:".utf16.contains(outer) && !Scan.space(inner)
                    : !Scan.space(inner)
                let delimiters = d == dollar ? [open, close, dollar] : [open, close]
                guard edge, !delimiters.contains(inner), d == dollar || !delimiters.contains(outer) else { continue }
                edits.append((abs(at - lone), insert(partner, at: at)))
            }
            edits.append((d == close ? -1 : Int.max, Array(text[..<lone]) + text[(lone + 1)...]))
            edits = edits.filter { Scan($0.text).balanced }
        }
        if let wrapped { edits.insert((-2, wrapped), at: 0) }
        // Back to lines: each edit changes one.
        let old = Array(lines[start...end])
        var fixes: [IssueFix] = []
        // Fewest words of prose put into math first, then nearest.
        let ranked = edits.map { (prose: Scan.proseInMath($0.text), $0.distance, $0.text) }
            .sorted { ($0.prose, $0.1) < ($1.prose, $1.1) }
        for edit in ranked where fixes.count < limit {
            let new = String(decoding: edit.2, as: UTF16.self).components(separatedBy: "\n")
            guard new.count == old.count, let i = new.indices.first(where: { new[$0] != old[$0] }),
                  !fixes.contains(where: { $0.number == start + i + 1 && $0.line == new[i] }) else { continue }
            fixes.append(IssueFix(number: start + i + 1, line: new[i], label: excerpt(of: new[i], from: old[i])))
        }
        return fixes
    }

    private static let dollar = TeXChar.dollar, open = TeXChar.openBrace, close = TeXChar.closeBrace

    /// The changed part of a line, with a little around it.
    private static func excerpt(of new: String, from old: String) -> String {
        let n = Array(new), o = Array(old)
        let head = zip(n, o).prefix { $0 == $1 }.count
        let tail = zip(n.reversed(), o.reversed()).prefix { $0 == $1 }.count
        let from = max(0, head - 14), to = min(n.count, max(head + 1, n.count - tail) + 14)
        return (from > 0 ? "…" : "") + String(n[from..<to]).trimmingCharacters(in: .whitespaces) + (to < n.count ? "…" : "")
    }

    /// A paragraph read as TeX reads its delimiters: `\$`, `\{`, `\}` and comments don't count.
    struct Scan {
        /// Where a delimiter could go: between tokens, outside comments.
        var boundaries: [Int] = []
        /// Those without a partner.
        var unmatched: [Int] = []
        var balanced: Bool { unmatched.isEmpty }
        private let text: [UInt16]

        init(_ text: [UInt16]) {
            self.text = text
            var i = 0, opens: [Int] = [], math: Int?
            while i < text.count {
                boundaries.append(i)
                let c = text[i]
                switch c {
                case TeXChar.backslash:                                     // a command
                    i += 1
                    if i < text.count, TeXChar.isLetter(text[i]) { while i < text.count, TeXChar.isLetter(text[i]) { i += 1 } } else { i += 1 }
                    continue
                case TeXChar.percent:                                       // a comment: to the end of the line
                    while i < text.count, text[i] != TeXChar.newline { i += 1 }
                    continue
                case DelimiterFixes.dollar:
                    math = math == nil ? i : nil
                case DelimiterFixes.open:
                    opens.append(i)
                case DelimiterFixes.close:
                    if opens.popLast() == nil { unmatched.append(i) }
                default: break
                }
                i += 1
            }
            boundaries.append(text.count)
            unmatched += opens + (math.map { [$0] } ?? [])
        }

        static func space(_ c: UInt16) -> Bool { c == TeXChar.space || c == TeXChar.tab || c == TeXChar.newline }

        /// How many words of two or more letters, not commands, are in math.
        static func proseInMath(_ text: [UInt16]) -> Int {
            var count = 0, math = false, i = 0
            func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
            while i < text.count {
                let c = text[i]
                if c == TeXChar.backslash { i += 2; while i < text.count, isLetter(text[i]) { i += 1 }; continue }
                if c == TeXChar.percent { while i < text.count, text[i] != TeXChar.newline { i += 1 }; continue }
                if c == DelimiterFixes.dollar { math.toggle() }
                if isLetter(c) {
                    let from = i
                    while i < text.count, isLetter(text[i]) { i += 1 }
                    if math && i - from > 1 { count += 1 }
                    continue
                }
                i += 1
            }
            return count
        }

        /// The run of text around `at` with no space outside braces, without trailing punctuation:
        /// what `$…$` would go around.
        func chunk(around at: Int) -> Range<Int>? {
            let space = Scan.space
            var lo = min(at, text.count), hi = lo, depth = 0
            while lo > 0, !space(text[lo - 1]) || depth > 0 {
                if text[lo - 1] == DelimiterFixes.close { depth += 1 } else if text[lo - 1] == DelimiterFixes.open { depth -= 1 }
                lo -= 1
            }
            depth = 0
            while hi < text.count, !space(text[hi]) || depth > 0 {
                if text[hi] == DelimiterFixes.open { depth += 1 } else if text[hi] == DelimiterFixes.close { depth -= 1 }
                hi += 1
            }
            while hi > lo, ".,;:".utf16.contains(text[hi - 1]) { hi -= 1 }
            return hi > lo ? lo..<hi : nil
        }
    }
}

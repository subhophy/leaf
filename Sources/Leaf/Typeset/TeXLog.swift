import Foundation

/// One problem that TeX, LaTeX or BibTeX reported, tied to the place in the project it points at.
struct CompileIssue: Identifiable, Hashable {
    enum Severity: Int, Comparable, CaseIterable {
        /// TeX stopped or skipped something: the PDF may be wrong.
        case error
        /// The PDF was made, but something in it is missing or unresolved.
        case warning
        /// Text that doesn't fit its line or page.
        case layout
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    let severity: Severity
    /// The file, relative to the project folder (or as TeX printed it, for one outside it); empty
    /// when the log doesn't say.
    var file: String
    /// 1-based; 0 when the log names no line.
    var line: Int
    /// What went wrong, in TeX's words without its boilerplate.
    var message: String
    /// TeX's words, where `message` puts them more plainly.
    var said: String?
    /// For a layout issue, what TeX says of the box.
    var box: Box?
    /// The part of the line TeX had read when it stopped (its `l.N` context); the error is at its end.
    var readTo: String?
    /// For an argument TeX read to the end of a paragraph or file (a missing `}`): how it starts.
    var runaway: String?
    /// The control sequence TeX was reading when it stopped, inside an argument or a macro (the
    /// end of its innermost context), when that context isn't the `l.N` line itself.
    var reading: String?
    /// The characters the issue points at, as UTF-16 offsets into the line; nil: the whole line.
    var span: NSRange?
    /// Those characters, as they were when the issue was located.
    var token: String?

    var id: String { "\(severity.rawValue)|\(file)|\(line)|\(message)" }
    var column: Int? { span.map { $0.location + 1 } }
    /// Whether `file` is one of the project's (a path inside it), not one outside it or none.
    var isInProject: Bool { !file.isEmpty && !file.hasPrefix("/") }
}

/// Reads TeX's log (and BibTeX's or Biber's) into issues, and pins each to the exact characters
/// it is about.
enum TeXLog {
    /// Stops TeX wrapping its log at 79 characters, so each message, file name and `l.N` context
    /// stays on one line, and widens the context TeX shows around an error. Every program of the
    /// typeset reads it, and BibTeX stops at once unless lines are shorter than its 20,000-character buffer.
    static let environment = ["max_print_line": "19999", "error_line": "254", "half_error_line": "238"]

    // MARK: TeX's log

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    /// `./ch1.tex:42: Undefined control sequence.` (`-file-line-error`), or `! Emergency stop.`
    private static let errorLine = re(#"^(?:(\S[^:]*):(\d+): |! )(.+)$"#)
    private static let contextLine = re(#"^l\.(\d+) (.*)$"#)
    /// The last command of a context line of text TeX read (not of what it inserted itself).
    private static let innerCommand = re(#"^(?!<inserted text>|<to be read again>).*(\\[A-Za-z@]+)\s*$"#)
    private static let warningLine = re(
        #"^((?:La|pdf|Xe|Lua)?TeX|LaTeX Font|LaTeX3|(?:Package|Class|Module) \S+) [Ww]arning(?: \([^)]*\))?: (.*)$"#)
    private static let boxLine = re(
        #"^(Over|Under)full \\([hv])box \(([^)]*)\) (?:in paragraph at lines (\d+)--(\d+)|in alignment at lines (\d+)--(\d+)|detected at line (\d+)|has occurred while \\output is active)"#)
    private static let tallFloat = re(#"^LaTeX Warning: Float too large for page by ([\d.]+)pt on input line (\d+)"#)
    private static let missingCharacter = re(#"^Missing character: There is no (\S+)(?: \([^)]*\))? in font (?:"|name:|file:|\[)*([^!:;\]"/]+)"#)
    /// TeX prints `[4` as it finishes page 4.
    private static let shippedPage = re(#"^\s*(?:\)\s*)*\[(\d+)"#)
    /// A message's continuation: `(hyperref)    more text`, or indented text.
    private static let continuation = re(#"^(?:\([^)\s]+\)\s+|\s{4,})(\S.*)$"#)
    private static let inputLine = re(#"\s*on input line (\d+)\.?"#)
    private static let runawayLine = re(#"^Runaway (?:argument|definition|preamble|text)\?$"#)
    /// What TeX says as it gives up, after the error that made it.
    private static let abort = re(#"^(?:Emergency stop|==> Fatal error occurred)"#)

    static func issues(in log: String) -> [CompileIssue] {
        let lines = log.components(separatedBy: .newlines)
        var found: [CompileIssue] = []
        // The files TeX has open, innermost last: it prints `(path` on opening one and `)` on
        // closing it. Other parentheses get a nil entry, so that they balance.
        var open: [String?] = []
        var current: String { open.last { $0 != nil }.flatMap { $0 } ?? "" }
        var runaway: String?
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if match(runawayLine, line) != nil, i + 1 < lines.count {
                runaway = lines[i + 1]                  // source text: its parentheses are not files
                i += 2
            } else if let m = match(errorLine, line) {
                var (issue, next) = error(m, at: i, in: lines, file: current)
                issue.runaway = runaway
                runaway = nil
                found.append(issue)
                i = next
            } else if let m = match(tallFloat, line) {
                found.append(CompileIssue(severity: .layout, file: current, line: Int(m[2]!) ?? 0, message: "Figure or table too tall for its page",
                                          box: Box(over: true, horizontal: false, amount: Double(m[1]!) ?? 0)))
                i += 1
            } else if let m = match(missingCharacter, line) {
                found.append(CompileIssue(severity: .warning, file: current, line: 0, message: "“\(m[1]!)” is missing from the PDF: the font \(m[2]!) doesn't have it"))
                i += 1
            } else if let m = match(warningLine, line) {
                var message = m[2]!
                i += 1
                while i < lines.count, let c = match(continuation, lines[i]) { message += " " + c[1]!; i += 1 }
                let at = match(inputLine, message).flatMap { Int($0[1]!) } ?? 0
                message = inputLine.stringByReplacingMatches(in: message, range: whole(message), withTemplate: "")
                let source = m[1]!.hasPrefix("Package ") || m[1]!.hasPrefix("Class ") ? m[1]!.split(separator: " ")[1] + ": " : ""
                found.append(CompileIssue(severity: .warning, file: at > 0 ? current : "", line: at,
                                          message: source + plain(message)))
            } else if let m = match(boxLine, line) {
                let at = [m[4], m[6], m[8]].compactMap { $0.flatMap(Int.init) }.first ?? 0
                let to = [m[5], m[7]].compactMap { $0.flatMap(Int.init) }.first ?? at
                let over = m[1] == "Over", horizontal = m[2] == "h"
                let amount = m[3]!.split(separator: " ").lazy.compactMap { Double($0.replacingOccurrences(of: "pt", with: "")) }.first ?? 0
                var box = Box(over: over, horizontal: horizontal, amount: amount, inParagraph: m[4] != nil, rows: max(0, to - at))
                // The box's contents follow, up to ` []` or a blank line: TeX's typeset text, whose
                // parentheses are not files. (That of an empty line starts with a blank one.)
                i += 1
                while i < lines.count, !lines[i].isEmpty {
                    defer { i += 1 }
                    if lines[i].trimmingCharacters(in: .whitespaces) == "[]" { break }
                    box.text += lines[i]
                }
                if !horizontal { box.page = lines[i...].lazy.compactMap { match(shippedPage, $0).flatMap { Int($0[1]!) } }.first }
                found.append(CompileIssue(severity: .layout, file: at > 0 ? current : "", line: at, message: boxMessage(box), box: box))
            } else {
                track(line, &open)
                i += 1
            }
        }
        // TeX's own "giving up" is news only when nothing else says why; it does say where TeX
        // stopped, which an error just before it without a line (a file not found) lacks.
        for (i, issue) in found.enumerated() where i > 0 && match(abort, issue.message) != nil && found[i - 1].line == 0 {
            found[i - 1].file = issue.file
            found[i - 1].line = issue.line
            found[i - 1].readTo = issue.readTo
        }
        if found.contains(where: { $0.severity == .error && match(abort, $0.message) == nil }) {
            found.removeAll { match(abort, $0.message) != nil }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }
    }

    /// An error from its first line at `start`: its message (with a package's continuation lines),
    /// and the `l.N` context that says how far TeX had read. Returns where the log goes on, past
    /// TeX's help.
    private static func error(_ m: [String?], at start: Int, in lines: [String], file current: String)
        -> (CompileIssue, Int) {
        var message = m[3]!
        var i = start + 1
        while i < lines.count, let c = match(continuation, lines[i]), lines[i].hasPrefix("(") { message += " " + c[1]!; i += 1 }
        var issue = CompileIssue(severity: .error, file: m[1].map(normalized) ?? current,
                                 line: m[2].flatMap { Int($0) } ?? 0, message: plain(errorMessage(message)))
        // The context: within the error's own lines, before the next message or the help's end.
        var j = i
        while j < lines.count, j - i < 40, match(errorLine, lines[j]) == nil {
            if let c = match(contextLine, lines[j]) {
                if issue.line == 0 { issue.line = Int(c[1]!) ?? 0 }
                issue.readTo = c[2]!
                // Then the rest of the line, indented, and TeX's help, up to a blank line.
                var k = j + 2
                while k < lines.count, !lines[k].trimmingCharacters(in: .whitespaces).isEmpty { k += 1 }
                return (issue, k)
            }
            if j == i, let m = match(innerCommand, lines[j]) { issue.reading = m[1] }
            j += 1
        }
        return (issue, i)
    }

    /// Follow the files TeX opens and closes on a line of its log.
    private static func track(_ line: String, _ open: inout [String?]) {
        var rest = Substring(line)
        while let c = rest.first(where: { $0 == "(" || $0 == ")" }), let at = rest.firstIndex(of: c) {
            rest = rest[rest.index(after: at)...]
            if c == ")" { if !open.isEmpty { open.removeLast() }; continue }
            let path = rest.prefix { !$0.isWhitespace && $0 != "(" && $0 != ")" }
            let isFile = (path.hasPrefix("/") || path.hasPrefix("./") || path.hasPrefix("../")) && path.contains(".")
            open.append(isFile ? normalized(String(path)) : nil)
        }
    }

    private static func normalized(_ path: String) -> String { path.hasPrefix("./") ? String(path.dropFirst(2)) : path }

    /// LaTeX's errors without their `LaTeX Error:` label; a package's keep its name.
    private static func errorMessage(_ s: String) -> String {
        if s.hasPrefix("LaTeX Error: ") { return String(s.dropFirst(13)) }
        if let m = match(re(#"^(?:Package|Class) (\S+) Error: (.*)$"#), s) { return m[1]! + ": " + m[2]! }
        return s
    }

    /// The message of a box issue until `BoxScene` finds what it is about.
    private static func boxMessage(_ box: Box) -> String {
        let pt = String(format: "%.1f pt", box.amount), page = box.page.map { "Page \($0)" } ?? "Page"
        switch (box.over, box.horizontal) {
        case (true, true):   return "Line too wide by \(pt)"
        case (true, false):  return "\(page) too tall by \(pt)"
        case (false, true):  return "Line too loosely spaced"
        case (false, false): return "\(page) stretched to fill its height"
        }
    }

    /// TeX's `quotes' and "quotes" as typographic ones, and no trailing full stop.
    private static func plain(_ s: String) -> String {
        var s = re(#"`([^`']*)'|"([^"]*)""#).stringByReplacingMatches(in: s, range: whole(s), withTemplate: "“$1$2”")
            .trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("."), !s.hasSuffix("..") { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: BibTeX and Biber

    private static let bibtexLocation = re(#"^(.*)---line (\d+) of file (.+)$"#)
    private static let bibtexWarning = re(#"^Warning--(.+)$"#)
    private static let biberMessage = re(#"(ERROR|WARN) - (.+)$"#)

    static func bibliographyIssues(in blg: String) -> [CompileIssue] {
        let lines = blg.components(separatedBy: .newlines)
        var found: [CompileIssue] = []
        for (i, line) in lines.enumerated() {
            if let m = match(bibtexLocation, line) {
                let text = m[1]!.isEmpty && i > 0 ? lines[i - 1] : m[1]!
                guard !text.hasPrefix("Warning--") else { continue }       // read with its warning below
                found.append(CompileIssue(severity: .error, file: normalized(m[3]!), line: Int(m[2]!) ?? 0, message: plain(text)))
            } else if let m = match(bibtexWarning, line) {
                let at = i + 1 < lines.count ? match(re(#"^--line (\d+) of file (.+)$"#), lines[i + 1]) : nil
                found.append(CompileIssue(severity: .warning, file: at.map { normalized($0[2]!) } ?? "",
                                          line: at.flatMap { Int($0[1]!) } ?? 0, message: plain(m[1]!)))
            } else if let m = match(biberMessage, line) {
                found.append(CompileIssue(severity: m[1] == "ERROR" ? .error : .warning, file: "", line: 0,
                                          message: plain(m[2]!)))
            }
        }
        return found
    }

    // MARK: Pinning issues to characters

    /// Pin each issue to the characters it is about, in its file as it is now. A path TeX printed
    /// in full that lies in the project becomes relative to it; a runaway argument with no open
    /// file ran to the end of the main one. An error at the very place of an earlier one, or
    /// pinned to nothing at a paragraph's end after an earlier error in that paragraph, is its
    /// echo (TeX's repair of the first, such as an inserted `$`, went wrong) and is left out; so is
    /// a warning that only repeats another or sums others up.
    static func locate(_ issues: [CompileIssue], in sources: ProjectSources) -> [CompileIssue] {
        var located: [CompileIssue] = []
        for var issue in issues where !Warnings.isSummary(issue) {
            if issue.file.hasPrefix("/"), let rel = URL(fileURLWithPath: issue.file).path(inside: sources.root) { issue.file = rel }
            if issue.file.isEmpty, issue.runaway != nil || issue.box != nil { issue.file = sources.main }
            if issue.box?.page != nil, issue.line == 0 {              // a page's fix goes in the preamble
                guard let start = sources.places(of: #"\\begin\{document\}"#, in: sources.main).first else { located.append(issue); continue }
                (issue.line, issue.span) = (start.line, start.span)
                located.append(issue)
                continue
            }
            let text = issue.isInProject ? sources.lines(issue.file) : nil
            if let text { issue = locate(issue, lines: text) }
            if issue.file.hasSuffix(".bbl"), let text { issue = inBibliography(issue, bbl: text, sources) }
            issue = Warnings.located(issue, in: sources)
            if located.contains(where: { Warnings.same($0, issue) }) { continue }
            if issue.severity == .error, issue.isInProject, let text = sources.lines(issue.file) {
                let para = paragraph(before: issue.line, in: text)
                let echo = located.contains {
                    $0.severity == .error && $0.file == issue.file
                        && (issue.span == nil ? para.contains($0.line - 1) : ($0.line, $0.span) == (issue.line, issue.span))
                }
                if echo { continue }
            }
            located.append(issue)
        }
        return located
    }

    private static let bibItem = re(#"\\bibitem\s*(?:\[[\s\S]*?\])?\s*\{([^}]+)\}"#)

    /// An issue in the bibliography BibTeX wrote, moved to the entry it was written from.
    private static func inBibliography(_ issue: CompileIssue, bbl: [String], _ sources: ProjectSources) -> CompileIssue {
        guard issue.line > 0, let start = bbl[..<min(issue.line, bbl.count)].lastIndex(where: { $0.contains("\\bibitem") }),
              let key = match(bibItem, bbl[start..<min(start + 4, bbl.count)].joined(separator: "\n"))?[1],
              let entry = sources.entry(key) else { return issue }
        var issue = issue
        (issue.file, issue.line, issue.span) = (entry.file, entry.line, entry.span)
        issue.box?.above = 0
        issue.box?.rows = 0
        return issue
    }

    /// Each issue's `span` and `token`, from its file's lines: the term the message quotes or names
    /// (`\item`, “sec:intro”), where the line has it; else, for an error, the token TeX had just
    /// read (with its arguments) when it stopped; else the whole line.
    /// An issue with no line but a runaway argument is placed where the command it names is
    /// followed by the argument's start, if `lines` (its file's, split at newlines) have that.
    static func locate(_ issue: CompileIssue, lines: [String]) -> CompileIssue {
        var issue = issue
        if issue.line == 0, let runaway = issue.runaway, let command = terms(in: issue.message).first(where: { $0.hasPrefix("\\") }) {
            let start = runaway.prefix { !$0.isWhitespace && $0 != "\\" }
            if let at = lines.firstIndex(where: { $0.contains(command + start) }) {
                issue.line = at + 1
                let r = (lines[at] as NSString).range(of: command + start)
                issue.span = withArguments(NSRange(location: r.location, length: (command as NSString).length), in: lines[at] as NSString)
                issue.token = (lines[at] as NSString).substring(with: issue.span!)
            }
            return issue
        }
        guard issue.line > 0, issue.line <= lines.count else { return issue }
        if issue.box != nil { return BoxScene.located(issue, lines: lines) }
        let line = lines[issue.line - 1] as NSString
        // How far TeX had read: the end of its context in the line (it may start with "...").
        var stop: Int?
        if let readTo = issue.readTo {
            let shown = readTo.hasPrefix("...") ? String(readTo.dropFirst(3)) : readTo
            let r = line.range(of: shown, options: readTo.hasPrefix("...") ? .backwards : .anchored)
            if r.location != NSNotFound { stop = NSMaxRange(r) }
        }
        func moved(to at: Int, _ span: NSRange) -> CompileIssue {
            issue.line = at + 1
            issue.readTo = nil
            issue.span = span
            issue.token = (lines[at] as NSString).substring(with: span)
            return issue
        }
        // TeX inserted what it found missing (a `$`, a `}`), or read an argument to its end, where
        // a paragraph ended (a blank line, or a command such as \section that ends it): a `$` or
        // `{` left open in that paragraph is the mistake.
        if issue.message.hasSuffix(" inserted") || issue.runaway != nil,
           endsParagraph(line.substring(to: stop ?? line.length)),
           let (at, span) = unclosed(before: issue.line, in: lines) {
            return moved(to: at, span)
        }
        // A command TeX was reading inside an argument: where it last is, up to where TeX stopped.
        if let command = issue.reading, let (at, span) = last(command, before: issue.line, upTo: stop ?? line.length, in: lines) {
            return moved(to: at, span)
        }
        let limit = stop ?? line.length
        let named = terms(in: issue.message).compactMap { term -> NSRange? in
            let r = line.range(of: term, options: stop != nil ? .backwards : [], range: NSRange(location: 0, length: limit))
            return r.location == NSNotFound ? nil : withArguments(r, in: line)
        }
        if let span = named.max(by: { $0.location < $1.location }) {
            issue.span = span
        } else if let (at, span) = earlier(names(in: issue.message), before: issue.line, in: lines) {
            // TeX reads on into the next line to look for optional arguments, so an error from
            // \usepackage{tikz} can come with the next line as its context.
            issue.line = at + 1
            issue.readTo = nil
            issue.span = span
            issue.token = (lines[at] as NSString).substring(with: span)
            return issue
        } else if let stop, stop > 0 {
            issue.span = token(endingAt: stop, in: line)
        }
        issue.token = issue.span.map { line.substring(with: $0) }
        return issue
    }

    /// Whether what TeX read of a line ends a paragraph: nothing, or one command with its arguments.
    private static func endsParagraph(_ read: String) -> Bool {
        read.allSatisfy(\.isWhitespace) || match(paragraphEnd, read) != nil
    }
    private static let paragraphEnd = re(#"^\s*\\[A-Za-z@]+\*?(?:\[[^\]]*\]|\{[^{}]*\})*\s*$"#)

    /// The 0-based lines of the paragraph just before `line` (1-based), up to a blank line.
    static func paragraph(before line: Int, in lines: [String]) -> Range<Int> {
        var start = min(line - 1, lines.count)
        while start > 0, !lines[start - 1].allSatisfy(\.isWhitespace) { start -= 1 }
        return start..<min(line - 1, lines.count)
    }

    /// Where `command` last is in the paragraph up to column `end` of `line` (1-based): the
    /// line (0-based) and the command, as TeX marks an undefined one: without its arguments.
    private static func last(_ command: String, before line: Int, upTo end: Int, in lines: [String]) -> (Int, NSRange)? {
        let pattern = re(NSRegularExpression.escapedPattern(for: command) + "(?![A-Za-z@])")
        for at in ([line - 1] + paragraph(before: line, in: lines).reversed()) {
            let ns = lines[at] as NSString
            let r = pattern.matches(in: lines[at], range: NSRange(location: 0, length: at == line - 1 ? min(end, ns.length) : ns.length))
            if let r = r.last?.range { return (at, r) }
        }
        return nil
    }

    /// The first `$` or `{` left open in the paragraph before `line`, where it is (a 0-based line),
    /// with the command a `{` belongs to and the text up to the next space: `$x^2`, `\ref{sec`.
    private static func unclosed(before line: Int, in lines: [String]) -> (Int, NSRange)? {
        let para = paragraph(before: line, in: lines)
        guard !para.isEmpty else { return nil }
        let text = Array(lines[para].joined(separator: "\n").utf16)
        guard let at = DelimiterFixes.Scan(text).unmatched.filter({ text[$0] != TeXChar.closeBrace }).min() else { return nil }
        let index = LineIndex(text), row = index.line(at: at) - 1
        let ns = lines[para.lowerBound + row] as NSString
        var start = at - index.starts[row]
        let rest = ns.substring(from: start)
        let end = start + (rest.rangeOfCharacter(from: .whitespaces)?.lowerBound.utf16Offset(in: rest) ?? rest.utf16.count)
        if text[at] == TeXChar.openBrace,
           let r = re(#"\\[A-Za-z@]+\*?(?:\[[^\]]*\])?$"#).firstMatch(in: ns.substring(to: start), range: NSRange(location: 0, length: start)) {
            start = r.range.location
        }
        return (para.lowerBound + row, NSRange(location: start, length: end - start))
    }

    /// What a message names: quoted names and control sequences.
    private static func terms(in message: String) -> [String] {
        let ns = message as NSString
        return names(in: message) + re(#"\\[A-Za-z@]+"#).matches(in: message, range: whole(message)).map { ns.substring(with: $0.range) }
    }

    /// The quoted names in a message (not punctuation), and a file's also without its extension,
    /// as the source writes it: “tikz.sty” is \usepackage{tikz}.
    private static func names(in message: String) -> [String] {
        let ns = message as NSString
        return re(#"“([^”]*[\p{L}\p{N}][^”]*)”"#).matches(in: message, range: whole(message)).flatMap { m -> [String] in
            let name = ns.substring(with: m.range(at: 1))
            let base = (name as NSString).deletingPathExtension
            return base.isEmpty || base == name ? [name] : [name, base]
        }
    }

    /// The nearest of the two lines before `line` (1-based) that has one of `names`, and where.
    private static func earlier(_ names: [String], before line: Int, in lines: [String]) -> (Int, NSRange)? {
        for at in stride(from: line - 2, through: max(0, line - 3), by: -1) {
            for name in names {
                let r = (lines[at] as NSString).range(of: name)
                if r.location != NSNotFound { return (at, r) }
            }
        }
        return nil
    }

    /// The token that ends at `end`: a control sequence, a single character, or a closing brace
    /// taken back to the command whose argument it closes.
    private static func token(endingAt end: Int, in line: NSString) -> NSRange {
        var start = end - 1
        while start > 0, line.character(at: start) == 32 { start -= 1 }      // TeX drops trailing spaces
        let last = start
        if line.character(at: last) == 125 {                                   // "}"
            var depth = 0, i = last
            repeat {
                let c = line.character(at: i)
                if c == 125 { depth += 1 } else if c == 123 { depth -= 1 }
                i -= 1
            } while depth > 0 && i >= 0
            guard depth == 0 else { return NSRange(location: last, length: 1) }   // a `}` with no `{`
            start = i + 1
            // back over further arguments and the command itself
            let before = line.substring(to: start) as NSString
            let r = re(#"\\[A-Za-z@]+\*?(?:\[[^\]]*\]|\{[^{}]*\})*$"#).firstMatch(in: before as String, range: NSRange(location: 0, length: before.length))
            if let r { start = r.range.location }
            return NSRange(location: start, length: last + 1 - start)
        }
        let r = re(#"\\(?:[A-Za-z@]+|.)$"#).firstMatch(in: line.substring(to: last + 1), range: NSRange(location: 0, length: last + 1))
        if let r { return r.range }
        return NSRange(location: last, length: 1)
    }

    /// A control word together with the bracketed and braced arguments right after it.
    private static func withArguments(_ r: NSRange, in line: NSString) -> NSRange {
        guard line.substring(with: r).hasPrefix("\\") else { return r }
        let rest = line.substring(from: NSMaxRange(r))
        let args = re(#"^\*?(?:\[[^\]]*\]|\{[^{}]*\})*"#).firstMatch(in: rest, range: whole(rest))
        return NSRange(location: r.location, length: r.length + (args?.range.length ?? 0))
    }

    // MARK: Helpers

    private static func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    /// The capture groups of `re`'s first match in `s` (index 0: the whole match), nil if none.
    private static func match(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        guard let m = re.firstMatch(in: s, range: whole(s)) else { return nil }
        let ns = s as NSString
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }
}

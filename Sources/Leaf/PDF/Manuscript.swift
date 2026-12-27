import Foundation

/// The document as TeX read it for the PDF: the lines of the main file and of every file it reads in, each
/// where it is read, the lists TeX writes itself included (see `WrittenList`). What a page shows
/// is looked for here, whichever files print on it.
struct Manuscript: Sendable {
    /// A line of a file, as a path inside the project.
    struct Place: Hashable, Sendable { let file: String, line: Int }

    /// The lines without their comments; line n of the manuscript is `lines[n - 1]`.
    private(set) var lines: [String] = []
    private(set) var places: [Place] = []
    /// Each file's lines: their numbers in the manuscript.
    private var numbers: [String: [Int]] = [:]
    /// All environments, outermost first for equal starts.
    let environments: [SyncTeX.EnvSpan]
    private(set) var context: LayoutAlign.RenderContext
    /// The lines whose text any page can show (see `LayoutAlign`).
    private(set) var repeated: [LayoutAlign.SourceLine] = []
    /// For each line, the first of its paragraph.
    private var paragraphs: [Int] = []
    /// The sizes of the pictures that are drawn by lines of the document but come to the page as files.
    private(set) var drawn: [CGSize] = []
    private let text: String
    private let index: LineIndex

    /// `main` is a path inside `root`, typeset as `pdf`.
    init(root: URL, main: String, pdf: URL) {
        let kept = (try? Data(contentsOf: Self.keptSources(pdf))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        // TeX reads its lists from the folder it writes to, else from the one it runs in.
        let job = pdf.deletingPathExtension()
        self.init(main: main, jobs: [job.path(inside: root), job.lastPathComponent].compactMap { $0 }) {
            kept[$0] ?? String(textFile: root.appendingPathComponent($0))
        }
        drawn = PDFStreamOrder.drawn(in: pdf)
    }

    /// The text of the main file and of every file it reads in, by path, as they are now: what TeX
    /// is about to read.
    static func sources(root: URL, main: String) -> [String: String] {
        var texts: [String: String] = [:]
        _ = read(main, jobs: []) { file in
            texts[file] = String(textFile: root.appendingPathComponent(file))
            return texts[file]
        }
        return texts
    }

    /// Keep `sources` with the PDF typeset from them. SyncTeX's lines are theirs, whatever is
    /// edited later.
    static func keep(_ sources: [String: String], for pdf: URL) {
        try? JSONEncoder().encode(sources).write(to: keptSources(pdf), options: .atomic)
    }

    private static func keptSources(_ pdf: URL) -> URL { pdf.deletingPathExtension().appendingPathExtension("sources.json") }

    /// A document in one file.
    init(text: String) { self.init(main: "", jobs: []) { $0.isEmpty ? text : nil } }

    /// The lines of the document, where each is, and each file's among them.
    private static func read(_ main: String, jobs: [String], contents: (String) -> String?)
        -> (lines: [String], places: [Place], numbers: [String: [Int]]) {
        var out: (lines: [String], places: [Place], numbers: [String: [Int]]) = ([], [], [:])
        func read(_ file: String, _ text: String) {
            out.numbers[file] = []
            for (n, line) in text.components(separatedBy: "\n").enumerated() {
                let code = LayoutAlign.stripComment(line)
                out.lines.append(code)
                out.places.append(Place(file: file, line: n + 1))
                out.numbers[file]!.append(out.lines.count)
                for names in filesRead(by: code, in: file, jobs: jobs) {
                    for name in names where out.numbers[name] == nil {
                        if let text = contents(name) { read(name, text); break }
                    }
                }
            }
        }
        read(main, contents(main) ?? "")
        return out
    }

    /// The lines of the first of the `.aux` files at `jobs` that is there, and of those it reads in.
    private static func aux(_ jobs: [String], _ contents: (String) -> String?) -> [String] {
        guard let job = jobs.first(where: { contents($0 + ".aux") != nil }) else { return [] }
        let folder = (job as NSString).deletingLastPathComponent as NSString
        return contents(job + ".aux")!.components(separatedBy: "\n").flatMap { line -> [String] in
            guard line.hasPrefix("\\@input{") else { return [line] }
            return contents(folder.appendingPathComponent(String(line.dropFirst(8).dropLast())))?.components(separatedBy: "\n") ?? []
        }
    }

    private init(main: String, jobs: [String], contents: (String) -> String?) {
        (lines, places, numbers) = Self.read(main, jobs: jobs, contents: contents)
        text = lines.joined(separator: "\n")
        index = LineIndex(text.utf16)
        environments = SyncTeX.environments(in: text)
        context = LayoutAlign.context(for: text)
        for n in lines.indices { paragraphs.append(n > 0 && !startsParagraph(n) ? paragraphs[n - 1] : n + 1) }
        unnamedReferences = numbers.first { file, own in
            file.hasSuffix("." + WrittenList.references.rawValue) && own.contains { lines[$0 - 1].contains("\\entry{") }
        }.map { $0.value.first!...$0.value.last! }
        context.references = References(aux: Self.aux(jobs, contents), bbl: unnamedReferences.map { lines[($0.lowerBound - 1)..<$0.upperBound] } ?? [])
        repeated = LayoutAlign.repeatedLines(self)
    }

    /// The number of line `line` of `file` in the manuscript.
    func number(_ file: String, _ line: Int) -> Int? {
        guard let own = numbers[file], own.indices.contains(line - 1) else { return nil }
        return own[line - 1]
    }

    /// The lines of `file`, without their comments, if it is part of the document.
    func lines(of file: String) -> [String]? { numbers[file]?.map { lines[$0 - 1] } }

    /// The lines of biblatex's list of references: it prints them from memory, so SyncTeX credits
    /// them all to the command, the line before these, and never names their file.
    private(set) var unnamedReferences: ClosedRange<Int>?

    /// The first line of the paragraph that contains `line`. TeX breaks a paragraph into lines only
    /// when it ends, so SyncTeX credits all of its text to the line where it ends (a display, a
    /// blank line); the text itself can start several lines earlier.
    func paragraphStart(of line: Int) -> Int { paragraphs[line - 1] }

    private static let opening = try! NSRegularExpression(pattern: #"^\s*\\(begin|item|(sub)*section|chapter|paragraph|par\b|noindent|maketitle|frametitle)"#)
    private static let closing = try! NSRegularExpression(pattern: #"^\s*\\end\b"#)

    /// Whether a paragraph starts at `lines[n]`: after a blank line or an `\end{…}` (the block before
    /// is over), or with a command that opens one (`\begin{…}`, `\item`, a heading).
    private func startsParagraph(_ n: Int) -> Bool {
        func matches(_ pattern: NSRegularExpression, _ s: String) -> Bool {
            s.contains("\\") && pattern.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
        }
        return lines[n - 1].allSatisfy(\.isWhitespace) || matches(Self.closing, lines[n - 1]) || matches(Self.opening, lines[n])
    }

    /// The lines with a match of `pattern`.
    func lines(with pattern: NSRegularExpression) -> [Int] {
        pattern.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)).map { index.line(at: $0.range.location) }
    }

    /// A command with its first argument, and the short form in brackets before it.
    struct Command { let lines: ClosedRange<Int>, starred: Bool, short: String?, text: String }

    /// Every use of the commands that `pattern` finds (see `LayoutAlign.command`), in order.
    func commands(_ pattern: NSRegularExpression) -> [Command] {
        let text = text as NSString
        return pattern.matches(in: self.text, range: NSRange(location: 0, length: text.length)).compactMap { m in
            var at = NSMaxRange(m.range), short: String?
            /// The character at `at`, after any blanks.
            func next() -> UInt16? {
                while at < text.length, TeXChar.isBlank(text.character(at: at)) { at += 1 }
                return at < text.length ? text.character(at: at) : nil
            }
            /// What stands between `open` at `at` and its partner.
            func enclosed(_ open: UInt16, _ close: UInt16) -> String {
                let start = at + 1
                var level = 0
                while at < text.length {
                    let c = text.character(at: at)
                    if c == TeXChar.backslash { at += 2; continue }
                    if c == open { level += 1 } else if c == close { level -= 1 }
                    at += 1
                    if level == 0 { break }
                }
                at = min(at, text.length)
                return text.substring(with: NSRange(start..<max(start, at - 1)))
            }
            let starred = next() == TeXChar.star
            if starred { at += 1 }
            while next() == TeXChar.openBracket { short = enclosed(TeXChar.openBracket, TeXChar.closeBracket) }
            guard next() == TeXChar.openBrace else { return nil }
            let said = enclosed(TeXChar.openBrace, TeXChar.closeBrace)
            return Command(lines: index.line(at: m.range.location)...index.line(at: at - 1), starred: starred, short: short, text: said)
        }
    }

    private static let reads = try! NSRegularExpression(pattern: #"\\(?:(?:input|include|subfile)\s*(?:\{([^}]+)\}|\s([^\s\\{}]+))|(import|subimport)\s*\{([^}]*)\}\s*\{([^}]+)\}|([A-Za-z]+))"#)

    /// The files that a line of `file` has TeX read, in order, each as the paths it may be at; `jobs`
    /// are those of the document's own files, without their endings.
    private static func filesRead(by code: String, in file: String, jobs: [String]) -> [[String]] {
        guard code.contains("\\") else { return [] }
        let ns = code as NSString
        return reads.matches(in: code, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            func group(_ k: Int) -> String? { m.range(at: k).location == NSNotFound ? nil : ns.substring(with: m.range(at: k)) }
            if let command = group(6) {
                return WrittenList.commands[command].map { list in jobs.map { $0 + "." + list.rawValue } }
            }
            var path = (group(1) ?? group(2) ?? group(5) ?? "").trimmingCharacters(in: .whitespaces)
            if let folder = group(4) {
                // \import{folder}{file} is from the project's folder, \subimport from this file's.
                let base = group(3) == "subimport" ? (file as NSString).deletingLastPathComponent : ""
                path = ((base as NSString).appendingPathComponent(folder) as NSString).appendingPathComponent(path)
            }
            path = (path as NSString).standardizingPath
            return path.isEmpty || path.hasPrefix("/") ? nil : [path + ".tex", path]
        }
    }
}

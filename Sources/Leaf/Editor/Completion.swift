import Foundation

/// A name offered at the caret, with a few words about it.
struct Completion: Equatable, Sendable {
    let name: String
    let detail: String
    /// For a macro offered for its expansion: the typed text it replaces, and where the caret
    /// goes in the name (its first empty argument).
    var replaces: NSRange? = nil
    var caret = 0
}

/// What the caret is in the middle of typing: a command's name (`\fr`), or a name in an argument
/// that holds one (`\ref{eq:`, `\cite{a, b`, `\begin{ali`, `\usepackage{ams`, `\input{chap`).
struct CompletionContext: Equatable {
    enum Slot: Equatable {
        case names(ProjectNames.Kind)
        /// Project files with one of these extensions, named with it or without.
        case files(Set<String>, keepsExtension: Bool)
    }
    let slot: Slot
    /// The command typed, or the one whose argument holds the name, without its backslash.
    let command: String
    /// Whether the name is in an argument (which a completion closes) rather than a command's.
    let inArgument: Bool
    /// The name from its start to the caret.
    let typed: String
    /// The whole name around the caret, which a completion replaces.
    let range: NSRange

    /// What an argument of `command` holds, if it is a name Leaf knows.
    static func slot(for command: String) -> Slot? {
        switch command {
        case "begin", "end": return .names(.environment)
        case "usepackage", "RequirePackage": return .names(.package)
        case "documentclass", "LoadClass": return .names(.documentClass)
        case "input", "include", "includeonly", "subfile": return .files(["tex"], keepsExtension: false)
        case "includegraphics": return .files(["pdf", "png", "jpg", "jpeg", "eps", "svg"], keepsExtension: true)
        case "bibliography": return .files(["bib"], keepsExtension: false)
        case "addbibresource": return .files(["bib"], keepsExtension: true)
        case "href", "hyperref": return nil                   // a URL, a link's text
        default:
            // Every citation command has "cite" in its name (\citep, \parencite, \Textcite, …), and
            // every reference command ends in "ref" (\eqref, \autoref, \cref, \Cref, \nameref, …).
            if command.lowercased().contains("cite") { return .names(.citation) }
            if command.hasSuffix("ref") || command.hasSuffix("refrange") { return .names(.label) }
            return nil
        }
    }

    /// The context at `caret`, if any. Only the caret's line is read, and nothing in a comment completes.
    static func at(_ caret: Int, in text: NSString) -> CompletionContext? {
        guard caret <= text.length else { return nil }
        func c(_ i: Int) -> UInt16 { text.character(at: i) }
        let lineStart = text.lineRange(for: NSRange(location: caret, length: 0)).location
        var i = lineStart
        while i < caret {
            if c(i) == TeXChar.backslash { i += 2; continue }
            if c(i) == TeXChar.percent { return nil }
            i += 1
        }
        /// Whether a backslash at `at` starts a command (it isn't the second of `\\`).
        func command(at: Int) -> Bool {
            var n = 0, k = at
            while k >= lineStart, c(k) == TeXChar.backslash { n += 1; k -= 1 }
            return n % 2 == 1
        }
        func string(_ from: Int, _ to: Int) -> String { text.substring(with: NSRange(location: from, length: to - from)) }

        // A command's name: a backslash and letters.
        var start = caret
        while start > lineStart, TeXChar.isLetter(c(start - 1)) { start -= 1 }
        if start > lineStart, c(start - 1) == TeXChar.backslash, command(at: start - 1) {
            var end = caret
            while end < text.length, TeXChar.isLetter(c(end)) { end += 1 }
            return CompletionContext(slot: .names(.command), command: string(start, end), inArgument: false,
                                     typed: string(start, caret), range: NSRange(location: start, length: end - start))
        }

        // A name in an argument: back over it, and over the names before it in a list, to the `{`.
        let stops: Set<UInt16> = [TeXChar.openBrace, TeXChar.closeBrace, TeXChar.backslash, TeXChar.percent,
                                  TeXChar.newline, 13, TeXChar.comma, TeXChar.space, TeXChar.tab]
        start = caret
        while start > lineStart, !stops.contains(c(start - 1)) { start -= 1 }
        var open = start
        while open > lineStart, c(open - 1) != TeXChar.openBrace {
            if [TeXChar.closeBrace, TeXChar.backslash, TeXChar.percent].contains(c(open - 1)) { return nil }
            open -= 1
        }
        guard open > lineStart else { return nil }
        // Back over options ([…], any number) and a star, to the command's name.
        var k = open - 1
        while k > lineStart, c(k - 1) == TeXChar.closeBracket {
            var depth = 0, j = k - 1
            repeat {
                if c(j) == TeXChar.closeBracket { depth += 1 } else if c(j) == TeXChar.openBracket { depth -= 1 }
                j -= 1
            } while j >= lineStart && depth > 0
            guard depth == 0 else { return nil }
            k = j + 1
        }
        if k > lineStart, c(k - 1) == TeXChar.star { k -= 1 }
        var name = k
        while name > lineStart, TeXChar.isLetter(c(name - 1)) { name -= 1 }
        guard name < k, name > lineStart, c(name - 1) == TeXChar.backslash, command(at: name - 1) else { return nil }
        let cmd = string(name, k)
        guard let slot = Self.slot(for: cmd) else { return nil }
        var end = caret
        while end < text.length, !stops.contains(c(end)) { end += 1 }
        return CompletionContext(slot: slot, command: cmd, inArgument: true, typed: string(start, caret),
                                 range: NSRange(location: start, length: end - start))
    }
}

/// Everything that can be offered, by kind, ready to match as you type (made off the main thread
/// with each refresh of the names, so matching takes a fraction of a millisecond).
struct Completions: Sendable {
    private struct Entry: Sendable {
        let name: String, detail: String
        /// The name's UTF-8 bytes, and the same with ASCII letters in lower case.
        let raw: [UInt8], key: [UInt8]
        /// Where its words start (see `wordStarts`).
        let words: [Int]
        /// How likely it is wanted (see `standing`), lower first, and how often the project uses it.
        let standing: Int, uses: Int
        init(_ name: String, _ detail: String, standing: Int = 0, uses: Int = 0) {
            self.name = name; self.detail = detail; self.standing = standing; self.uses = uses
            raw = Array(name.utf8); key = raw.map(Completions.lower); words = Completions.wordStarts(raw)
        }
    }
    private var entries: [ProjectNames.Kind: [Entry]] = [:]
    private var files: [String] = []
    /// The ghost text that finishes a line (see `Predictor`).
    let predictor: Predictor
    /// The project's macros by the first command of their body, to offer as their expansion is typed.
    private var expansions: [String: [Promote.Expansion]] = [:]

    init(_ names: ProjectNames) {
        predictor = Predictor(names.writing)
        let environments = names.all(.environment)
        let projectFiles = Set(names.files)
        // The packages and class the project loads itself (not those they load in turn).
        let loaded = Set((names.uses[.package] ?? [:]).keys).union((names.uses[.documentClass] ?? [:]).keys)
        for kind in ProjectNames.Kind.allCases where kind != .file {
            let ranked = kind == .command || kind == .environment
            let uses = ranked ? names.uses[kind] ?? [:] : [:]
            entries[kind] = names.all(kind).compactMap { name, about in
                // \endfoo closes the environment foo: \end{foo} is what one writes.
                if kind == .command, name.hasPrefix("end"), environments[String(name.dropFirst(3))] != nil { return nil }
                let n = uses[name] ?? 0
                let standing = !ranked ? 0 : n > 0 ? 0 : projectFiles.contains(about.text) ? 1 : Self.common.contains(name) ? 2
                    : about.text == "LaTeX" || loaded.contains(String(about.text.prefix { $0 != "." })) ? 3 : nil
                // TeX's primitives and the inner workings of packages loaded only by other packages
                // are left out (issue cards still know them, to fix a misspelling).
                guard let standing else { return nil }
                // A project macro shows what it stands for.
                let body = kind == .command ? names.macros[name].map { Self.oneLine($0.body) + " · " } ?? "" : ""
                return Entry(name, body + about.summary, standing: standing, uses: n)
            }
        }
        files = names.files.sorted()
        for d in names.macros.values { if let e = Promote.Expansion(d) { expansions[e.first, default: []].append(e) } }
    }

    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Macros whose expansion is being typed before the command name in `context`, with the
    /// arguments typed so far filled in: `\left\langle \psi \middle|` offers `\expect{\psi}`.
    /// `leading`: the best of them matched three parts or more, so it comes before the names.
    func expansions(for context: CompletionContext, in text: NSString) -> (items: [Completion], leading: Bool) {
        guard !context.inArgument, case .names(.command) = context.slot, !expansions.isEmpty else { return ([], false) }
        let caret = context.range.location + (context.typed as NSString).length
        let found = Promote.expansions(expansions, at: caret, in: text, nameEnd: NSMaxRange(context.range))
        return (found.map {
            Completion(name: String($0.insert.dropFirst()), detail: Self.oneLine($0.expansion.body), replaces: $0.range, caret: $0.caret)
        }, (found.first?.matched ?? 0) >= 3)
    }

    /// The names that match what `context` has typed, best first. Only those that start with it,
    /// if any do; else those with a word that starts with it (`ener` finds `eq:energy`); else those
    /// that hold its letters in order. Then the likeliest: commands and environments the project
    /// uses (most used first), then those it defines, then the common ones of LaTeX and its usual
    /// packages, then the rest of the kernel's and of the packages the project loads itself.
    /// Then what matches in its case, then the
    /// shortest. `first`, if it matches, leads. Internal names (with @) only once an @ is typed.
    func matches(for context: CompletionContext, first: String? = nil, limit: Int = 50) -> [Completion] {
        let list: [Entry]
        switch context.slot {
        case .names(let kind): list = entries[kind] ?? []
        case .files(let extensions, let keeps):
            list = files.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }
                .map { Entry(keeps ? $0 : ($0 as NSString).deletingPathExtension, "") }
        }
        let typed = Array(context.typed.utf8), query = typed.map(Self.lower)
        let internalToo = typed.contains(64)
        var found: [(tier: Int, entry: Entry)] = []
        for e in list where internalToo || !e.raw.contains(64) {
            if let tier = Self.tier(e, typed: typed, query: query) { found.append((tier, e)) }
        }
        // The best kind of match there is: a start (in either case), else a word's start, else letters in order.
        guard let best = found.map({ max($0.tier, 1) }).min() else { return [] }
        found.removeAll { max($0.tier, 1) != best }
        func order(_ f: (tier: Int, entry: Entry)) -> (Int, Int, Int, Int, Int, String) {
            (f.entry.name == first ? 0 : 1, f.entry.standing, -f.entry.uses, f.tier, f.entry.raw.count, f.entry.name)
        }
        found.sort { order($0) < order($1) }
        return found.prefix(limit).map { Completion(name: $0.entry.name, detail: $0.entry.detail) }
    }

    private static func tier(_ e: Entry, typed: [UInt8], query: [UInt8]) -> Int? {
        if query.isEmpty { return 0 }
        if e.raw.starts(with: typed) { return 0 }
        if e.key.starts(with: query) { return 1 }
        if e.words.contains(where: { e.key[$0...].starts(with: query) }) { return 2 }
        return subsequence(query, in: e.key) != nil ? 3 : nil
    }

    /// The commands and environments of LaTeX and its usual packages (amsmath, amssymb, amsthm,
    /// graphicx, hyperref, cleveref, biblatex/natbib, xcolor, tikz, beamer) that writers type.
    private static let common = Set("""
        documentclass usepackage begin end item maketitle title author date thanks today and tableofcontents \
        part chapter section subsection subsubsection paragraph subparagraph appendix label ref eqref pageref \
        autoref cref Cref nameref cite citep citet citeauthor citeyear parencite textcite autocite footcite nocite \
        footnote caption includegraphics input include bibliography bibliographystyle addbibresource \
        printbibliography newcommand renewcommand providecommand newenvironment renewenvironment newtheorem \
        DeclareMathOperator emph textbf textit texttt textsf textrm textsc textup underline mbox url href \
        centering raggedright raggedleft noindent newline linebreak newpage clearpage pagebreak vspace hspace \
        vfill hfill smallskip medskip bigskip quad qquad tiny scriptsize footnotesize small normalsize large \
        Large LARGE huge Huge left right big Big bigg Bigg middle frac dfrac tfrac sqrt sum prod int iint oint \
        lim limsup liminf sup inf max min log ln exp sin cos tan det dim ker infty partial nabla cdot cdots \
        ldots dots vdots ddots times otimes oplus circ pm mp leq geq neq approx equiv sim simeq cong propto \
        subset subseteq supset in notin cup cap setminus emptyset forall exists neg land lor to mapsto rightarrow \
        leftarrow Rightarrow Leftarrow leftrightarrow Leftrightarrow langle rangle lvert rvert lVert rVert \
        mathbb mathcal mathrm mathbf mathit mathsf mathfrak boldsymbol text operatorname hat bar tilde vec dot \
        ddot overline underbrace overbrace binom choose alpha beta gamma delta epsilon varepsilon zeta eta theta \
        vartheta iota kappa lambda mu nu xi pi varpi rho varrho sigma tau upsilon phi varphi chi psi omega Gamma \
        Delta Theta Lambda Xi Pi Sigma Upsilon Phi Psi Omega hbar ell dagger nonumber notag tag intertext \
        qed qedhere color textcolor definecolor hline cline multicolumn toprule midrule bottomrule \
        frametitle pause alert \
        equation align gather multline flalign alignat split aligned gathered cases matrix pmatrix bmatrix \
        vmatrix Vmatrix subequations figure table tabular tabularx array itemize enumerate description center \
        flushleft flushright minipage quote quotation verbatim abstract proof theorem lemma proposition \
        corollary definition remark example thebibliography tikzpicture frame block columns column
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Where the typed letters are in `name`, to show them: the same rule as the match.
    static func marked(_ name: String, typed: String) -> [Int] {
        let raw = Array(name.utf8), key = raw.map(lower), typed = Array(typed.utf8), query = typed.map(lower)
        guard !query.isEmpty, raw.count == name.utf16.count else { return [] }      // ASCII names only
        if key.starts(with: query) { return Array(0..<query.count) }
        if let at = wordStarts(raw).first(where: { key[$0...].starts(with: query) }) { return Array(at..<at + query.count) }
        return subsequence(query, in: key) ?? []
    }

    /// The start of each word in a name: its first character, and each after a non-letter or
    /// at a capital after a small letter (`eq:energy`, `EnergyLevels`).
    private static func wordStarts(_ raw: [UInt8]) -> [Int] {
        func letter(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) }
        return raw.indices.filter { i in
            i == 0 || (!letter(raw[i - 1]) && letter(raw[i])) || ((65...90).contains(raw[i]) && (97...122).contains(raw[i - 1]))
        }
    }

    /// Where `query`'s characters are in `key`, in order, each as early as it can be.
    private static func subsequence(_ query: [UInt8], in key: [UInt8]) -> [Int]? {
        var at: [Int] = [], i = 0
        for q in query {
            while i < key.count, key[i] != q { i += 1 }
            guard i < key.count else { return nil }
            at.append(i); i += 1
        }
        return at
    }

    private static func lower(_ b: UInt8) -> UInt8 { (65...90).contains(b) ? b + 32 : b }
}

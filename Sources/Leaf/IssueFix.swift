import Foundation

/// A fix for an issue: one line of its file rewritten.
struct IssueFix: Equatable {
    /// 1-based.
    let number: Int
    let line: String
    /// What it puts in, to choose it by: the name, or the edited text around the change.
    let label: String
}

/// The names a typeset project knows: the commands and environments of its preamble and of every
/// file TeX read, its labels, its citation keys, and its files.
struct ProjectNames {
    enum Kind { case command, environment, label, citation, file }
    private var names: [Kind: Set<String>] = [:]

    /// From the last typeset of `main` (its `.fls` and `.aux` in `build`) and the files in `root`.
    static func scan(root: URL, build: URL, main: String) async -> ProjectNames {
        var known = ProjectNames()
        let stem = (main as NSString).deletingPathExtension
        let fls = (try? String(contentsOf: build.appendingPathComponent(stem + ".fls"), encoding: .utf8)) ?? ""
        let project = Self.files(in: root)

        // Everything TeX read, and the LaTeX kernel, which comes preloaded in its format.
        var sources = Set(fls.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("INPUT ") else { return nil }
            let path = String(line.dropFirst(6))
            return ["sty", "cls", "tex", "def", "ltx", "clo", "cfg"].contains((path as NSString).pathExtension) ? path : nil
        }.map { $0.hasPrefix("/") ? $0 : root.appendingPathComponent($0).path })
        sources.formUnion(await kernel())
        for path in sources {
            guard let text = read(path) else { continue }
            known.names[.command, default: []].formUnion(captures(commandDefinition, in: text))
            known.names[.environment, default: []].formUnion(captures(environmentDefinition, in: text))
        }
        // An environment is also any pair \foo, \endfoo.
        let commands = known.names[.command] ?? []
        known.names[.environment, default: []].formUnion(commands.filter { commands.contains("end" + $0) })
        known.names[.command, default: []].formUnion(primitives)

        let aux = (try? FileManager.default.contentsOfDirectory(atPath: build.path))?.filter { $0.hasSuffix(".aux") } ?? []
        for file in aux { known.names[.label, default: []].formUnion(captures(label, in: read(build.appendingPathComponent(file).path) ?? "")) }
        for file in project {
            let ext = (file as NSString).pathExtension
            guard ext == "bib" || ext == "tex", let text = read(root.appendingPathComponent(file).path) else { continue }
            known.names[.citation, default: []].formUnion(captures(ext == "bib" ? bibEntry : bibItem, in: text))
        }
        known.names[.file] = Set(project + project.map { ($0 as NSString).deletingPathExtension })
            .union(await packages())
        return known
    }

    func contains(_ name: String, _ kind: Kind) -> Bool { names[kind]?.contains(name) == true }

    /// The known names of `kind` closest to `name`, all equally close: a typo or two away, depending
    /// on its length. Internal names (with @) only for an internal name.
    func nearest(_ name: String, _ kind: Kind) -> [String] {
        let allowed = name.count <= 4 ? 1 : name.count <= 10 ? 2 : 3
        let internalToo = name.contains("@")
        var best: [(Int, String)] = []
        for candidate in names[kind] ?? [] where candidate != name && (internalToo || !candidate.contains("@"))
            && abs(candidate.count - name.count) <= allowed {
            let d = Self.distance(name, candidate)
            if d <= allowed { best.append((d, candidate)) }
        }
        guard let closest = best.map(\.0).min() else { return [] }
        return best.filter { $0.0 == closest }.map(\.1).sorted()
    }

    /// Optimal string alignment distance: insertions, deletions, substitutions and swaps of two
    /// neighbours, each counting one.
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
            }
        }
        return d[a.count][b.count]
    }

    // MARK: Reading

    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    /// `\def\foo`, `\newcommand{\foo}`, `\DeclareMathOperator{\foo}`, `\let\foo`, …
    private static let commandDefinition = re(
        #"\\(?:[egx]?def|let|(?:re)?newcommand\*?|providecommand\*?|DeclareRobustCommand\*?|(?:New|Renew|Provide|Declare)(?:Expandable)?DocumentCommand|DeclareMathOperator\*?|DeclareMath(?:Symbol|Delimiter|Accent|Radical|Alphabet)|DeclareText(?:Symbol|Command|Accent|CompositeCommand)(?:Default)?|DeclareSymbolFontAlphabet|DeclareOldFontCommand|DeclarePairedDelimiter[XP]*|(?:math)?chardef|countdef|dimendef|skipdef|toksdef|new(?:count|dimen|skip|muskip|toks|length|box|savebox|if))\s*\{?\s*\\([A-Za-z@]+)"#)
    /// `\newenvironment{foo}`, `\newtheorem{foo}`, `\NewDocumentEnvironment{foo}`, …
    private static let environmentDefinition = re(
        #"\\(?:(?:re)?newenvironment|(?:New|Renew|Provide|Declare)DocumentEnvironment|newtheorem\*?|declaretheorem|newmdenv|newtcolorbox|newfloat|DeclareFloatingEnvironment)\s*(?:\[[^\]]*\])?\s*\{([A-Za-z@*]+)\}"#)
    private static let label = re(#"\\newlabel\{([^}]+)\}"#)
    private static let bibEntry = re(#"@(?!(?i:string|comment|preamble)\b)\w+\s*[{(]\s*([^,\s{}()]+)\s*,"#)
    private static let bibItem = re(#"\\bibitem\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)

    private static func captures(_ re: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private static func read(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? (try? String(contentsOfFile: path, encoding: .isoLatin1))
    }

    /// The project's files, relative to it, without Leaf's own.
    private static func files(in root: URL) -> [String] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(atPath: root.path) else { return [] }
        var files: [String] = []
        while let path = walk.nextObject() as? String {
            if path.hasPrefix(".") || path.contains("/.") { walk.skipDescendants(); continue }
            if walk.fileAttributes?[.type] as? FileAttributeType == .typeRegular { files.append(path) }
        }
        return files
    }

    // MARK: The TeX installation (read once)

    private static func kpsewhich(_ args: [String]) async -> [String] {
        await Shell.run("kpsewhich", args, cwd: FileManager.default.temporaryDirectory).stdout
            .split(separator: "\n").map(String.init)
    }

    /// The LaTeX kernel's sources: what every format has preloaded.
    private static func kernel() async -> [String] {
        if let kernelFiles { return kernelFiles }
        kernelFiles = await kpsewhich(["latex.ltx", "fontmath.ltx", "fonttext.ltx", "ltluatex.tex"])
        return kernelFiles!
    }
    nonisolated(unsafe) private static var kernelFiles: [String]?

    /// The names of the installation's packages and classes, from its file database.
    private static func packages() async -> Set<String> {
        if let packageFiles { return packageFiles }
        var found = Set<String>()
        for tree in await kpsewhich(["-var-value=TEXMFDIST"]) {
            for line in read(tree + "/ls-R")?.split(separator: "\n") ?? [] where line.hasSuffix(".sty") || line.hasSuffix(".cls") {
                found.insert(String(line))
                found.insert(String(line.dropLast(4)))
            }
        }
        packageFiles = found
        return found
    }
    nonisolated(unsafe) private static var packageFiles: Set<String>?

    /// TeX's own commands, which no file defines.
    private static let primitives = Set("""
        above abovedisplayshortskip abovedisplayskip abovewithdelims accent adjdemerits advance afterassignment \
        aftergroup atop atopwithdelims badness baselineskip batchmode begingroup belowdisplayshortskip \
        belowdisplayskip binoppenalty botmark box boxmaxdepth brokenpenalty catcode char chardef cleaders closein \
        closeout clubpenalty copy count countdef cr crcr csname day deadcycles def defaulthyphenchar \
        defaultskewchar delcode delimiter delimiterfactor delimitershortfall dimen dimendef discretionary \
        displayindent displaylimits displaystyle displaywidowpenalty displaywidth divide doublehyphendemerits dp \
        dump edef else emergencystretch end endcsname endgroup endinput endlinechar eqno errhelp errmessage \
        errorcontextlines errorstopmode escapechar everycr everydisplay everyhbox everyjob everymath everypar \
        everyvbox exhyphenpenalty expandafter fam fi finalhyphendemerits firstmark floatingpenalty font fontdimen \
        fontname futurelet gdef global globaldefs halign hangafter hangindent hbadness hbox hfil hfill hfilneg \
        hfuzz hoffset holdinginserts hrule hsize hskip hss ht hyphenation hyphenchar hyphenpenalty if ifcase \
        ifcat ifdim ifeof iffalse ifhbox ifhmode ifinner ifmmode ifnum ifodd iftrue ifvbox ifvmode ifvoid ifx \
        ignorespaces immediate indent input inputlineno insert insertpenalties interlinepenalty jobname kern \
        language lastbox lastkern lastpenalty lastskip lccode leaders left lefthyphenmin leftskip leqno let \
        limits linepenalty lineskip lineskiplimit long looseness lower lowercase mag mark mathaccent mathbin \
        mathchar mathchardef mathchoice mathclose mathcode mathinner mathop mathopen mathord mathpunct mathrel \
        mathsurround maxdeadcycles maxdepth meaning medmuskip message middle mkern month moveleft moveright \
        mskip multiply muskip muskipdef newlinechar noalign noboundary noexpand noindent nolimits nonscript \
        nonstopmode nulldelimiterspace nullfont number omit openin openout or outer output outputpenalty over \
        overfullrule overline overwithdelims pagedepth pagefilllstretch pagefillstretch pagefilstretch \
        pagegoal pageshrink pagestretch pagetotal par parfillskip parindent parshape parskip patterns pausing \
        penalty postdisplaypenalty predisplaypenalty predisplaysize pretolerance prevdepth prevgraf radical \
        raise read relax relpenalty right righthyphenmin rightskip romannumeral scriptfont scriptscriptfont \
        scriptscriptstyle scriptspace scriptstyle scrollmode setbox setlanguage sfcode shipout show showbox \
        showboxbreadth showboxdepth showlists showthe skewchar skip skipdef spacefactor spaceskip span special \
        splitbotmark splitfirstmark splitmaxdepth splittopskip string tabskip textfont textstyle the thickmuskip \
        thinmuskip time toks toksdef tolerance topmark topskip tracingcommands tracinglostchars \
        tracingmacros tracingonline tracingoutput tracingpages tracingparagraphs tracingrestores tracingstats \
        uccode uchyph underline unhbox unhcopy unkern unpenalty unskip unvbox unvcopy uppercase vadjust valign \
        vbadness vbox vcenter vfil vfill vfilneg vfuzz voffset vrule vsize vskip vsplit vss vtop wd \
        widowpenalty write xdef xleaders xspaceskip year
        """.split(separator: " ").map { String($0) })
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
        let m = issue.message
        let ns = m as NSString
        if let env = environment.firstMatch(in: m, range: NSRange(location: 0, length: ns.length)) {
            return (ns.substring(with: env.range(at: env.range(at: 1).location != NSNotFound ? 1 : 2)), .environment)
        }
        let kinds: [(String, ProjectNames.Kind)] = [("Undefined control sequence", .command), ("Citation ", .citation),
                                                    ("Reference ", .label), ("File ", .file)]
        guard let kind = kinds.first(where: { m.hasPrefix($0.0) })?.1 else { return nil }
        // The token is the name itself: the control sequence, or the term the message quotes.
        return kind == .command ? (token.hasPrefix("\\") ? (String(token.dropFirst()), kind) : nil) : (token, kind)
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
        if let wrap = scan.chunk(around: spot) {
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

    private static let dollar = UInt16(UInt8(ascii: "$")), open = UInt16(UInt8(ascii: "{")), close = UInt16(UInt8(ascii: "}"))

    /// The changed part of a line, with a little around it.
    private static func excerpt(of new: String, from old: String) -> String {
        let n = Array(new), o = Array(old)
        let head = zip(n, o).prefix { $0 == $1 }.count
        let tail = zip(n.reversed(), o.reversed()).prefix { $0 == $1 }.count
        let from = max(0, head - 14), to = min(n.count, max(head + 1, n.count - tail) + 14)
        return (from > 0 ? "…" : "") + String(n[from..<to]).trimmingCharacters(in: .whitespaces) + (to < n.count ? "…" : "")
    }

    /// A paragraph read as TeX reads its delimiters: `\$`, `\{`, `\}` and comments don't count.
    private struct Scan {
        /// Where a delimiter could go: between tokens, outside comments.
        var boundaries: [Int] = []
        /// Those without a partner.
        var unmatched: [Int] = []
        var balanced: Bool { unmatched.isEmpty }
        private let text: [UInt16]

        init(_ text: [UInt16]) {
            self.text = text
            var i = 0, opens: [Int] = [], math: Int?
            func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 64 }
            while i < text.count {
                boundaries.append(i)
                let c = text[i]
                switch c {
                case 92:                                                    // \: a command
                    i += 1
                    if i < text.count, isLetter(text[i]) { while i < text.count, isLetter(text[i]) { i += 1 } } else { i += 1 }
                    continue
                case 37:                                                    // %: to the end of the line
                    while i < text.count, text[i] != 10 { i += 1 }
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

        static func space(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 }

        /// How many words of two or more letters, not commands, are in math.
        static func proseInMath(_ text: [UInt16]) -> Int {
            var count = 0, math = false, i = 0
            func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
            while i < text.count {
                let c = text[i]
                if c == 92 { i += 2; while i < text.count, isLetter(text[i]) { i += 1 }; continue }
                if c == 37 { while i < text.count, text[i] != 10 { i += 1 }; continue }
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

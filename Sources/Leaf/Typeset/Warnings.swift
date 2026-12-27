import Foundation

/// The project's files, as an issue is pinned to its place in them: each read and split once,
/// however many issues it has.
final class ProjectSources {
    let root: URL
    /// The main file, relative to the project.
    let main: String
    private var read: [String: [String]?] = [:]
    /// Every file of the project, listed when first asked for.
    private lazy var files = Snapshot.listFiles(root).sorted()

    init(root: URL, main: String) { (self.root, self.main) = (root, main) }

    func lines(_ file: String) -> [String]? {
        if let known = read[file] { return known }
        let lines = String(textFile: root.appendingPathComponent(file))?.components(separatedBy: "\n")
        read[file] = .some(lines)
        return lines
    }

    /// The project's files with one of `extensions`.
    func paths(_ extensions: Set<String>) -> [String] { files.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) } }

    struct Place { let file: String, line: Int, span: NSRange }

    /// Where `pattern` (its first group, if it has one) is outside comments: in `file` if given,
    /// else in the main file, then the others with one of `extensions`.
    func places(of pattern: String, in file: String? = nil, extensions: Set<String> = ["tex"], upTo limit: Int = 1) -> [Place] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let list = file.map { [$0] } ?? [main].filter { extensions.contains(($0 as NSString).pathExtension) }
            + files.filter { $0 != main && extensions.contains(($0 as NSString).pathExtension.lowercased()) }
        var found: [Place] = []
        for f in list {
            for (k, line) in (lines(f) ?? []).enumerated() {
                for m in re.matches(in: TeXChar.uncommented(line), range: NSRange(location: 0, length: (line as NSString).length)) {
                    found.append(Place(file: f, line: k + 1, span: m.range(at: m.numberOfRanges > 1 ? 1 : 0)))
                    if found.count == limit { return found }
                }
            }
        }
        return found
    }

    /// The entry `key` in the project's .bib files.
    func entry(_ key: String) -> Place? {
        places(of: #"^\s*@\w+\s*[{(]\s*("# + NSRegularExpression.escapedPattern(for: key) + #")\s*,"#, extensions: ["bib"]).first
    }
}

/// Warnings, and errors about packages, that Leaf knows the meaning of: each said for what it is about, pinned to the place that
/// makes it (TeX often names none), and with the edits that clear it. One entry of `rules` a kind.
enum Warnings {
    /// What a rule matched, and where.
    struct Match {
        /// The groups of the rule's pattern, from 1; index 0 is all of it.
        let groups: [String]
        let issue: CompileIssue
        subscript(i: Int) -> String { groups[i] }
        var quoted: String { NSRegularExpression.escapedPattern(for: groups[1]) }
    }

    /// A file as it reads now, to write a fix in.
    struct Source {
        let main: (file: String, text: String)
        /// The issue's file: enough lines of it around `number`, its line.
        let lines: [String], number: Int
        var line: String { lines[number - 1] }

        /// The issue's line rewritten.
        func rewritten(_ new: String, _ action: String, _ label: String) -> [IssueFix] {
            new == line ? [] : [IssueFix(number: number, line: new, action: action, label: label)]
        }
        /// The main file's text as `change` makes it.
        func rewriting(_ action: String, _ label: String, _ change: (Preamble) -> String?) -> [IssueFix] {
            change(Preamble(main.text)).flatMap { IssueFix.rewriting(main.file, from: main.text, to: $0, action: action, label: label) }.map { [$0] } ?? []
        }
        /// A line added to the preamble.
        func adding(_ line: String, label: String? = nil, first: Bool = false) -> [IssueFix] {
            Preamble.adding(line, to: main.text, first: first)
                .map { [IssueFix(file: main.file, number: $0.number, line: $0.line, action: "Add", label: label ?? line)] } ?? []
        }
    }

    struct Rule {
        let pattern: NSRegularExpression
        /// One issue for a line, whatever each message names.
        let once: Bool
        /// The message in plain words; nil: TeX's own.
        let says: (Match) -> String?
        /// Where it is, if the log doesn't say, or says less than Leaf can find.
        let place: (Match, ProjectSources) -> ProjectSources.Place?
        /// Fixes by kind, as `BoxFixes.candidates`.
        let fixes: (Match, Source) -> [[IssueFix]]

        init(_ pattern: String, once: Bool = false, says: @escaping (Match) -> String? = { _ in nil },
             place: @escaping (Match, ProjectSources) -> ProjectSources.Place? = { _, _ in nil },
             fixes: @escaping (Match, Source) -> [[IssueFix]] = { _, _ in [] }) {
            self.pattern = try! NSRegularExpression(pattern: pattern)
            (self.once, self.says, self.place, self.fixes) = (once, says, place, fixes)
        }
    }

    /// Sums up warnings that are listed one by one, or is about the pass itself.
    private static let summaries = try! NSRegularExpression(
        pattern: #"^(?:natbib: )?(?:There were (?:undefined|multiply-defined)|(?:Label|Citation)\(s\) may have changed)|^Size substitutions with differences|^Some font shapes were not available|^rerunfilecheck: |^\\pdfdraftmode enabled"#)

    static func isSummary(_ issue: CompileIssue) -> Bool { match(summaries, issue.message) != nil }

    static func located(_ issue: CompileIssue, in sources: ProjectSources) -> CompileIssue {
        guard let (rule, m) = rule(for: issue) else { return issue }
        var issue = issue
        issue.said = issue.message
        if let says = rule.says(m) { issue.message = says }
        if let p = rule.place(m, sources) {
            (issue.file, issue.line, issue.span) = (p.file, p.line, p.span)
            issue.token = sources.lines(p.file).map { ($0[p.line - 1] as NSString).substring(with: p.span) }
        }
        return issue
    }

    /// Whether `a` and `b` are one warning said twice.
    static func same(_ a: CompileIssue, _ b: CompileIssue) -> Bool {
        guard a.severity == .warning, b.severity == .warning, (a.file, a.line) == (b.file, b.line), a.line > 0 else { return false }
        guard let r = rule(for: a)?.0, r.once, let q = rule(for: b)?.0 else { return a.message == b.message }
        return r.pattern === q.pattern
    }

    static func candidates(for issue: CompileIssue, lines: [String], number: Int, main: (file: String, text: String)) -> [[IssueFix]] {
        guard lines.indices.contains(number - 1), let (rule, m) = rule(for: issue) else { return [] }
        return rule.fixes(m, Source(main: main, lines: lines, number: number)).filter { !$0.isEmpty }
    }

    private static func rule(for issue: CompileIssue) -> (Rule, Match)? {
        guard issue.severity != .layout else { return nil }
        return rules.lazy.compactMap { r in match(r.pattern, issue.said ?? issue.message).map { (r, Match(groups: $0, issue: issue)) } }.first
    }

    private static func match(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    private static func replacing(_ pattern: String, in s: String, with template: String) -> String {
        try! NSRegularExpression(pattern: pattern).stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    /// Where the project last loads `package`.
    private static func loading(_ package: String, _ sources: ProjectSources) -> ProjectSources.Place? {
        let name = NSRegularExpression.escapedPattern(for: package)
        return sources.places(of: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{(?:[^}]*,)?\s*"# + name + #"\s*(?:,[^}]*)?\}"#, extensions: ["tex", "sty", "cls"], upTo: .max).last
    }

    /// The package that defines the command an error is about.
    private static func package(for m: Match) -> String? { m.issue.token.flatMap { $0.hasPrefix("\\") ? Preamble.packages[String($0.dropFirst())] : nil } }

    // MARK: The rules

    private static let rules: [Rule] = [
        // Floats and pages
        Rule(#"^“(!?)h” float specifier changed to"#,
             says: { "A float placed only “\($0[1])h” (here) didn't fit there and moved" },
             place: { m, s in s.places(of: #"\\begin\{\w+\*?\}(\[\#(m[1])h\])"#).first },
             fixes: { _, s in [s.rewritten(replacing(#"(\\begin\{\w+\*?\}\[!?)h\]"#, in: s.line, with: "$1htbp]"), "Let it go to a page's top or bottom too:", "htbp")] }),
        Rule(#"^fancyhdr: \\headheight is too small \(([\d.]+)pt\).*?at least ([\d.]+)pt"#,
             says: { "The page header needs \($0[2]) pt of height and has \($0[1]) pt" },
             place: { _, s in s.places(of: #"\\usepackage(?:\[[^\]]*\])?\{[^}]*fancyhdr[^}]*\}"#).first },
             fixes: { m, s in [s.adding("\\setlength{\\headheight}{\(String(format: "%.1f", ((Double(m[2]) ?? 0) * 10).rounded(.up) / 10))pt}")] }),

        // The document's class and packages
        Rule(#"^Unused global option\(s\): \[([^\],]+)"#,
             says: { "No class or package knows the option “\($0[1])”" },
             place: { m, s in s.places(of: #"\\documentclass\[[^\]]*?(?<=[\[,\s])(\#(m.quoted))(?=[\],\s])"#, in: s.main).first },
             fixes: { m, s in
                 let near = classOptions.map { ($0, ProjectNames.distance($0, m[1])) }.filter { $0.1 <= max(1, m[1].count / 4) }.min { $0.1 < $1.1 }
                 let option = #"(?<=[\[,\s])\#(m.quoted)(?=[\],\s])"#
                 return [near.map { s.rewritten(replacing(option, in: s.line, with: $0.0), "Change it to", $0.0) } ?? [],
                         s.rewritten(replacing(#"\[\s*\]"#, in: replacing(option + #"\s*,\s*|,\s*"# + option + "|" + option, in: s.line, with: ""), with: ""), "Remove", m[1])]
             }),
        Rule(#"^revtex4-\d: No (type size|Society|journal) specified, using default (?:society )?(\w+)$"#,
             says: { "No \($0[1].lowercased()) is chosen, so REVTeX uses \($0[2])" },
             place: { _, s in s.places(of: #"\\documentclass"#, in: s.main).first },
             fixes: { m, s in
                 let option = m[1] == "type size" ? m[2] + "pt" : m[2]
                 return [s.rewritten(s.line.contains("\\documentclass[") ? s.line.replacingOccurrences(of: "\\documentclass[", with: "\\documentclass[\(option),")
                                     : s.line.replacingOccurrences(of: "\\documentclass", with: "\\documentclass[\(option)]"), "Say so with the option", option)]
             }),
        Rule(#"^inputenc: inputenc package ignored with utf8 based engines"#,
             place: { _, s in s.places(of: #"\\usepackage(?:\[[^\]]*\])?\{inputenc\}"#).first },
             fixes: { _, s in [s.rewritten(replacing(#"\\usepackage(?:\[[^\]]*\])?\{inputenc\}"#, in: s.line, with: ""), "Remove", "inputenc")] }),
        Rule(#"^No \\(author) given"#,
             says: { "\\maketitle has no \\\($0[1]) to print" },
             place: { _, s in s.places(of: #"\\maketitle(?![A-Za-z])"#).first },
             fixes: { m, s in [s.rewritten("\\\(m[1]){}\n" + s.line, "Leave it out on purpose:", "\\\(m[1]){}")] }),

        // A command of a package that isn't there
        Rule(#"^Undefined control sequence"#,
             says: { m in package(for: m).map { "\(m.issue.token!) is defined by the package “\($0)”, which isn't loaded" } },
             fixes: { m, s in
                 package(for: m).map { [s.adding(Preamble.loading($0))] } ?? []
             }),

        // Clashes between packages
        Rule(#"^Option clash for package ([^\s.]+)"#,
             says: { "“\($0[1])” is already loaded, with other options" },
             place: { m, s in loading(m[1], s) },
             fixes: { m, s in
                 let merged = s.rewriting("Load it once, with", "all options") { p in
                     let all = p.loads(of: m[1])
                     guard all.count == 2, let first = all.first, let second = all.last, first.names.count == 1 else { return nil }
                     let options = first.options + second.options.filter { !first.options.contains($0) }
                     // The later one first, so that the earlier one's place holds.
                     return Preamble(p.without(m[1], in: second)).replacing(first, with: Preamble.command([m[1]], options))
                 }
                 // Loaded by the class or another package first: its options have to come before that.
                 let passed = s.rewriting("Give its options sooner, with", "\\PassOptionsToPackage") { p in
                     guard let load = p.loads(of: m[1]).last, !load.options.isEmpty, load.names.count == 1 else { return nil }
                     return "\\PassOptionsToPackage{\(load.options.joined(separator: ","))}{\(m[1])}\n" + p.replacing(load, with: Preamble.command([m[1]], []))
                 }
                 return [merged + passed]
             }),
        Rule(#"^\w+: (\w+) must be loaded (after|before) (\w+)"#,
             says: { "“\($0[1])” has to be loaded \($0[2]) “\($0[3])”" },
             place: { m, s in loading(m[1], s) },
             fixes: { m, s in [s.rewriting("Load it", "\(m[2]) \(m[3])") { p in
                 guard let load = p.loads(of: m[1]).last else { return nil }
                 let rest = Preamble(p.without(m[1], in: load)), ns = rest.text as NSString, after = m[2] == "after"
                 guard let other = after ? rest.loads(of: m[3]).last : rest.loads(of: m[3]).first else { return nil }
                 let own = Preamble.command([m[1]], load.names.count == 1 ? load.options : [])
                 return ns.replacingCharacters(in: NSRange(location: after ? NSMaxRange(other.range) : other.range.location, length: 0), with: after ? "\n" + own : own + "\n")
             }] }),
        Rule(#"^natbib: The “cite” package should not be used"#,
             says: { _ in "“natbib” replaces “cite”, and they shouldn't be used together" },
             place: { _, s in loading("cite", s) },
             fixes: { _, s in [s.rewriting("Remove cite, and give natbib the option", "sort&compress") { p in
                 guard let natbib = p.loads(of: "natbib").last, natbib.names.count == 1 else { return nil }
                 let options = natbib.options.filter { !$0.hasPrefix("sort") } + ["sort&compress"]
                 let rest = Preamble(p.replacing(natbib, with: Preamble.command(["natbib"], options)))
                 return rest.loads(of: "cite").last.map { rest.without("cite", in: $0) }
             }] }),
        Rule(#"^siunitx: Detected the “physics” package"#,
             says: { _ in "“physics” and “siunitx” both define \\qty, and the one from “physics” is used. For a number with its unit, write \\SI" },
             place: { _, s in loading("siunitx", s) }),
        Rule(#"^Command \\(\w+) already defined"#,
             says: { m in
                 let package = ((m.issue.file as NSString).lastPathComponent as NSString).deletingPathExtension
                 return m.issue.isInProject ? "\\\(m[1]) already exists" : "“\(package)” defines \\\(m[1]), which already exists"
             },
             place: { m, s in m.issue.isInProject ? nil : loading(((m.issue.file as NSString).lastPathComponent as NSString).deletingPathExtension, s) },
             fixes: { m, s in
                 if s.line.contains("\\newcommand") {
                     let definition = #"\\newcommand(?=\*?\s*\{?\s*\\\#(m.quoted)(?![A-Za-z]))"#
                     return [("Use yours instead, with", "renewcommand"), ("Keep the one there is, with", "providecommand")].map { action, name in
                         s.rewritten(replacing(definition, in: s.line, with: #"\\\#(name)"#), action, "\\" + name)
                     }
                 }
                 return s.line.contains("\\usepackage") ? [s.rewritten("\\let\\\(m[1])\\relax\n" + s.line, "Let this package's replace it, with", "\\let\\\(m[1])\\relax")] : []
             }),

        // Links and bookmarks
        Rule(#"^hyperref: Token not allowed in a PDF string"#, once: true,
             says: { _ in "This heading has math or commands that a PDF bookmark can't show" },
             place: { m, s in s.places(of: #"(\$[^$]+\$|\\\([^)]*\\\))"#, in: m.issue.file, upTo: .max).first { $0.line == m.issue.line } },
             fixes: { _, s in
                 // Each formula with what its bookmark says: as symbols, or in letters.
                 func wrapped(_ plain: (String) -> String) -> String {
                     let line = s.line as NSString, out = NSMutableString(string: s.line)
                     for m in try! NSRegularExpression(pattern: #"(?<!\\)\$[^$]+(?<!\\)\$"#).matches(in: s.line, range: NSRange(location: 0, length: line.length)).reversed() {
                         let math = line.substring(with: m.range)
                         out.replaceCharacters(in: m.range, with: "\\texorpdfstring{\(math)}{\(plain(math))}")
                     }
                     return out as String
                 }
                 let shown = { TeXOutline.plain(replacing(#"\\(?:hat|bar|tilde|vec|dot)(?![A-Za-z])"#, in: $0, with: "")) }
                 let letters = { TeXOutline.plain(replacing(#"\\([A-Za-z]+)"#, in: $0, with: "$1 ")).filter(\.isASCII).filter { !"\\^_#&%".contains($0) } }
                 return [[shown, letters].flatMap { s.rewritten(wrapped($0), "Give the bookmark plain text with", "\\texorpdfstring") }]
             }),
        Rule(#"destination with the same identifier \(name\{?(\w+)([^)}]*)"#, once: true,
             says: { "Two places share the link name “\($0[1])\($0[2])”, so links may go to the wrong one" },
             place: { _, s in s.places(of: #"\\usepackage(?:\[[^\]]*\])?\{[^}]*hyperref[^}]*\}"#).first },
             fixes: { m, s in
                 let page = s.adding("\\hypersetup{pageanchor=false}"), counter = s.adding("\\hypersetup{hypertexnames=false}")
                 return [m[1] == "page" ? page + counter : counter]
             }),
        Rule(#"^Label “(.+)” multiply defined$"#,
             says: { "Label “\($0[1])” is defined more than once, so its references may point to the wrong one" },
             place: { m, s in s.places(of: #"\\label\{(\#(m.quoted))\}"#, upTo: 2).last }),

        // Math and fonts
        Rule(#"^amsmath: Foreign command \\over;"#,
             says: { _ in "\\over spaces fractions wrongly with amsmath" },
             place: { m, s in s.places(of: #"\\over(?![A-Za-z])"#, in: m.issue.file, upTo: .max).last { $0.line <= m.issue.line } },
             fixes: { _, s in
                 let text = s.line as NSString
                 // The group that holds it: what is before is over what is after.
                 func fraction(_ atoms: [TeXAtom]) -> String? {
                     for a in atoms where a.isGroup {
                         if let k = a.children.firstIndex(where: { $0.command == "over" }) {
                             let over = a.children[k].range, inside = a.inner
                             let trimmed = { (r: NSRange) in text.substring(with: r).trimmingCharacters(in: .whitespaces) }
                             let new = "\\frac{" + trimmed(NSRange(location: inside.location, length: over.location - inside.location)) + "}{"
                                 + trimmed(NSRange(location: NSMaxRange(over), length: NSMaxRange(inside) - NSMaxRange(over))) + "}"
                             return text.replacingCharacters(in: a.range, with: new)
                         }
                         if let found = fraction(a.children) { return found }
                     }
                     return nil
                 }
                 return [fraction(TeXAtom.read(s.line)).map { s.rewritten($0, "Write it with", "\\frac") } ?? []]
             }),
        Rule(#"^Font shape “([^”]+)” in size <([\d.]+)> not available.*?size <([\d.]+)> substituted"#, once: true,
             says: { "The font has no \($0[2]) pt size, so \($0[3]) pt is used" },
             fixes: { _, s in [s.adding("\\usepackage{fix-cm}", label: "fix-cm") + s.adding("\\usepackage{lmodern}", label: "lmodern") + s.adding("\\usepackage{anyfontsize}", label: "anyfontsize")] }),
        Rule(#"^Font shape “(\w+)/(\w+)/(\w+)/(\w+)” undefined"#, once: true,
             says: { m in
                 let names = ["bx": "bold", "b": "bold", "sc": "small caps", "it": "italic", "sl": "slanted", "n": "", "m": ""]
                 let shape = [names[m[3]] ?? m[3], names[m[4]] ?? m[4]].filter { !$0.isEmpty }.joined(separator: " ")
                 return shape.isEmpty ? "The font “\(m[2])” isn't available, so another is used" : "The font has no \(shape), so another shape is used"
             },
             fixes: { _, s in [s.adding("\\usepackage{lmodern}", label: "lmodern") + s.adding("\\usepackage{bold-extra}", label: "bold-extra")] }),
        Rule(#"^“(.)” is missing from the PDF"#,
             place: { m, s in s.places(of: m.quoted, in: m.issue.file.isEmpty ? nil : m.issue.file).first ?? s.places(of: m.quoted).first ?? s.places(of: m.quoted, extensions: ["bib"]).first },
             fixes: { m, s in
                 guard let name = TeXOutline.symbols.first(where: { $0.value == m[1] && $0.key != "varepsilon" })?.key else { return [] }
                 return [s.rewritten(s.line.replacingOccurrences(of: m[1], with: "\\ensuremath{\\\(name)}"), "Write it as", "\\ensuremath{\\\(name)}")]
             }),

        // Pictures
        Rule(#"file (?:\./)?([^)]+)\): PDF inclusion: found PDF version <([\d.]+)>, but at most version <([\d.]+)> allowed"#,
             says: { "\($0[1]) is PDF \($0[2]), newer than the PDF \($0[3]) this project makes" },
             place: { m, s in s.places(of: #"\\includegraphics\*?(?:\[[^\]]*\])?\{([^}]*\#(NSRegularExpression.escapedPattern(for: ((m[1] as NSString).lastPathComponent as NSString).deletingPathExtension))[^}]*)\}"#).first },
             fixes: { m, s in
                 let minor = m[2].split(separator: ".").last.map(String.init) ?? "7"
                 return m[2].hasPrefix("1.") ? [s.adding("\\pdfminorversion=\(minor)", first: true)] : []
             }),
        Rule(#"PDF inclusion: multiple pdfs with page group included in a single page"#,
             says: { _ in "Two transparent pictures share a page, which is almost always harmless" },
             place: { _, s in s.places(of: #"\\usepackage(?:\[[^\]]*\])?\{[^}]*graphicx[^}]*\}"#).first },
             fixes: { _, s in [s.adding("\\pdfsuppresswarningpagegroup=1")] }),

        // Anything else a package says without naming a line of the project: where it is loaded.
        Rule(#"^(\w[\w-]*): "#, place: { m, s in m.issue.isInProject && m.issue.line > 0 ? nil : loading(m[1], s) }),
    ]

    private static let classOptions = ["10pt", "11pt", "12pt", "a4paper", "a5paper", "letterpaper", "legalpaper", "landscape", "onecolumn", "twocolumn", "oneside",
                                       "twoside", "openany", "openright", "titlepage", "notitlepage", "draft", "final", "fleqn", "leqno", "reprint", "preprint",
                                       "superscriptaddress", "groupedaddress", "nofootinbib", "showpacs", "showkeys", "longbibliography", "floatfix",
                                       "amsmath", "amssymb", "aps", "prl", "pra", "prb", "prc", "prd", "pre", "prx", "rmp", "hidelinks", "colorlinks"]
}

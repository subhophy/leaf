import Foundation

/// The names a project knows: the commands and environments of every file TeX read and of the
/// project's own sources, its labels, its citation keys, the installation's packages and classes,
/// and its files, each with a few words about it. Completion offers them; issue cards fix a
/// misspelt name with them (`NameFixes`).
///
/// Made in layers that `NameIndex` keeps current: one from the last typeset (`typeset`), one per
/// project source (`source`), merged with `merge`.
struct ProjectNames: Sendable {
    enum Kind: Sendable, CaseIterable { case command, environment, label, citation, package, documentClass, file }

    /// What is known about a name; any part may be empty.
    struct About: Sendable, Equatable {
        /// A label's counter (equation, section, figure, …) and its number at the last typeset.
        var counter = "", number = ""
        /// Where a command or environment is defined; a label's title; a reference's authors, year and title.
        var text = ""

        /// `self`, with what it lacks taken from `other`.
        func filled(from other: About) -> About {
            About(counter: counter.isEmpty ? other.counter : counter, number: number.isEmpty ? other.number : number,
                  text: text.isEmpty ? other.text : text)
        }

        /// One line: "Equation 2 · H = …", "Section 1 · Ladder operators", "amsmath".
        var summary: String {
            let head = [counter.isEmpty ? "" : counter.prefix(1).uppercased() + counter.dropFirst(), number]
                .filter { !$0.isEmpty }.joined(separator: " ")
            return [head, text].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    private(set) var names: [Kind: [String: About]] = [:]
    /// How often the sources use each command and environment: a writer's own vocabulary comes first.
    private(set) var uses: [Kind: [String: Int]] = [:]
    /// The project's files, relative to it.
    private(set) var files: [String] = []

    func contains(_ name: String, _ kind: Kind) -> Bool { names[kind]?[name] != nil }
    func all(_ kind: Kind) -> [String: About] { names[kind] ?? [:] }

    private mutating func add(_ name: String, _ kind: Kind, _ about: About = About()) {
        guard !name.isEmpty else { return }
        names[kind, default: [:]][name] = names[kind]?[name].map { $0.filled(from: about) } ?? about
    }

    /// `other`'s names added to these; where both know a name, what these know comes first.
    mutating func merge(_ other: ProjectNames) {
        for (kind, list) in other.names { for (name, about) in list { add(name, kind, about) } }
        for (kind, counts) in other.uses { uses[kind, default: [:]].merge(counts, uniquingKeysWith: +) }
        files += other.files
    }

    // MARK: Fixing a misspelt name

    /// The known names of `kind` closest to `name`, all equally close: a typo or two away, depending
    /// on its length. Internal names (with @) only for an internal name.
    func nearest(_ name: String, _ kind: Kind) -> [String] {
        let allowed = name.count <= 4 ? 1 : name.count <= 10 ? 2 : 3
        let internalToo = name.contains("@")
        var best: [(Int, String)] = []
        for candidate in all(kind).keys where candidate != name && (internalToo || !candidate.contains("@"))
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

    // MARK: The last typeset

    /// What the last typeset of `main` read (its `.fls`) and wrote (the `.aux` files in `build`),
    /// with the LaTeX kernel, TeX's primitives, and the installation's packages and classes.
    static func typeset(build: URL, main: String) async -> ProjectNames {
        var known = ProjectNames()
        let stem = (main as NSString).deletingPathExtension
        let fls = read(build.appendingPathComponent(stem + ".fls").path) ?? ""
        let root = build.deletingLastPathComponent().deletingLastPathComponent()      // build is <root>/.leaf/build

        // Everything TeX read, and the LaTeX kernel, which comes preloaded in its format.
        let kernel = await kernel()
        var sources = Set(fls.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("INPUT ") else { return nil }
            let path = String(line.dropFirst(6))
            return ["sty", "cls", "tex", "def", "ltx", "clo", "cfg"].contains((path as NSString).pathExtension) ? path : nil
        }.map { $0.hasPrefix("/") ? $0 : root.appendingPathComponent($0).path })
        sources.formUnion(kernel)
        // TeX's and the kernel's first: a name the kernel defines and a package redefines is the kernel's.
        for name in primitives { known.add(name, .command, About(text: "TeX")) }
        for path in kernel.sorted() + sources.subtracting(kernel).sorted() {
            let origin = kernel.contains(path) ? "LaTeX" : ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let defined = definitions(in: path)
            for name in defined.commands { known.add(name, .command, About(text: origin)) }
            for name in defined.environments { known.add(name, .environment, About(text: origin)) }
        }
        // An environment is also any pair \foo, \endfoo.
        let commands = known.all(.command)
        for (name, about) in commands where commands["end" + name] != nil { known.add(name, .environment, about) }

        let aux = (try? FileManager.default.contentsOfDirectory(atPath: build.path))?.filter { $0.hasSuffix(".aux") } ?? []
        for file in aux.sorted() { known.addLabels(fromAux: read(build.appendingPathComponent(file).path) ?? "") }

        let installed = await installation()
        for name in installed.packages { known.add(name, .package) }
        for name in installed.classes { known.add(name, .documentClass) }
        for name in installed.packages.flatMap({ [$0, $0 + ".sty"] }) + installed.classes.flatMap({ [$0, $0 + ".cls"] }) {
            known.add(name, .file)
        }
        return known
    }

    /// `\newlabel{key}{{number}{page}{title}{anchor}{}}`: hyperref adds the title and an anchor
    /// that names the counter (`equation.2`). Keys with @ are packages' own (cleveref's `key@cref`).
    private mutating func addLabels(fromAux text: String) {
        let ns = text as NSString
        for m in Self.newlabel.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1))
            guard !key.contains("@") else { continue }
            let parts = Self.groups(in: ns, from: NSMaxRange(m.range) - 1).first.map { Self.groups(in: $0 as NSString, from: 0) } ?? []
            func part(_ i: Int) -> String { parts.indices.contains(i) ? Self.plain(parts[i]) : "" }
            let anchor = part(3)
            add(key, .label, About(counter: anchor.contains(".") ? String(anchor.prefix { $0 != "." }) : "",
                                    number: part(0), text: part(2)))
        }
    }

    // MARK: A project source

    /// The names one of the project's files defines: in a `.tex`, its commands, environments,
    /// labels (with what each is on) and `\bibitem`s, and how often it uses each command and
    /// environment; in a `.bib`, its entries.
    static func source(_ text: String, file: String) -> ProjectNames {
        var known = ProjectNames()
        known.files = [file]
        known.add(file, .file)
        known.add((file as NSString).deletingPathExtension, .file)
        switch (file as NSString).pathExtension.lowercased() {
        case "bib": known.addEntries(fromBib: text)
        case "tex", "sty", "cls", "ltx": known.addDefinitions(fromTeX: Self.uncommented(text), file: file)
        default: break
        }
        return known
    }

    private mutating func addDefinitions(fromTeX text: String, file: String) {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        let origin = file
        for name in Self.captures(Self.commandDefinition, in: text) { add(name, .command, About(text: origin)) }
        for name in Self.captures(Self.environmentDefinition, in: text) { add(name, .environment, About(text: origin)) }
        // \newtheorem{lemma}{Lemma}: its labels are lemmas.
        var theorems: [String: String] = [:]
        for m in Self.theorem.matches(in: text, range: all) {
            theorems[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2))
        }
        // \usepackage{a,b} and \documentclass{c}: the packages and class the project loads itself.
        for m in Self.loads.matches(in: text, range: all) {
            let kind: Kind = ns.substring(with: m.range(at: 1)) == "documentclass" ? .documentClass : .package
            for name in ns.substring(with: m.range(at: 2)).split(separator: ",") {
                uses[kind, default: [:]][name.trimmingCharacters(in: .whitespacesAndNewlines), default: 0] += 1
            }
        }
        for m in Self.commandUse.matches(in: text, range: all) { uses[.command, default: [:]][ns.substring(with: m.range(at: 1)), default: 0] += 1 }
        for m in Self.bibItem.matches(in: text, range: all) {
            add(ns.substring(with: m.range(at: 1)), .citation, About(text: Self.firstLine(ns, after: NSMaxRange(m.range))))
        }

        // Labels, each on the last thing that stepped a counter around it: an open numbered
        // environment (a display, a float with its caption, a theorem) or else the last heading.
        struct Open { let name: String, at: Int; var note: String; var caption = "" }
        var open: [Open] = [], heading: (level: String, title: String)?
        for m in Self.structure.matches(in: text, range: all) {
            let r = { (i: Int) in m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
            if !r(1).isEmpty {                                               // \begin, \end
                let name = r(2)
                if r(1) == "begin" {
                    uses[.environment, default: [:]][name, default: 0] += 1
                    let opt = r(3)
                    open.append(Open(name: name, at: m.range.location, note: opt.isEmpty ? Self.firstLine(ns, after: NSMaxRange(m.range)) : Self.plain(opt)))
                } else if let i = open.lastIndex(where: { $0.name == name }) {
                    open.removeSubrange(i...)
                }
            } else if !r(4).isEmpty {                                        // a heading
                heading = (level: r(4), title: Self.plain(Self.groups(in: ns, from: NSMaxRange(m.range) - 1).first ?? ""))
            } else if m.range(at: 5).location != NSNotFound {               // \caption
                if !open.isEmpty { open[open.count - 1].caption = Self.plain(Self.groups(in: ns, from: NSMaxRange(m.range) - 1).first ?? "") }
            } else {                                                         // \label
                let key = r(6)
                let base = { (env: String) in env.hasSuffix("*") ? String(env.dropLast()) : env }
                if let env = open.last(where: { Self.displays.contains(base($0.name)) || theorems[base($0.name)] != nil
                                                 || Self.floats.contains(base($0.name)) }) {
                    let name = base(env.name)
                    let counter = Self.displays.contains(name) ? "equation" : theorems[name] ?? name
                    // In a display, a label is on its own line's equation (an align has one per line).
                    let line = ns.lineRange(for: m.range)
                    let own = Self.displays.contains(name) && !NSLocationInRange(env.at, line)
                        ? Self.plain(ns.substring(with: line).replacingOccurrences(of: ns.substring(with: m.range), with: "")
                            .replacingOccurrences(of: "\\\\", with: "")) : ""
                    add(key, .label, About(counter: counter, text: !own.isEmpty ? own : env.caption.isEmpty ? env.note : env.caption))
                } else if let heading {
                    add(key, .label, About(counter: heading.level, text: heading.title))
                } else {
                    add(key, .label)
                }
            }
        }
    }

    /// Each entry's key, with its first author's surname, year and title.
    private mutating func addEntries(fromBib text: String) {
        let ns = text as NSString
        for m in Self.bibEntry.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: m.range(at: 1))
            let brace = (ns.substring(with: m.range) as NSString).range(of: "{").location
            let body = brace == NSNotFound ? "" : Self.groups(in: ns, from: m.range.location + brace).first ?? ""
            var fields: [String: String] = [:]
            let b = body as NSString
            for f in Self.bibField.matches(in: body, range: NSRange(location: 0, length: b.length)) {
                let start = NSMaxRange(f.range)
                guard start < b.length else { continue }
                let value: String
                switch b.character(at: start) {
                case 123: value = Self.groups(in: b, from: start).first ?? ""                         // {…}
                case 34: value = b.substring(from: start + 1).prefix { $0 != "\"" }.description       // "…"
                default: value = b.substring(from: start).prefix { $0 != "," && $0 != "\n" }.description
                }
                fields[b.substring(with: f.range(at: 1)).lowercased()] = Self.plain(value)
            }
            let people = (fields["author"] ?? fields["editor"] ?? "")
                .components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let surname = { (p: String) in p.contains(",") ? String(p.prefix { $0 != "," }) : p.components(separatedBy: " ").last ?? p }
            let who = people.count > 2 ? surname(people[0]) + " et al." : people.map(surname).joined(separator: " and ")
            let year = String((fields["year"] ?? fields["date"] ?? "").prefix(4))
            let head = [who, year].filter { !$0.isEmpty }.joined(separator: " ")
            add(key, .citation, About(text: [head, fields["title"] ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")))
        }
    }

    // MARK: Reading

    private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    /// `\def\foo`, `\newcommand{\foo}`, `\DeclareMathOperator{\foo}`, `\let\foo`, …
    private static let commandDefinition = re(
        #"\\(?:[egx]?def|let|(?:re)?newcommand\*?|providecommand\*?|DeclareRobustCommand\*?|(?:New|Renew|Provide|Declare)(?:Expandable)?DocumentCommand|DeclareMathOperator\*?|DeclareMath(?:Symbol|Delimiter|Accent|Radical|Alphabet)|DeclareText(?:Symbol|Command|Accent|CompositeCommand)(?:Default)?|DeclareSymbolFontAlphabet|DeclareOldFontCommand|DeclarePairedDelimiter[XP]*|(?:math)?chardef|countdef|dimendef|skipdef|toksdef|new(?:count|dimen|skip|muskip|toks|length|box|savebox|if))\s*\{?\s*\\([A-Za-z@]+)"#)
    /// `\newenvironment{foo}`, `\newtheorem{foo}`, `\NewDocumentEnvironment{foo}`, …
    private static let environmentDefinition = re(
        #"\\(?:(?:re)?newenvironment|(?:New|Renew|Provide|Declare)DocumentEnvironment|newtheorem\*?|declaretheorem|newmdenv|newtcolorbox|newfloat|DeclareFloatingEnvironment)\s*(?:\[[^\]]*\])?\s*\{([A-Za-z@*]+)\}"#)
    /// `\newtheorem{lemma}[theorem]{Lemma}`: the environment and what it is called.
    private static let theorem = re(#"\\newtheorem\*?\s*\{([^}]+)\}\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    private static let commandUse = re(#"\\([A-Za-z@]+)"#)
    private static let loads = re(#"\\(usepackage|RequirePackage|documentclass)\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    /// What a label belongs to: `\begin{x}[note]`/`\end{x}` (1–3), a heading (4), `\caption` (5), `\label{key}` (6).
    private static let structure = re(
        #"\\(begin|end)\s*\{([^}\n]+)\}(?:\[([^\]\n]*)\])?|\\(part|chapter|section|subsection|subsubsection|paragraph|subparagraph)\*?\s*(?:\[[^\]]*\])?\s*\{|\\(caption)\s*(?:\[[^\]]*\])?\s*\{|\\label\s*\{([^}]+)\}"#)
    private static let labelCommand = re(#"\\label\s*\{[^}]*\}"#)
    private static let newlabel = re(#"\\newlabel\{([^}]+)\}\{"#)
    private static let bibEntry = re(#"@(?!(?i:string|comment|preamble)\b)\w+\s*[{(]\s*([^,\s{}()]+)\s*,"#)
    private static let bibField = re(#"(?:^|[,\s])(\w+)\s*=\s*"#)
    private static let bibItem = re(#"\\bibitem\s*(?:\[[^\]]*\])?\s*\{([^}]+)\}"#)
    /// The environments that number equations, and floats, whose labels go with their caption.
    private static let displays: Set = ["equation", "align", "gather", "multline", "flalign", "alignat", "eqnarray", "subequations"]
    private static let floats: Set = ["figure", "table", "algorithm", "listing", "wrapfigure", "wraptable", "subfigure", "subtable"]

    private static func captures(_ re: NSRegularExpression, in text: String) -> [String] {
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    /// The brace groups that follow one another from `start` (a `{`), their contents without the braces.
    private static func groups(in ns: NSString, from start: Int) -> [String] {
        var out: [String] = [], i = start
        while i < ns.length, ns.character(at: i) == 123 {
            var depth = 0, j = i
            repeat {
                let c = ns.character(at: j)
                if c == 92 { j += 2; continue }
                if c == 123 { depth += 1 } else if c == 125 { depth -= 1 }
                j += 1
            } while j < ns.length && depth > 0
            guard depth == 0 else { break }
            out.append(ns.substring(with: NSRange(location: i + 1, length: j - i - 2)))
            i = j
        }
        return out
    }

    /// A title as one short line: no braces, no runs of spaces.
    private static func plain(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
    }

    /// The first line with text from `start` on (the rest of a line, else the next).
    private static func firstLine(_ ns: NSString, after start: Int) -> String {
        let rest = ns.substring(from: min(start, ns.length)).prefix(400)
        let lines = rest.split(separator: "\n").map { line in
            labelCommand.stringByReplacingMatches(in: String(line), range: NSRange(location: 0, length: line.utf16.count), withTemplate: "")
        }
        return plain(lines.first { !$0.allSatisfy(\.isWhitespace) } ?? "")
    }

    /// The text with each comment blanked out (same length, so positions hold).
    static func uncommented(_ text: String) -> String {
        guard text.contains("%") else { return text }
        var u = Array(text.utf16), i = 0
        while i < u.count {
            if u[i] == 92 { i += 2; continue }
            if u[i] == 37 { while i < u.count, u[i] != 10 { u[i] = 32; i += 1 }; continue }
            i += 1
        }
        return String(decoding: u, as: UTF16.self)
    }

    static func read(_ path: String) -> String? {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? (try? String(contentsOfFile: path, encoding: .isoLatin1))
    }

    /// The project's files, relative to it, without Leaf's own (or any hidden ones), with when each last changed.
    static func files(in root: URL) -> [(path: String, modified: Date)] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(atPath: root.path) else { return [] }
        var files: [(path: String, modified: Date)] = []
        while let path = walk.nextObject() as? String {
            if path.hasPrefix(".") || path.contains("/.") { walk.skipDescendants(); continue }
            if walk.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
                files.append((path: path, modified: walk.fileAttributes?[.modificationDate] as? Date ?? .distantPast))
            }
        }
        return files
    }

    // MARK: The TeX installation (each file read once)

    /// The commands and environments a file of the installation defines, read once per version of it.
    private static func definitions(in path: String) -> (commands: [String], environments: [String]) {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date ?? .distantPast
        if let hit = cache.withLock({ cache in cache.defined[path] }), hit.modified == modified { return hit.names }
        let text = read(path) ?? ""
        let names = (commands: captures(commandDefinition, in: text), environments: captures(environmentDefinition, in: text))
        cache.withLock { $0.defined[path] = (modified: modified, names: names) }
        return names
    }

    private static func kpsewhich(_ args: [String]) async -> [String] {
        await Shell.run("kpsewhich", args, cwd: FileManager.default.temporaryDirectory).stdout
            .split(separator: "\n").map(String.init)
    }

    /// The LaTeX kernel's sources: what every format has preloaded.
    private static func kernel() async -> Set<String> {
        if let hit = cache.withLock({ $0.kernel }) { return hit }
        let found = Set(await kpsewhich(["latex.ltx", "fontmath.ltx", "fonttext.ltx", "ltluatex.tex"]))
        cache.withLock { $0.kernel = found }
        return found
    }

    /// The names of the installation's packages and classes, from its file database.
    private static func installation() async -> (packages: Set<String>, classes: Set<String>) {
        if let hit = cache.withLock({ $0.installed }) { return hit }
        var found: (packages: Set<String>, classes: Set<String>) = ([], [])
        for tree in await kpsewhich(["-var-value=TEXMFDIST"]) {
            for line in read(tree + "/ls-R")?.split(separator: "\n") ?? [] {
                if line.hasSuffix(".sty") { found.packages.insert(String(line.dropLast(4))) }
                else if line.hasSuffix(".cls") { found.classes.insert(String(line.dropLast(4))) }
            }
        }
        cache.withLock { $0.installed = found }
        return found
    }

    private struct Cache {
        var kernel: Set<String>?
        var installed: (packages: Set<String>, classes: Set<String>)?
        var defined: [String: (modified: Date, names: (commands: [String], environments: [String]))] = [:]
    }
    private static let cache = Locked(Cache())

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

/// A value shared between threads, read and changed under a lock.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<T>(_ body: (inout Value) -> T) -> T { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

/// The names a project knows (see `ProjectNames`), kept current off the main thread: the last
/// typeset's, read again after each; each source's, read again when it changes on disk; and the
/// open file's, from the editor a moment after you stop typing. Each refresh rereads only what changed.
@MainActor
final class NameIndex {
    /// All the layers merged, and the same ready for completion.
    private(set) var names = ProjectNames()
    private(set) var completions = Completions(ProjectNames())

    private var root: URL?
    private var typeset = ProjectNames()
    private var sources: [String: (modified: Date, names: ProjectNames)] = [:]
    /// The open file as the editor has it, which may be ahead of the disk.
    private var live: (file: String, names: ProjectNames)?
    private var work: Task<Void, Never>?
    private var pendingEdit: Task<Void, Never>?

    /// Start over for the project in `root`.
    func open(_ root: URL?) {
        self.root = root
        typeset = ProjectNames(); sources = [:]; live = nil; steps = []
        names = ProjectNames(); completions = Completions(names)
    }

    /// After a typeset of `main`: read what it read and wrote, and the sources again.
    func typesetDone(main: String) {
        guard let root else { return }
        let build = root.appendingPathComponent(Compiler.buildDirName)
        refresh { $0.typeset = await ProjectNames.typeset(build: build, main: main) }
    }

    /// After files in the project changed on disk: read the changed sources again.
    func filesChanged() { refresh { _ in } }

    /// The open file's text, as you type: read again once you pause.
    func edited(_ file: URL, text: String) {
        guard let root else { return }
        pendingEdit?.cancel()
        pendingEdit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let rel = file.path(inside: root) else { return }
            let names = await Task.detached(priority: .utility) { ProjectNames.source(text, file: rel) }.value
            guard !Task.isCancelled, let self else { return }
            self.live = (rel, names)
            self.refresh { _ in }
        }
    }

    /// Waits for the refreshes asked for so far.
    func ready() async { while let work { await work.value } }

    /// Changes to the layers (made off the main thread) waiting for the next refresh.
    private var steps: [@Sendable (inout Layers) async -> Void] = []

    /// Refresh with `step`: it and any others asked for meanwhile, then the sources that changed
    /// on disk, then the merge, all off the main thread. Requests that come during a refresh wait
    /// for the next one, so a burst of them (a typeset writes many files) costs one or two.
    private func refresh(_ step: @escaping @Sendable (inout Layers) async -> Void) {
        steps.append(step)
        guard work == nil, let root else { return }
        work = Task { [weak self] in
            while let index = self, index.root == root, !index.steps.isEmpty {
                let batch = index.steps
                index.steps = []
                let layers = Layers(typeset: index.typeset, sources: index.sources, live: index.live)
                let result = await Task.detached(priority: .utility) {
                    var layers = layers
                    for step in batch { await step(&layers) }
                    layers.rescan(root)
                    let merged = layers.merged()
                    return (layers, merged, Completions(merged))
                }.value
                guard index.root == root else { break }
                index.typeset = result.0.typeset
                index.sources = result.0.sources
                index.names = result.1
                index.completions = result.2
            }
            guard let self else { return }
            self.work = nil
            if !self.steps.isEmpty { self.refresh { _ in } }        // asked for another project meanwhile
        }
    }

    struct Layers: Sendable {
        var typeset: ProjectNames
        var sources: [String: (modified: Date, names: ProjectNames)]
        let live: (file: String, names: ProjectNames)?

        /// Read the sources that changed since they were last read, and forget those gone.
        mutating func rescan(_ root: URL) {
            let now = ProjectNames.files(in: root)
            let kept = Set(now.map(\.path))
            sources = sources.filter { kept.contains($0.key) }
            for file in now where sources[file.path]?.modified != file.modified {
                let ext = (file.path as NSString).pathExtension.lowercased()
                let text = ["tex", "bib", "sty", "cls", "ltx"].contains(ext)
                    ? ProjectNames.read(root.appendingPathComponent(file.path).path) ?? "" : ""
                sources[file.path] = (file.modified, ProjectNames.source(text, file: file.path))
            }
        }

        /// The sources (the open file as the editor has it) first, then the last typeset.
        func merged() -> ProjectNames {
            var all = ProjectNames()
            if let live { all.merge(live.names) }
            for (file, source) in sources.sorted(by: { $0.key < $1.key }) where file != live?.file { all.merge(source.names) }
            all.merge(typeset)
            return all
        }
    }
}

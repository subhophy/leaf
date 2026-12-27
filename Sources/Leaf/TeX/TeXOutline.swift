import Foundation

/// One entry of a document's outline: a heading or frame, a theorem-like environment, a
/// labelled equation, or a figure or table, where it starts in the source.
struct OutlineItem: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// \part … \subsubsection and beamer's frames, by rank (see `TeXOutline.headings`).
        case heading(Int)
        /// A theorem-like environment, by the name it prints ("Theorem").
        case theorem(String)
        case equation, figure, table
    }
    let kind: Kind
    /// What it says: a heading's or caption's text, a theorem's note, a display's row.
    var title: String
    /// Its first `\label`.
    var label: String?
    /// The file, as a path inside the project, and the 1-based line the item starts on.
    let file: String
    let line: Int
    /// Where it is in that file (UTF-16): from the start of its line, so that a caret anywhere on
    /// that line is in it, to the end of its environment (a labelled equation's: from the
    /// `\label`'s line). A heading's has no length: it runs on to the next one.
    var range: NSRange
    /// Where its command starts, which no other item shares.
    let offset: Int
    /// How far it is indented: headings by rank among those the document uses, everything else
    /// one step under its heading and one more for each item it sits inside.
    var depth: Int
    /// A numbered heading's number as LaTeX's standard classes print it ("2", "2.1", "A.1"),
    /// counted from the source; nil for starred headings, parts, frames and everything else.
    var number: String?

    var id: String { "\(file):\(offset)" }
    var isHeading: Bool { if case .heading = kind { true } else { false } }

    /// What the outline shows: a display by its label, as references name it; the rest by title.
    var name: String { kind == .equation ? label ?? title : title }

    /// The counter its label refers to: "section", "equation", "Lemma", …
    var counter: String {
        switch kind {
        case .heading(let rank): return TeXOutline.headings.first { $0.value == rank }?.key ?? "frame"
        case .theorem(let name): return name
        case .equation: return "equation"
        case .figure: return "figure"
        case .table: return "table"
        }
    }

    /// The short grey mark before the title, and the word it stands for; none for headings.
    var tag: (short: String, full: String)? {
        switch kind {
        case .heading: return nil
        case .theorem(let name):
            // By what it prints, however the preamble capitalises it: "definition" is a Def.
            let printed = name.prefix(1).uppercased() + name.dropFirst()
            return (TeXOutline.abbreviations[printed] ?? String(printed.prefix(3)), printed)
        case .equation: return ("Eq", "Equation")
        case .figure: return ("Fig", "Figure")
        case .table: return ("Tab", "Table")
        }
    }
}

enum TeXOutline {
    /// The outline of `main` (a path inside `root`) and of every file it reads in, in reading
    /// order, and their to-dos. `open` is one file's text as the editor has it, newer than the disk's.
    static func read(root: URL, main: String, open: (path: String, text: String)?) -> (items: [OutlineItem], todos: TodoList) {
        let parser = parse(main, root: root, open: open)
        let items = parser.finish()
        return (items, parser.todoList(items))
    }

    /// The labels of one file read on its own (no files it reads in), each with the item it is
    /// on: its display, theorem or float, else the heading before it.
    static func labels(in text: String, file: String) -> [(key: String, on: OutlineItem?)] {
        let parser = parse(file, root: nil, open: (file, text))
        let items = parser.finish()
        return parser.labels.map { ($0.key, $0.item.map { items[$0] }) }
    }

    /// Read `main`: what comes after `\begin{document}`, or all of it if it has none (a chapter).
    private static func parse(_ main: String, root: URL?, open: (path: String, text: String)?) -> Parser {
        var parser = Parser(root: root, open: open, inBody: false)
        parser.read(main)
        if !parser.inBody {
            parser = Parser(root: root, open: open, inBody: true)
            parser.read(main)
        }
        return parser
    }

    /// Commands that define a macro or environment, and how many brace groups follow the name and
    /// any `[…]` (0: `\def`'s parameter text, then its body). What they define is not the document.
    static let definers: [String: Int] = [
        "def": 0, "gdef": 0, "edef": 0, "xdef": 0,
        "newcommand": 1, "renewcommand": 1, "providecommand": 1, "DeclareRobustCommand": 1, "DeclareMathOperator": 1,
        "newenvironment": 2, "renewenvironment": 2,
        "NewDocumentCommand": 2, "RenewDocumentCommand": 2, "ProvideDocumentCommand": 2, "DeclareDocumentCommand": 2,
        "NewDocumentEnvironment": 3, "RenewDocumentEnvironment": 3, "ProvideDocumentEnvironment": 3,
        "DeclareDocumentEnvironment": 3,
    ]

    /// Sectioning commands by rank; a beamer frame ranks below them all.
    static let headings = ["part": 0, "chapter": 1, "section": 2, "subsection": 3, "subsubsection": 4]
    static let frameRank = 5
    static let equations: Set<String> = ["equation", "align", "gather", "multline", "flalign", "alignat", "eqnarray"]
    static let floats: [String: OutlineItem.Kind] = ["figure": .figure, "wrapfigure": .figure, "table": .table, "wraptable": .table]
    /// Environments whose contents TeX doesn't read as commands.
    static let verbatim: Set<String> = ["verbatim", "Verbatim", "lstlisting", "minted", "comment", "filecontents"]

    /// The usual short forms of theorem-like names (as in AMS papers); others are cut to four letters.
    static let abbreviations = [
        "Theorem": "Thm", "Lemma": "Lem", "Proposition": "Prop", "Corollary": "Cor", "Definition": "Def",
        "Conjecture": "Conj", "Example": "Ex", "Remark": "Rem", "Claim": "Clm", "Assumption": "Asm",
        "Hypothesis": "Hyp", "Exercise": "Exc", "Problem": "Prob", "Question": "Q", "Observation": "Obs",
        "Notation": "Not", "Algorithm": "Alg", "Axiom": "Ax",
    ]

    /// A title as it reads in print, near enough: commands dropped (Greek letters and a few
    /// symbols kept as characters), braces and `$` gone, spacing as TeX would make it.
    static func plain(_ tex: String) -> String {
        // A plain fraction reads as a/b, not as its two groups run together.
        let tex = fraction.stringByReplacingMatches(in: tex, range: NSRange(tex.startIndex..., in: tex), withTemplate: "$1$3/$2$4")
        var out = "", i = tex.startIndex
        func letters(from j: String.Index) -> String.Index {
            var k = j
            while k < tex.endIndex, tex[k].isASCII, tex[k].isLetter { k = tex.index(after: k) }
            return k
        }
        while i < tex.endIndex {
            let c = tex[i]
            i = tex.index(after: i)
            switch c {
            case "\\":
                guard i < tex.endIndex else { break }
                let end = letters(from: i)
                if end == i {                                   // a control symbol: \% \& \\ \, …
                    out += "%&_#${}".contains(tex[i]) ? String(tex[i]) : " "
                    i = tex.index(after: i)
                    continue
                }
                let name = String(tex[i..<end])
                i = end
                if let symbol = symbols[name] { out += symbol }
                else if dropsArgument.contains(name) { i = afterGroup(tex, from: i) }
            case "%": while i < tex.endIndex, tex[i] != "\n" { i = tex.index(after: i) }
            case "{", "}", "$": break
            case "~", "\n", "\t": out += " "
            default: out.append(c)
            }
        }
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `\frac{a}{b}` with plain arguments, or `\tfrac12`.
    private static let fraction = try! NSRegularExpression(pattern: #"\\[dtc]?frac\s*(?:\{([^{}]*)\}\s*\{([^{}]*)\}|(\w)(\w))"#)

    /// Commands whose argument isn't part of what a title says.
    private static let dropsArgument: Set<String> = ["label", "ref", "eqref", "cref", "Cref", "cite", "footnote", "index", "thanks"]

    /// Past the `{…}` group at `j` (after spaces), or `j` if there is none.
    private static func afterGroup(_ s: String, from j: String.Index) -> String.Index {
        var k = j
        while k < s.endIndex, s[k] == " " { k = s.index(after: k) }
        guard k < s.endIndex, s[k] == "{" else { return j }
        var level = 0
        while k < s.endIndex {
            if s[k] == "\\" { k = s.index(after: k); if k < s.endIndex { k = s.index(after: k) }; continue }
            if s[k] == "{" { level += 1 } else if s[k] == "}" { level -= 1; if level == 0 { return s.index(after: k) } }
            k = s.index(after: k)
        }
        return k
    }

    /// Commands that print one character, and that character.
    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ",
        "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν",
        "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "upsilon": "υ", "phi": "ϕ", "varphi": "φ",
        "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
        "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "hbar": "ħ", "ell": "ℓ", "infty": "∞", "partial": "∂", "nabla": "∇", "dagger": "†", "otimes": "⊗",
        "oplus": "⊕", "times": "×", "cdot": "·", "to": "→", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "in": "∈", "langle": "⟨", "rangle": "⟩", "S": "§", "LaTeX": "LaTeX", "TeX": "TeX",
    ]
}

/// Reads a document as TeX would, file by file, collecting its outline.
private struct Parser {
    /// The project's folder; none to read only the open file.
    let root: URL?
    let open: (path: String, text: String)?
    private var items: [OutlineItem] = []
    /// Every `\label`, with the item it is on.
    private(set) var labels: [(key: String, item: Int?)] = []
    /// How sure each item's title is: 1 a label, 2 a caption inside a float's sub-part, 3 its own.
    private var titleStrength: [Int] = []
    private var visited: Set<String> = []
    /// Theorem-like environments declared so far, with the names they print.
    private var theorems: [String: String] = [:]
    /// The to-dos, each with the heading before it, and how the document loads their packages.
    private var todos: [(todo: Todo, heading: Int?)] = []
    var todoSetup = TodoSetup()

    /// Past `\begin{document}`: only the body has an outline (the preamble declares).
    var inBody: Bool

    init(root: URL?, open: (path: String, text: String)?, inBody: Bool) {
        self.root = root
        self.open = open
        self.inBody = inBody
    }

    mutating func read(_ path: String) {
        guard visited.insert(path).inserted, let text = contents(path) else { return }
        var file = File(text: Array(text.utf16), path: path)
        file.scan(into: &self)
    }

    /// Indent: headings by their rank's place among the ranks used, the rest under their heading.
    private var counters = [Int](repeating: 0, count: 5)
    private var inAppendix = false
    /// Each numbered heading's counters, from chapter down to its rank, and whether it is in the appendix.
    private var numbers: [Int: (counts: [Int], appendix: Bool)] = [:]

    /// Number heading `i`: step its rank's counter and reset the deeper ones, as LaTeX does.
    mutating func number(_ i: Int) {
        guard case .heading(let rank) = items[i].kind, rank > 0 else { return }
        counters[rank] += 1
        for r in rank + 1..<counters.count { counters[r] = 0 }
        numbers[i] = (Array(counters[1...rank]), inAppendix)
    }

    /// `\appendix`: numbering starts again, the top level in capital letters.
    mutating func appendix() {
        inAppendix = true
        counters = counters.map { _ in 0 }
    }

    func finish() -> [OutlineItem] {
        let ranks = Set(items.compactMap { item -> Int? in
            if case .heading(let r) = item.kind { return r }
            return nil
        }).sorted()
        // Numbers start at chapters if the document has any, else at sections.
        let top = numbers.values.contains { $0.counts.count == 1 } ? 0 : 1
        var under = 0
        return items.indices.map { k in
            var item = items[k]
            if let n = numbers[k], n.counts.count > top {
                let parts = n.counts.dropFirst(top).map { String($0) }
                let first = n.appendix ? String(UnicodeScalar(UInt8(64 + min(max(n.counts[top], 1), 26)))) : parts[0]
                item.number = ([first] + parts.dropFirst()).joined(separator: ".")
            }
            if case .heading(let r) = item.kind {
                item.depth = ranks.firstIndex(of: r)!
                under = item.depth + 1
            } else {
                item.depth += under
            }
            return item
        }
    }

    private func contents(_ path: String) -> String? {
        if path == open?.path { return open?.text }
        guard let url = root?.appendingPathComponent(path) else { return nil }
        return String(textFile: url)
    }

    /// The project file `name` stands for, as TeX looks for it: with `.ext` added, then as given.
    func resolve(_ name: String, ext: String) -> String? {
        var n = name.trimmingCharacters(in: .whitespaces)
        if n.hasPrefix("./") { n.removeFirst(2) }
        guard !n.isEmpty, !n.hasPrefix("/") else { return nil }
        return [n + "." + ext, n].first { $0 == open?.path || root?.appendingPathComponent($0).isFolderOnDisk == false }
    }

    mutating func add(_ kind: OutlineItem.Kind, _ title: String, strength: Int, file: String, line: Int,
                      lineStart: Int, at location: Int, nest: Int) -> Int {
        items.append(OutlineItem(kind: kind, title: title, label: nil, file: file, line: line,
                                 range: NSRange(location: lineStart, length: 0), offset: location, depth: nest))
        titleStrength.append(title.isEmpty ? 0 : strength)
        return items.count - 1
    }

    /// Give item `i` this title if it is surer than the one it has.
    mutating func title(_ i: Int, _ title: String, strength: Int) {
        guard !title.isEmpty, strength > titleStrength[i] else { return }
        items[i].title = title
        titleStrength[i] = strength
    }

    /// A `\label`, on item `i` (its first labels it).
    mutating func label(_ key: String, on i: Int?) {
        labels.append((key, i))
        if let i, items[i].label == nil { items[i].label = key }
    }

    /// The last heading so far, which a label outside any display, theorem or float is on.
    var lastHeading: Int? { items.lastIndex { $0.isHeading } }

    mutating func end(_ i: Int, at location: Int) {
        items[i].range.length = max(0, location - items[i].range.location)
    }

    func isHeading(_ i: Int) -> Bool { items[i].isHeading }
    func isFloat(_ i: Int) -> Bool { items[i].kind == .figure || items[i].kind == .table }

    mutating func add(_ todo: Todo) {
        var todo = todo
        todo.inBody = inBody
        todos.append((todo, lastHeading))
    }

    /// The to-dos, each under its heading as the outline numbers it.
    func todoList(_ finished: [OutlineItem]) -> TodoList {
        TodoList(items: todos.map { entry in
            var todo = entry.todo
            todo.heading = entry.heading.map { k in
                [finished[k].number, finished[k].title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            }
            return todo
        }, setup: todoSetup)
    }

    mutating func declare(_ env: String, prints name: String) { theorems[env] = name }
    func theoremName(_ env: String) -> String? { theorems[env] }
}

/// One file's text, scanned once from start to end.
private struct File {
    let text: [UInt16]
    let path: String
    private var i = 0
    private let lines: LineIndex
    /// The open environments, innermost last, each with the outline items it began.
    private var stack: [(name: String, items: [Int], body: Int)] = []

    init(text: [UInt16], path: String) {
        self.text = text
        self.path = path
        lines = LineIndex(text)
    }

    /// A new outline item, starting at `start`.
    private func item(_ kind: OutlineItem.Kind, _ title: String, strength: Int, at start: Int,
                      into p: inout Parser, nest: Int) -> Int {
        let n = lines.line(at: start)
        return p.add(kind, title, strength: strength, file: path, line: n, lineStart: lines.starts[n - 1], at: start, nest: nest)
    }

    /// How many items, other than frames, the environments below `level` began: how far a new
    /// one nests (the labels of one display all sit at the same level).
    private func nesting(_ p: Parser, below level: Int? = nil) -> Int {
        stack.prefix(level ?? stack.count).flatMap(\.items).filter { !p.isHeading($0) }.count
    }

    mutating func scan(into p: inout Parser) {
        while i < text.count {
            let c = text[i]
            if c == TeXChar.percent { comment(into: &p); continue }
            guard c == TeXChar.backslash, i + 1 < text.count else { i += 1; continue }
            let start = i
            i += 1
            guard TeXChar.isLetter(text[i]) else { i += 1; continue }            // \\, \%, \{ …
            var j = i
            while j < text.count, TeXChar.isLetter(text[j]) { j += 1 }
            let name = string(i, j)
            i = j
            let starred = i < text.count && text[i] == TeXChar.star
            if starred { i += 1 }
            if !command(name, starred: starred, at: start, into: &p) { break }
        }
        for entry in stack { for k in entry.items { p.end(k, at: text.count) } }
    }

    /// Handle one command; false at `\end{document}`, where TeX stops reading.
    private mutating func command(_ name: String, starred: Bool, at start: Int, into p: inout Parser) -> Bool {
        if let groups = TeXOutline.definers[name] {
            skipDefinition(groups)
            return true
        }
        if let note = TodoCommand(name, starred: starred, setup: p.todoSetup) {
            todo(note, name: name, starred: starred, at: start, into: &p)
            return true
        }
        if !p.inBody, TeXOutline.headings[name] != nil || ["label", "caption", "frametitle"].contains(name) { return true }
        if let rank = TeXOutline.headings[name] {
            _ = optional()
            guard let title = group() else { return true }
            let made = item(.heading(rank), TeXOutline.plain(title), strength: 3, at: start, into: &p, nest: 0)
            if !starred, rank > 0 { p.number(made) }
            return true
        }
        switch name {
        case "appendix":
            p.appendix()
        case "begin":
            guard let env = group() else { return true }
            begin(env, at: start, into: &p)
        case "end":
            guard let env = group() else { return true }
            if env == "document" { return false }
            guard let k = stack.lastIndex(where: { $0.name == env }) else { return true }
            for entry in stack[k...] { for item in entry.items { p.end(item, at: i) } }
            stack.removeSubrange(k...)
        case "label":
            guard let label = group() else { return true }
            guard let k = stack.lastIndex(where: { !$0.items.isEmpty || isEquation($0.name) }) else {
                p.label(label, on: p.lastHeading)
                return true
            }
            if isEquation(stack[k].name) {
                let nest = nesting(p, below: k)
                let made = item(.equation, row(around: start, from: stack[k].body), strength: 3, at: start, into: &p, nest: nest)
                stack[k].items.append(made)
                p.label(label, on: made)
            } else if let first = stack[k].items.first {
                p.title(first, label, strength: 1)
                p.label(label, on: first)
            }
        case "caption":
            _ = optional()
            guard let caption = group(), let k = stack.lastIndex(where: { !$0.items.isEmpty }),
                  let first = stack[k].items.first, p.isFloat(first) else { return true }
            p.title(first, TeXOutline.plain(caption), strength: k == stack.count - 1 ? 3 : 2)
        case "frametitle":
            _ = optional()
            guard let title = group(), let k = stack.lastIndex(where: { $0.name == "frame" }),
                  let first = stack[k].items.first else { return true }
            p.title(first, TeXOutline.plain(title), strength: 3)
        case "input", "include", "subfile":
            if let arg = group(), let file = p.resolve(arg, ext: "tex") { p.read(file) }
        case "import", "subimport":
            // \import{dir}{file} is from the project's folder, \subimport from this file's.
            guard let dir = group(), let arg = group() else { return true }
            let base = name == "subimport" ? (path as NSString).deletingLastPathComponent : ""
            let full = ((base as NSString).appendingPathComponent(dir) as NSString).appendingPathComponent(arg)
            if let file = p.resolve(full, ext: "tex") { p.read(file) }
        case "usepackage", "RequirePackage", "documentclass":
            // A package or class kept in the project can declare theorem-like environments.
            let optionsAt = i
            let options = optional().map { _ in lastInner }
            let keys = options.map { TodoCommand.keys(string($0.location, NSMaxRange($0))) } ?? []
            guard let arg = group() else { return true }
            let names = arg.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if name == "documentclass" { p.todoSetup.classKeys = keys }
            for n in names {
                guard let package = Todo.Package(rawValue: n), package != .comment else { continue }
                // Only a package loaded on its own can have its options changed for it.
                p.todoSetup.loaded.insert(package)
                if names.count == 1 { p.todoSetup.uses[package] = .init(file: path, options: options, optionsAt: optionsAt,
                                                                    written: options.map { string($0.location, NSMaxRange($0)) } ?? "", keys: keys) }
            }
            for part in arg.split(separator: ",") {
                if let file = p.resolve(String(part), ext: name == "documentclass" ? "cls" : "sty") { p.read(file) }
            }
        case "FXRegisterAuthor":
            // \FXRegisterAuthor{jd}{ajd}{JD}: \jdnote, \jdwarning, … and the environments ajdnote, … for JD.
            guard let prefix = group(), let env = group(), let tag = group() else { return true }
            p.todoSetup.fixmeAuthors[prefix] = tag
            p.todoSetup.fixmeEnvironments[env] = tag
        case "newtheorem":
            // \newtheorem{env}{Name}, \newtheorem{env}[shared]{Name}, \newtheorem{env}{Name}[within]
            guard let env = group() else { return true }
            _ = optional()
            if let printed = group() { p.declare(env, prints: TeXOutline.plain(printed)) }
        case "declaretheorem":
            // thmtools: \declaretheorem[name=Name]{env}, or with the options after.
            let before = optional()
            guard let env = group() else { return true }
            var printed = env.prefix(1).uppercased() + env.dropFirst()
            for option in ((before ?? "") + "," + (optional() ?? "")).split(separator: ",") {
                let pair = option.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2, pair[0] == "name" { printed = pair[1] }
            }
            p.declare(env, prints: TeXOutline.plain(printed))
        case "verb":
            guard i < text.count else { return true }
            let delimiter = text[i]
            i += 1
            while i < text.count, text[i] != delimiter, text[i] != TeXChar.newline { i += 1 }
            i += 1
        default:
            break
        }
        return true
    }

    private mutating func begin(_ env: String, at start: Int, into p: inout Parser) {
        let base = env.hasSuffix("*") ? String(env.dropLast()) : env
        if TeXOutline.verbatim.contains(base) { return skip(to: "\\end{\(env)}") }
        if env == "document" { p.inBody = true }
        if let note = TodoCommand(environment: env, setup: p.todoSetup) { return todoEnvironment(note, env, at: start, into: &p) }
        var made: [Int] = []
        guard p.inBody else { return stack.append((env, made, i)) }
        let nest = nesting(p)
        if let name = p.theoremName(env) {
            let title = optional().map(TeXOutline.plain) ?? ""
            made.append(item(.theorem(name), title, strength: 3, at: start, into: &p, nest: nest))
        } else if let kind = TeXOutline.floats[base] {
            made.append(item(kind, "", strength: 0, at: start, into: &p, nest: nest))
        } else if env == "frame" {
            // \begin{frame}<overlay>[options]{title}
            let angle = UInt16(UInt8(ascii: "<"))
            while let next = peek(), next == angle || next == TeXChar.openBracket,
                  (next == angle ? enclosed(angle, UInt16(UInt8(ascii: ">"))) : optional()) != nil {}
            let title = group().map(TeXOutline.plain) ?? ""
            made.append(item(.heading(TeXOutline.frameRank), title, strength: 3, at: start, into: &p, nest: 0))
        }
        stack.append((env, made, i))
    }

    /// The row of a display around `at`: from the line break `\\` before it (or `from`, where
    /// the display's body starts) to the next one or the display's end.
    private func row(around at: Int, from body: Int) -> String {
        var a = at, b = at
        while a > body, !(text[a - 1] == TeXChar.backslash && a >= 2 && text[a - 2] == TeXChar.backslash) { a -= 1 }
        while b + 1 < text.count, !(text[b] == TeXChar.backslash && (text[b + 1] == TeXChar.backslash || string(b, min(b + 5, text.count)) == "\\end{")) { b += 1 }
        return TeXOutline.plain(string(a, b).replacingOccurrences(of: "&", with: " "))
    }

    /// Past a definition: the name being defined (`\foo`, `{\foo}` or `{name}`), then `\def`'s
    /// parameter text and body, or the `[…]` and `groups` brace groups that follow.
    private mutating func skipDefinition(_ groups: Int) {
        if peek() == TeXChar.openBrace {
            _ = enclosed(TeXChar.openBrace, TeXChar.closeBrace)
        } else if i < text.count, text[i] == TeXChar.backslash {
            i += 1
            if i < text.count, TeXChar.isLetter(text[i]) { while i < text.count, TeXChar.isLetter(text[i]) { i += 1 } } else { i += 1 }
        }
        if groups == 0 {
            while i < text.count, text[i] != TeXChar.openBrace, text[i] != TeXChar.newline { i += 1 }
            _ = group()
            return
        }
        while optional() != nil {}
        for _ in 0..<groups { _ = group() }
    }

    // MARK: To-dos

    /// Past a comment, which may be a `% TODO:` or `% FIXME:` to-do.
    private mutating func comment(into p: inout Parser) {
        let start = i
        skipLine()
        var k = start
        while k < i, [TeXChar.percent, TeXChar.space, TeXChar.tab].contains(text[k]) { k += 1 }
        guard let marker = TodoCommand.marker(string(k, i)) else { return }
        var end = i
        while end > k, [TeXChar.space, TeXChar.tab, 13].contains(text[end - 1]) { end -= 1 }
        let words = NSRange(location: min(k + marker.words, end), length: max(0, end - k - marker.words))
        let said = string(words.location, NSMaxRange(words))
        p.add(Todo(package: .comment, command: "", level: marker.level, text: said.isEmpty ? "To do" : said, author: nil,
                   file: path, line: lines.line(at: start), range: NSRange(location: start, length: end - start), words: words,
                   kept: nil, options: nil, optionsAt: start, hiddenByOption: false))
    }

    /// A to-do command whose name has been read: its options and arguments.
    private mutating func todo(_ note: TodoCommand, name: String, starred: Bool, at start: Int, into p: inout Parser) {
        let optionsAt = i
        let options = optional().map { _ in lastInner }
        let keys = options.map { TodoCommand.keys(string($0.location, NSMaxRange($0))) } ?? []
        var args: [NSRange] = []
        for _ in 0..<note.arguments {
            guard group() != nil else { return }
            args.append(lastInner)
        }
        let hidden = note.package == .todonotes ? keys.contains("disable") : note.package == .fixme && keys.contains("final")
        p.add(Todo(package: note.package, command: name + (starred ? "*" : ""), level: note.level,
                   text: note.text(args.map { string($0.location, NSMaxRange($0)) }, keys: keys), author: note.author(keys),
                   file: path, line: lines.line(at: start), range: NSRange(location: start, length: i - start),
                   words: args[note.words], kept: note.kept.map { args[$0] }, options: options, optionsAt: optionsAt,
                   hiddenByOption: hidden))
    }

    /// A fixme environment: the note runs to its `\end`, which the scan reaches as any environment's.
    private mutating func todoEnvironment(_ note: TodoCommand, _ env: String, at start: Int, into p: inout Parser) {
        let optionsAt = i
        let options = optional().map { _ in lastInner }
        let keys = options.map { TodoCommand.keys(string($0.location, NSMaxRange($0))) } ?? []
        guard group() != nil else { return stack.append((env, [], i)) }
        let summary = lastInner
        let marker = Array("\\end{\(env)}".utf16)
        var k = i
        while k + marker.count <= text.count, !(text[k] == marker[0] && text[k..<k + marker.count].elementsEqual(marker)) { k += 1 }
        p.add(Todo(package: .fixme, command: env, level: note.level,
                   text: note.text([string(summary.location, NSMaxRange(summary))], keys: keys), author: note.author(keys),
                   file: path, line: lines.line(at: start), range: NSRange(location: start, length: min(k + marker.count, text.count) - start),
                   words: summary, kept: nil, options: options, optionsAt: optionsAt, hiddenByOption: keys.contains("final")))
        stack.append((env, [], i))
    }

    private func isEquation(_ env: String) -> Bool {
        TeXOutline.equations.contains(env.hasSuffix("*") ? String(env.dropLast()) : env)
    }

    // MARK: Reading

    private func string(_ a: Int, _ b: Int) -> String { String(decoding: text[a..<b], as: UTF16.self) }

    private mutating func skipLine() { while i < text.count, text[i] != TeXChar.newline { i += 1 } }

    private mutating func skip(to marker: String) {
        let m = Array(marker.utf16)
        while i + m.count <= text.count {
            if text[i] == m[0], Array(text[i..<i + m.count]) == m { i += m.count; return }
            i += 1
        }
        i = text.count
    }

    /// The next character after spaces and a line break (not a blank line), as TeX looks for an argument.
    private mutating func peek() -> UInt16? {
        var breaks = 0
        while i < text.count {
            switch text[i] {
            case TeXChar.space, TeXChar.tab: i += 1
            case TeXChar.newline where breaks == 0: breaks += 1; i += 1
            case TeXChar.percent where breaks == 0: skipLine()  // a comment ends the line
            default: return text[i] == TeXChar.newline ? nil : text[i]
            }
        }
        return nil
    }

    private mutating func group() -> String? { peek() == TeXChar.openBrace ? enclosed(TeXChar.openBrace, TeXChar.closeBrace) : nil }
    private mutating func optional() -> String? { peek() == TeXChar.openBracket ? enclosed(TeXChar.openBracket, TeXChar.closeBracket) : nil }

    /// Where the text of the last group or `[…]` read was (inside its delimiters).
    private var lastInner = NSRange(location: 0, length: 0)

    /// The text between `open` at `i` and its partner; braces inside nest, escapes are skipped.
    private mutating func enclosed(_ open: UInt16, _ close: UInt16) -> String? {
        let start = i + 1
        var level = 0, braces = 0, k = i
        while k < text.count {
            let c = text[k]
            if c == TeXChar.backslash { k += 2; continue }
            if c == TeXChar.percent { while k < text.count, text[k] != TeXChar.newline { k += 1 }; continue }
            if open != TeXChar.openBrace { if c == TeXChar.openBrace { braces += 1 } else if c == TeXChar.closeBrace { braces -= 1 } }
            if braces == 0 {
                if c == open { level += 1 } else if c == close { level -= 1 }
                if level == 0 { i = k + 1; lastInner = NSRange(location: start, length: k - start); return string(start, k) }
            }
            k += 1
        }
        return nil
    }
}

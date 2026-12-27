import Foundation

/// A piece of the project's code that Code Cleanup can take out: a definition, a package, a label,
/// a bibliography entry or a file.
struct CleanupItem: Identifiable, Hashable, Sendable {
    enum Kind: Int, CaseIterable, Sendable { case command, environment, package, reference, label, file }

    /// Why it is suggested.
    enum Reason: Hashable, Sendable {
        case unused
        /// Its name is written only inside these other unused pieces.
        case onlyIn([String])
        /// Its name is written elsewhere, in text that never reaches the PDF.
        case hidden
        /// A package loaded before, on this line of this file.
        case repeated(file: String, line: Int)
    }

    let kind: Kind
    let name: String
    let file: String
    /// Its characters in `file`: all of a definition, one name of a package list. Empty for a file.
    let range: NSRange
    let line: Int
    /// For a package, the command that loads it, perhaps with others.
    var command: NSRange?
    var reason = Reason.unused
    /// Without it the PDF is the same file, byte for byte; otherwise its pages only look the same.
    var isExact = true

    var id: String { "\(kind.rawValue)|\(file)|\(range.location)|\(name)" }

    /// Suggested outright: nothing would miss it. The rest is there to be chosen.
    var isSuggested: Bool {
        guard isExact, kind != .label, kind != .file else { return false }
        return reason != .hidden
    }
}

/// The project's LaTeX and bibliographies as Code Cleanup reads them: what could be taken out,
/// and where each name is written.
struct CleanupSources: Sendable {
    /// Each source's text, by its path.
    let texts: [String: String]
    private(set) var items: [CleanupItem] = []
    /// The files with a `\documentclass`: what can be typeset.
    private(set) var documents: [String] = []
    /// The project's definitions of each command and environment, in the order read.
    private(set) var definitions: [String: [Definition]] = [:]
    /// Where each command and environment is written, outside comments.
    private var uses: [String: [(file: String, at: Int)]] = [:]
    /// How often each run of characters that could be a key is written.
    private var words: [Substring: Int] = [:]

    struct Definition: Sendable {
        let item: CleanupItem
        let how: How
        enum How: Sendable {
            /// TeX says so if the name is taken (`\newcommand`).
            case checked
            /// Whatever the name was before is gone, without a word (`\def`, `\let`).
            case silent
            /// Meant to change what is there (`\renewcommand`).
            case change
        }
    }

    static let extensions: Set<String> = ["tex", "ltx", "sty", "cls", "bib"]
    /// What TeX and BibTeX read of a project: only such a file can be one that nothing reads.
    static let readable: Set<String> = extensions.union(["bst", "png", "jpg", "jpeg", "pdf", "eps"])

    init(_ texts: [String: String]) {
        self.texts = texts
        for (file, text) in texts.sorted(by: { $0.key < $1.key }) {
            let isBib = (file as NSString).pathExtension.lowercased() == "bib"
            let read = isBib ? text : TeXChar.uncommented(text)
            let index = LineIndex(read.utf16)
            if isBib { addEntries(read, file, index) } else { addLaTeX(read, file, index) }
            for word in read.split(whereSeparator: { $0.isWhitespace || "{},[]\"=%\\".contains($0) }) { words[word, default: 0] += 1 }
        }
    }

    // MARK: Where names are written

    /// The places `name` is written, but for its own definition's.
    private func places(of item: CleanupItem) -> [(file: String, at: Int)] {
        (uses[item.name] ?? []).filter { $0.file != item.file || !NSLocationInRange($0.at, item.range) }
    }

    /// Whether the project's own text uses `name`, not counting what is inside `definitions`.
    func writes(_ name: String, outside definitions: [CleanupItem]) -> Bool {
        (uses[name] ?? []).contains { p in !definitions.contains { $0.file == p.file && NSLocationInRange(p.at, $0.range) } }
    }

    /// Where the project first writes `name`.
    func firstUse(of name: String) -> (String, Int)? {
        uses[name]?.first.flatMap { use in texts[use.file].map { (use.file, LineIndex($0.utf16).line(at: use.at)) } }
    }

    /// Whether a key (a label's, an entry's) is written anywhere but where it is made.
    func mentions(_ key: String) -> Bool { words[Substring(key), default: 0] > 1 }

    /// Whether the name of a file, without its folder and ending, is written anywhere.
    func names(file: String) -> Bool {
        let stem = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        return words.keys.contains { $0 == stem || $0.hasSuffix("/" + stem) || $0.hasPrefix(stem + ".") || $0.contains("/" + stem + ".") }
    }

    /// Why each of `unused` definitions is unused: what still writes its name.
    func explain(_ unused: [CleanupItem]) -> [CleanupItem] {
        unused.map { item in
            guard item.kind == .command || item.kind == .environment else { return item }
            var item = item, holders: [String] = []
            for place in places(of: item) {
                guard let holder = unused.first(where: { $0.file == place.file && $0.id != item.id && NSLocationInRange(place.at, $0.range) })
                else { item.reason = .hidden; return item }
                let title = holder.kind == .command ? "\\" + holder.name : holder.name
                if holder.name != item.name, !holders.contains(title) { holders.append(title) }
            }
            if !holders.isEmpty { item.reason = .onlyIn(holders) }
            return item
        }
    }

    // MARK: Taking pieces out

    /// The files that change without `chosen`, with their new text (nil: the file goes).
    func edits(without chosen: [CleanupItem]) -> [String: String?] {
        var edits: [String: String?] = [:]
        for (file, cuts) in cuts(for: chosen) {
            let text = NSMutableString(string: texts[file] ?? "")
            cuts.forEach(text.deleteCharacters)
            edits[file] = text as String
        }
        for item in chosen where item.kind == .file { edits[item.file] = .some(nil) }
        return edits
    }

    /// What to delete from each source to take `chosen` out: ranges that don't meet, the last first.
    func cuts(for chosen: [CleanupItem]) -> [String: [NSRange]] {
        var all: [String: [NSRange]] = [:]
        for (file, chosen) in Dictionary(grouping: chosen.filter { $0.kind != .file }, by: \.file) {
            guard let text = texts[file] else { continue }
            let read = TeXChar.uncommented(text) as NSString
            var cuts = chosen.filter { $0.kind != .package }.map { Self.whole($0.range, in: read) }
            // A command that loads packages goes with the last of them; else their names go from its list.
            for (command, gone) in Dictionary(grouping: chosen.filter { $0.kind == .package }, by: \.command) {
                guard let command else { continue }
                let list = items.filter { $0.command == command && $0.file == file }
                let left = list.filter { item in !gone.contains { $0.range == item.range } }
                if left.isEmpty { cuts.append(Self.whole(command, in: read)); continue }
                for item in gone {          // with the comma after it, or for one at the end, the comma before
                    let isLast = !left.contains { $0.range.location > item.range.location }
                    cuts.append(NSRange(location: item.range.location - (isLast ? 1 : 0), length: item.range.length + 1))
                }
            }
            var from = read.length
            all[file] = cuts.sorted { NSMaxRange($0) > NSMaxRange($1) }.compactMap { cut in
                let cut = NSRange(location: cut.location, length: min(NSMaxRange(cut), from) - cut.location)
                guard cut.length > 0 else { return nil }       // it goes with the one it is in
                from = cut.location
                return cut
            }
        }
        return all
    }

    /// The code of `item` as it is in its file.
    func code(of item: CleanupItem) -> String {
        guard let text = texts[item.file] as NSString?, item.kind != .file else { return "" }
        return text.substring(with: item.command ?? item.range)
    }

    /// `range` with the rest of its lines, when nothing else is on them: no blank line stays, which
    /// TeX would read as a paragraph's end. (`text` has its comments blanked: one beside it goes too.)
    private static func whole(_ range: NSRange, in text: NSString) -> NSRange {
        func blank(_ i: Int) -> Bool { [TeXChar.space, TeXChar.tab, 13].contains(text.character(at: i)) }
        var from = range.location, to = NSMaxRange(range)
        while from > 0, blank(from - 1) { from -= 1 }
        while to < text.length, blank(to) { to += 1 }
        let ends = to == text.length || text.character(at: to) == TeXChar.newline
        guard ends, from == 0 || text.character(at: from - 1) == TeXChar.newline else { return range }
        return NSRange(location: from, length: min(to + 1, text.length) - from)
    }

    // MARK: Reading

    /// A definition's shape: how many groups follow its name, and what the name is.
    private struct Definer {
        let kind: CleanupItem.Kind
        let groups: Int
        var how = Definition.How.checked
    }
    private static let definers: [String: Definer] = {
        var all: [String: Definer] = [:]
        for name in ["def", "gdef", "edef", "xdef", "DeclareRobustCommand"] { all[name] = Definer(kind: .command, groups: 1, how: .silent) }
        all["let"] = Definer(kind: .command, groups: 0, how: .silent)
        for name in ["newcommand", "providecommand", "DeclareMathOperator"] { all[name] = Definer(kind: .command, groups: 1) }
        all["renewcommand"] = Definer(kind: .command, groups: 1, how: .change)
        for name in ["NewDocumentCommand", "ProvideDocumentCommand", "DeclarePairedDelimiter"] { all[name] = Definer(kind: .command, groups: 2) }
        all["DeclareDocumentCommand"] = Definer(kind: .command, groups: 2, how: .silent)
        all["RenewDocumentCommand"] = Definer(kind: .command, groups: 2, how: .change)
        all["newenvironment"] = Definer(kind: .environment, groups: 2)
        all["renewenvironment"] = Definer(kind: .environment, groups: 2, how: .change)
        all["NewDocumentEnvironment"] = Definer(kind: .environment, groups: 3)
        all["newtheorem"] = Definer(kind: .environment, groups: 1)
        all["declaretheorem"] = Definer(kind: .environment, groups: 0)
        return all
    }()
    /// What may stand before `\def` and belongs to it.
    private static let prefixes: Set<String> = ["global", "long", "protected", "outer"]

    private mutating func addLaTeX(_ text: String, _ file: String, _ index: LineIndex) {
        let ns = text as NSString
        for m in Self.written.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = m.range(at: 1).location == NSNotFound ? m.range(at: 2) : m.range(at: 1)
            uses[ns.substring(with: name), default: []].append((file, m.range.location))
        }
        let atoms = TeXAtom.read(text)
        addDefinitions(atoms, ns, file, index)
        addLabels(atoms, ns, file, index)
    }
    private static let written = try! NSRegularExpression(pattern: #"\\(?:begin\s*\{([^}\n]+)\}|([A-Za-z@]+))"#)

    /// The definitions and packages among `atoms` themselves (one inside another's body is part of it).
    private mutating func addDefinitions(_ atoms: [TeXAtom], _ ns: NSString, _ file: String, _ index: LineIndex) {
        var k = 0
        while k < atoms.count {
            defer { k += 1 }
            guard let command = atoms[k].command else { continue }
            var j = k + 1
            func char(_ c: UInt16) -> Bool { j < atoms.count && atoms[j].kind == .char(c) }
            /// Past an optional argument, if one is here.
            func skipOptions() {
                guard char(TeXChar.openBracket) else { return }
                while j < atoms.count, !char(TeXChar.closeBracket) { j += 1 }
                j += 1
            }
            if ["usepackage", "RequirePackage", "documentclass"].contains(command) {
                skipOptions()
                guard j < atoms.count, atoms[j].isGroup else { continue }
                if command == "documentclass" { documents.append(file) } else {
                    let whole = NSUnionRange(atoms[k].range, atoms[j].range)
                    addPackages(atoms[j].inner, of: whole, ns, file, index)
                }
                k = j
                continue
            }
            guard let definer = Self.definers[command] else { continue }
            if char(TeXChar.star) { j += 1 }
            if command == "declaretheorem" { skipOptions() }
            guard j < atoms.count else { continue }
            // The name: \foo, {\foo}, or an environment's {foo}.
            let name: String
            if definer.kind == .environment {
                guard atoms[j].isGroup else { continue }
                name = ns.substring(with: atoms[j].inner).trimmingCharacters(in: .whitespaces)
            } else {
                guard let n = atoms[j].command ?? (atoms[j].children.count == 1 ? atoms[j].children[0].command : nil) else { continue }
                name = n
            }
            guard !name.isEmpty, definer.kind == .environment || name.utf16.allSatisfy(TeXChar.isLetter) else { continue }
            var end = j
            j += 1
            if command == "let" {
                if char(61) { j += 1 }                                       // \let\a=\b
                guard j < atoms.count else { continue }
                end = j
            }
            var groups = definer.groups
            while groups > 0, j < atoms.count {
                if atoms[j].isGroup { groups -= 1; end = j }
                j += 1
            }
            guard groups == 0 else { continue }
            // An optional argument right after: \newtheorem's [section].
            j = end + 1
            if definer.kind == .environment, char(TeXChar.openBracket) { skipOptions(); end = min(j, atoms.count) - 1 }
            var first = k
            while first > 0, let p = atoms[first - 1].command, Self.prefixes.contains(p) { first -= 1 }
            let item = CleanupItem(kind: definer.kind, name: name, file: file,
                                   range: NSUnionRange(atoms[first].range, atoms[end].range), line: index.line(at: atoms[k].range.location))
            items.append(item)
            definitions[name, default: []].append(Definition(item: item, how: definer.how))
            k = end
        }
    }

    private mutating func addPackages(_ list: NSRange, of command: NSRange, _ ns: NSString, _ file: String, _ index: LineIndex) {
        var at = list.location
        for piece in ns.substring(with: list).components(separatedBy: ",") {
            let range = NSRange(location: at, length: (piece as NSString).length)
            at = NSMaxRange(range) + 1
            let name = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let start = range.location + (piece as NSString).range(of: name).location
            items.append(CleanupItem(kind: .package, name: name, file: file, range: range, line: index.line(at: start), command: command))
        }
    }

    private mutating func addLabels(_ atoms: [TeXAtom], _ ns: NSString, _ file: String, _ index: LineIndex) {
        for (k, a) in atoms.enumerated() {
            if a.isGroup { addLabels(a.children, ns, file, index) }
            guard a.command == "label", k + 1 < atoms.count, atoms[k + 1].isGroup else { continue }
            let key = ns.substring(with: atoms[k + 1].inner)
            guard !key.contains("#"), !key.contains("\\") else { continue }       // made by a macro
            items.append(CleanupItem(kind: .label, name: key, file: file, range: NSUnionRange(a.range, atoms[k + 1].range),
                                     line: index.line(at: a.range.location)))
        }
    }

    private static let entry = try! NSRegularExpression(pattern: #"@(?!(?i:string|comment|preamble)\b)\w+\s*(\{)\s*([^,\s{}]+)\s*,"#)

    private mutating func addEntries(_ text: String, _ file: String, _ index: LineIndex) {
        let ns = text as NSString
        for m in Self.entry.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var i = m.range(at: 1).location, depth = 0
            repeat {
                switch ns.character(at: i) {
                case TeXChar.backslash: i += 1
                case TeXChar.openBrace: depth += 1
                case TeXChar.closeBrace: depth -= 1
                default: break
                }
                i += 1
            } while i < ns.length && depth > 0
            guard depth == 0 else { continue }
            items.append(CleanupItem(kind: .reference, name: ns.substring(with: m.range(at: 2)), file: file,
                                     range: NSRange(location: m.range.location, length: min(i, ns.length) - m.range.location),
                                     line: index.line(at: m.range.location)))
        }
    }
}

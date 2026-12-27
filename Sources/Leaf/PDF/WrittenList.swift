import Foundation

/// A list that TeX, BibTeX or makeindex writes to a file of its own and prints from there, by the
/// file's ending. SyncTeX names a line of that file; the user wants what the entry was made from.
enum WrittenList: String {
    case contents = "toc", figures = "lof", tables = "lot", algorithms = "loa", listings = "lol", references = "bbl", index = "ind"

    /// The commands that print them.
    static let commands: [String: WrittenList] = [
        "tableofcontents": .contents, "listoffigures": .figures, "listoftables": .tables, "listofalgorithms": .algorithms,
        "lstlistoflistings": .listings, "bibliography": .references, "printbibliography": .references, "printindex": .index,
    ]

    /// What those commands print themselves, the list's heading: the names LaTeX has for it, which
    /// a document can change.
    static let headingNames: [String: LayoutAlign.Macro] = [
        "tableofcontents": .init(body: #"\contentsname"#), "contentsname": .init(body: "Contents"),
        "listoffigures": .init(body: #"\listfigurename"#), "listfigurename": .init(body: "List of Figures"),
        "listoftables": .init(body: #"\listtablename"#), "listtablename": .init(body: "List of Tables"),
        "listofalgorithms": .init(body: #"\listalgorithmname"#), "listalgorithmname": .init(body: "List of Algorithms"),
        "lstlistoflistings": .init(body: #"\lstlistlistingname"#), "lstlistlistingname": .init(body: "Listings"),
        "bibliography": .init(arguments: 1, body: #"\refname\bibname"#), "refname": .init(body: "References"), "bibname": .init(body: "Bibliography"),
        "printindex": .init(body: #"\indexname"#), "indexname": .init(body: "Index"),
    ]

    /// The place in the source that a list's line at `number` in `manuscript` comes from: the
    /// command that made the entry, a reference's entry in a `.bib` file, else the command that
    /// prints the list. Nil for a line of any other file.
    static func origin(of number: Int, in manuscript: Manuscript, root: URL) -> Manuscript.Place? {
        let place = manuscript.places[number - 1]
        guard let list = WrittenList(rawValue: (place.file as NSString).pathExtension),
              let first = manuscript.number(place.file, 1), first > 1 else { return nil }
        let entry = Array(manuscript.lines[(first - 1)..<number])
        if list == .references {
            if let key = key(in: entry.joined(separator: "\n")),
               let found = Self.entry(key, loaded: databases(in: manuscript), root: root) { return found }
        } else if let line = list.source(of: entry, in: manuscript) ?? (list == .contents ? listed(entry, in: manuscript) : nil) {
            return manuscript.places[line - 1]
        }
        return manuscript.places[first - 2]
    }

    private static let printing = LayoutAlign.command(commands.keys.filter { $0 != "tableofcontents" }.joined(separator: "|"),
                                                      or: #"\\begin\s*\{thebibliography\}"#)

    /// The line of the command that prints the list whose heading is the last of the contents'
    /// lines `written`, one that no heading command made: the first after the entry before.
    private static func listed(_ written: [String], in manuscript: Manuscript) -> Int? {
        guard let last = written.lastIndex(where: { $0.contains("\\contentsline") }), last > 0 else { return nil }
        let before = Array(written[..<last])
        let start = contents.source(of: before, in: manuscript) ?? listed(before, in: manuscript) ?? 0
        return manuscript.lines.indices.dropFirst(start).first {
            let line = manuscript.lines[$0]
            return printing.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        }.map { $0 + 1 }
    }

    /// The commands whose text an entry of the list shows.
    private var sources: NSRegularExpression {
        switch self {
        case .contents: Self.headings
        case .index: Self.indexed
        default: Self.captions
        }
    }
    private static let headings = LayoutAlign.command(#"part|chapter|(?:sub){0,2}section|(?:sub)?paragraph|addchap|addsec|addcontentsline\s*\{toc\}\s*\{\w+\}"#)
    private static let captions = LayoutAlign.command(#"caption|captionof\s*\{\w+\}"#, or: #"\bcaption\s*=(?=\s*\{)"#)
    private static let indexed = LayoutAlign.command("index")

    /// The line of the command that made the last of the list's lines `written`: the one that reads
    /// most like it. Of several that read the same, the one that comes as late among them as the
    /// entry does among its own like.
    private func source(of written: [String], in manuscript: Manuscript) -> Int? {
        func parts(_ line: String) -> [[UInt32]] {
            // An index entry stands before its page numbers, any other in one of its command's groups.
            let texts = self == .index ? [line.components(separatedBy: ", ")[0]] : Self.groups(of: line)
            return texts.map { LayoutAlign.render($0, manuscript.context) }.filter { !$0.isEmpty }
        }
        guard let entry = written.last(where: { !parts($0).isEmpty }) else { return nil }
        let texts = parts(entry).map(LayoutAlign.Profile.init)
        let other: String? = self == .figures ? "table" : self == .tables ? "figure" : nil
        let scored = manuscript.commands(sources).filter { !$0.starred }.compactMap { made -> (line: Int, score: Double)? in
            if let other, manuscript.environments.contains(where: { $0.begin <= made.lines.lowerBound && made.lines.upperBound <= $0.end && $0.name.contains(other) }) { return nil }
            let s = LayoutAlign.Profile(LayoutAlign.render(made.short ?? made.text, manuscript.context))
            let score = texts.map { min(LayoutAlign.similarity($0, s), LayoutAlign.similarity(s, $0)) }.max() ?? 0
            return (made.lines.lowerBound, score)
        }
        guard let best = scored.map(\.score).max(), best >= 0.6 else { return nil }
        let alike = scored.filter { $0.score == best }, place = written.filter { $0 == entry || parts($0) == parts(entry) }.count
        return alike[min(place, alike.count) - 1].line
    }

    /// What stands in the brace groups of `line`, outermost ones only.
    private static func groups(of line: String) -> [String] {
        let s = Array(line)
        var groups: [String] = [], i = 0
        while i < s.count {
            guard s[i] == "{" else { i += 1; continue }
            let end = min(LayoutAlign.skipGroup(s, i), s.count)
            groups.append(String(s[i..<end]))
            i = end
        }
        return groups
    }

    /// The entries of `list`, biblatex's in `manuscript`, that these `glyphs` show: from the first to
    /// the last that a word of them is in and no other entry is. Each is one line, what its fields
    /// say, under the number of its first.
    static func references(in list: ClosedRange<Int>, of manuscript: Manuscript, on glyphs: [LayoutAlign.Glyph]) -> [LayoutAlign.SourceLine] {
        let starts = list.filter { manuscript.lines[$0 - 1].contains("\\entry{") }
        let entries = zip(starts, starts.dropFirst() + [list.upperBound + 1]).compactMap { start, next in
            let said = manuscript.lines[(start - 1)..<(next - 1)].compactMap { line -> String? in
                let ns = line as NSString
                guard let m = field.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
                return ns.substring(with: m.range(at: m.range(at: 1).location == NSNotFound ? 2 : 1))
            }
            return LayoutAlign.SourceLine(start, said.joined(separator: " "), manuscript.context)
        }
        let words = LayoutAlign.runs(glyphs).flatMap { LayoutAlign.words($0, glyphs) }.map { $0.flatMap { glyphs[$0].scalars } }
        let shown = words.filter { $0.count >= 6 }.compactMap { word -> Int? in
            guard let k = entries.firstIndex(where: { $0.scalars.firstRange(of: word) != nil }),
                  entries.lastIndex(where: { $0.scalars.firstRange(of: word) != nil }) == k else { return nil }
            return k
        }
        guard let first = shown.min(), let last = shown.max() else { return [] }
        return Array(entries[first...last])
    }

    /// A line of a biblatex `.bbl` that says something the reference prints: a name, a field, an
    /// item of a list, an address; not what it sorts and labels by.
    private static let field = try! NSRegularExpression(pattern:
        #"^\s*(?:(?:family|given)=|\\field\{(?!sort|extra|label|single)\w+\}|)\{(.*)\}[,%]?$|^\s*\\verb (.*)$"#)

    /// The key of the last entry begun in `text`, by BibTeX or by biblatex. A label before it, in
    /// brackets, can be long and nested.
    private static func key(in text: String) -> String? {
        let starts = ["\\bibitem", "\\entry"].compactMap { text.range(of: $0, options: .backwards)?.upperBound }
        guard let start = starts.max() else { return nil }
        let s = Array(text[start...])
        var i = 0, label = 0
        while i < s.count {
            switch s[i] {
            case "[": label += 1
            case "]": label -= 1
            case "{":
                let end = min(LayoutAlign.skipGroup(s, i), s.count)
                if label == 0 { return String(s[(i + 1)..<max(i + 1, end - 1)]) }
                i = end
                continue
            default: break
            }
            i += 1
        }
        return nil
    }

    private static let loading = LayoutAlign.command("bibliography|addbibresource")

    /// The `.bib` files the document loads, by name, in order.
    private static func databases(in manuscript: Manuscript) -> [String] {
        manuscript.commands(loading).flatMap { $0.text.split(separator: ",") }
            .map { (($0.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent as NSString).deletingPathExtension }
    }

    /// Where a `.bib` file in the project has the entry `key`: BibTeX takes the first of the
    /// files the document loads that has it; any other only if none of them does.
    private static func entry(_ key: String, loaded: [String], root: URL) -> Manuscript.Place? {
        let pattern = #"@\w+\s*[{(]\s*"# + NSRegularExpression.escapedPattern(for: key) + #"\s*,"#
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let bibs = (files?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "bib" }
            .map { (url: $0, place: loaded.firstIndex(of: $0.deletingPathExtension().lastPathComponent) ?? loaded.count) }
        for (url, _) in bibs.sorted(by: { ($0.place, $0.url.path) < ($1.place, $1.url.path) }) {
            guard let text = String(textFile: url), let path = url.path(inside: root) else { continue }
            let found = (text as NSString).range(of: pattern, options: [.regularExpression, .caseInsensitive])
            if found.location != NSNotFound { return .init(file: path, line: LineIndex(text as NSString).line(at: found.location)) }
        }
        return nil
    }
}

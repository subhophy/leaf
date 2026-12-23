import Foundation

/// A `.bib` file as BibTeX reads it: its entries and their fields, with where each is. Where the
/// text breaks BibTeX's rules, reading goes on as it was meant, and the entry says what is wrong.
struct BibFile {
    struct Field {
        /// In lower case, as BibTeX compares names.
        let name: String
        let nameRange: NSRange
        /// What follows the `=`: with its braces or quotes, or a number, a string's name, or parts joined by `#`.
        let source: NSRange
        /// The inside of its braces or quotes; the same as `source` when there are none, or several parts.
        let value: NSRange
        /// A number or the name of an `@string`.
        let isBare: Bool
    }

    /// A slip that makes BibTeX skip or swallow part of the file, and the edit that mends it.
    struct Slip {
        let message: String
        let range: NSRange
        let action: String, label: String
        let insert: String
    }

    struct Entry {
        let type: String, key: String
        let range: NSRange, typeRange: NSRange, keyRange: NSRange
        var fields: [Field] = []
        var slip: Slip?
        /// Text after a `%` between the fields, which stops BibTeX, but not Biber.
        var comments: [NSRange] = []

        subscript(name: String) -> Field? { fields.first { $0.name == name } }
    }

    let path: String
    let text: NSString
    private(set) var entries: [Entry] = []
    /// The names `@string` gives, in lower case.
    private(set) var strings: Set<String> = []
    let lines: LineIndex

    init(path: String, text: String) {
        self.path = path
        self.text = text as NSString
        let units = Array(text.utf16)
        lines = LineIndex(units)
        var reader = Reader(u: units)
        reader.read()
        (entries, strings) = (reader.entries, reader.strings)
    }

    func value(_ f: Field) -> String { text.substring(with: f.value) }
    func value(_ e: Entry, _ name: String) -> String? {
        e[name].map(value).flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }

    /// A fix that makes `edits`, as whole lines.
    func fix(_ edits: [(range: NSRange, new: String)], _ action: String, _ label: String) -> IssueFix {
        let first = lines.line(at: edits.map(\.range.location).min()!), last = lines.line(at: edits.map { NSMaxRange($0.range) }.max()!)
        let all = NSUnionRange(lines.range(ofLine: first)!, lines.range(ofLine: last)!)
        let new = NSMutableString(string: text.substring(with: all))
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            new.replaceCharacters(in: NSRange(location: e.range.location - all.location, length: e.range.length), with: e.new)
        }
        return IssueFix(number: first, count: last - first + 1, line: new as String, action: action, label: label, was: text.substring(with: all), edits: edits.map { TextEdit(range: NSRange(location: $0.range.location - all.location, length: $0.range.length), new: $0.new) })
    }

    /// `name = value,`, with its line if it has one to itself.
    func whole(_ f: Field) -> NSRange {
        var end = NSMaxRange(f.source)
        while end < text.length, TeXChar.isBlank(text.character(at: end)) || text.character(at: end) == TeXChar.comma { end += 1 }
        // Back over the last blanks: what follows keeps its place.
        return NSRange(location: f.nameRange.location, length: end - f.nameRange.location)
    }

    /// The fix that puts an entry's comments above it, where BibTeX passes over them.
    func lifting(_ comments: [NSRange], of entry: Entry) -> [IssueFix] {
        // An `@` would start an entry there.
        let above = comments.map { text.substring(with: $0) }
        guard !above.contains(where: { $0.contains("@") }) else { return [] }
        let edits = comments.map { c in
            // With its line, if it has one to itself.
            let start = lines.start(ofLineAt: c.location), lead = NSRange(location: start, length: c.location - start)
            let isAlone = start > 0 && text.substring(with: lead).allSatisfy(\.isWhitespace)
            return (range: isAlone ? NSRange(location: start - 1, length: NSMaxRange(c) - start + 1) : c, new: "")
        }
        return [fix([(NSRange(location: entry.range.location, length: 0), above.map { $0 + "\n" }.joined())] + edits, "Move above the entry:", "what “%” begins")]
    }

    func removing(_ f: Field, _ label: String) -> IssueFix { fix([(whole(f), "")], "Remove", label) }

    /// The edit that gives `entry` more `fields`, written as its others are.
    func insertion(of fields: [(name: String, value: String)], in entry: Entry) -> (range: NSRange, new: String) {
        let new = fields.map { "\($0.name) = {\($0.value)}" }
        guard let last = entry.fields.last else { return (NSRange(location: NSMaxRange(entry.keyRange), length: 0), ", " + new.joined(separator: ", ")) }
        let start = lines.start(ofLineAt: last.nameRange.location)
        let before = text.substring(with: NSRange(location: start, length: last.nameRange.location - start))
        let gap = before.allSatisfy(\.isWhitespace) ? "\n" + before : " "
        return (NSRange(location: NSMaxRange(last.source), length: 0), new.map { "," + gap + $0 }.joined())
    }

    /// A fix that adds `fields` to `entry`.
    func adding(_ fields: [(name: String, value: String)], to entry: Entry) -> IssueFix {
        fix([insertion(of: fields, in: entry)], "Add", fields.map { "\($0.name) = {\($0.value)}" }.joined(separator: ", "))
    }
    func adding(_ name: String, _ value: String, to entry: Entry) -> IssueFix { adding([(name, value)], to: entry) }

    private struct Reader {
        let u: [UInt16]
        var i = 0
        var entries: [Entry] = [], strings: Set<String> = []

        init(u: [UInt16]) { self.u = u }

        private static let at = UInt16(64), equals = UInt16(61), quote = UInt16(34), hash = UInt16(35), openParen = UInt16(40), closeParen = UInt16(41)

        mutating func blanks() { while i < u.count, TeXChar.isBlank(u[i]) { i += 1 } }

        /// A name: up to white space or one of BibTeX's own characters.
        mutating func name() -> NSRange {
            let start = i
            while i < u.count, !TeXChar.isBlank(u[i]), !"\"#%'(),={}".utf16.contains(u[i]) { i += 1 }
            return NSRange(location: start, length: i - start)
        }

        func string(_ r: NSRange) -> String { String(decoding: u[r.location..<NSMaxRange(r)], as: UTF16.self) }

        mutating func read() {
            while let at = u[i...].firstIndex(of: Self.at) {
                i = at + 1
                blanks()
                let typeRange = name(), type = string(typeRange).lowercased()
                blanks()
                guard type != "comment", i < u.count, u[i] == TeXChar.openBrace || u[i] == Self.openParen else { continue }
                let closer = u[i] == TeXChar.openBrace ? TeXChar.closeBrace : Self.closeParen
                i += 1
                blanks()
                if type == "preamble" { _ = value(); continue }
                if type == "string" {
                    strings.insert(string(name()).lowercased())
                    blanks()
                    if i < u.count, u[i] == Self.equals { i += 1; _ = value() }
                    continue
                }
                entry(at: at, type: type, typeRange, closer)
            }
        }

        private mutating func entry(at start: Int, type: String, _ typeRange: NSRange, _ closer: UInt16) {
            // BibTeX takes a key up to a comma, white space or the end.
            let from = i
            while i < u.count, !TeXChar.isBlank(u[i]), u[i] != TeXChar.comma, u[i] != TeXChar.closeBrace { i += 1 }
            let keyRange = NSRange(location: from, length: i - from), key = string(keyRange)
            var fields: [Field] = [], slip: Slip?, comments: [NSRange] = []
            blanks()
            if i < u.count, u[i] != TeXChar.comma, u[i] != closer {
                // `{key author = …`, or a key in two words.
                let after = i, word = name()
                blanks()
                if i < u.count, u[i] == TeXChar.comma {
                    let whole = NSRange(location: from, length: NSMaxRange(word) - from)
                    slip = Slip(message: "The key “\(string(whole))” has a space, so this entry is skipped", range: whole, action: "Make it", label: string(whole).filter { !$0.isWhitespace },
                                insert: string(whole).filter { !$0.isWhitespace })
                } else {
                    slip = Slip(message: "There is no comma after the key “\(key)”, so this entry is skipped", range: NSRange(location: NSMaxRange(keyRange), length: 0), action: "Add", label: "“,”", insert: ",")
                    i = after
                }
            }
            while i < u.count {
                while i < u.count, TeXChar.isBlank(u[i]) || u[i] == TeXChar.comma { i += 1 }
                guard i < u.count, u[i] != closer else { i = min(i + 1, u.count); break }
                if u[i] == TeXChar.percent {
                    let end = u[i...].firstIndex(of: TeXChar.newline) ?? u.count
                    comments.append(NSRange(location: i, length: end - i))
                    i = end
                    continue
                }
                if startsEntry(at: i) {
                    let end = fields.last.map { NSMaxRange($0.source) } ?? NSMaxRange(keyRange)
                    slip = slip ?? Slip(message: "“\(key)” is never closed, so what follows it is skipped", range: NSRange(location: end, length: 0), action: "Add", label: "“}”", insert: "\n}")
                    break
                }
                let nameRange = name(), field = string(nameRange).lowercased()
                blanks()
                guard !field.isEmpty, i < u.count else { break }
                if u[i] != Self.equals {
                    guard u[i] == TeXChar.openBrace || u[i] == Self.quote else { break }
                    slip = slip ?? Slip(message: "There is no “=” after “\(string(nameRange))”, so the rest of this entry is skipped", range: NSRange(location: NSMaxRange(nameRange), length: 0),
                                        action: "Add", label: "“=”", insert: " =")
                } else { i += 1 }
                let value = value()
                fields.append(Field(name: field, nameRange: nameRange, source: value.source, value: value.inside, isBare: value.isBare))
                if let end = value.unclosed {
                    slip = slip ?? Slip(message: "“\(string(nameRange))” is never closed, so it swallows the fields after it", range: NSRange(location: end, length: 0),
                                        action: "Add", label: "“}”", insert: "}")
                }
                let end = NSMaxRange(value.source)
                blanks()
                // The next thing is a field, with no comma between.
                if i < u.count, u[i] != TeXChar.comma, u[i] != closer, slip == nil, isField(at: i) {
                    slip = Slip(message: "There is no comma after “\(string(nameRange))”, so the rest of this entry is skipped", range: NSRange(location: end, length: 0), action: "Add", label: "“,”", insert: ",")
                }
            }
            entries.append(Entry(type: type, key: key, range: NSRange(location: start, length: i - start), typeRange: typeRange, keyRange: keyRange, fields: fields, slip: slip, comments: comments))
        }

        /// Whether `name = {`, `name = "` or `name = 12` stands at `k`, of a field that BibTeX knows.
        private func isField(at k: Int) -> Bool {
            var r = self
            r.i = k
            r.blanks()
            let n = r.string(r.name()).lowercased()
            r.blanks()
            guard BibFields.known.contains(n), r.i < u.count, u[r.i] == Self.equals else { return false }
            r.i += 1
            r.blanks()
            return r.i < u.count && (u[r.i] == TeXChar.openBrace || u[r.i] == Self.quote || (48...57).contains(u[r.i]))
        }

        /// Read a value: parts joined by `#`. `unclosed`: where the `}` it lacks belongs.
        private mutating func value() -> (source: NSRange, inside: NSRange, isBare: Bool, unclosed: Int?) {
            blanks()
            let start = i
            var parts = 0, inside = NSRange(location: i, length: 0), bare = false, unclosed: Int?
            while i < u.count {
                parts += 1
                let from = i
                if u[i] == TeXChar.openBrace || u[i] == Self.quote {
                    let quoted = u[i] == Self.quote
                    var depth = quoted ? 0 : 1, next: Int?
                    i += 1
                    while i < u.count {
                        if u[i] == TeXChar.openBrace { depth += 1 }
                        if u[i] == TeXChar.closeBrace { depth -= 1 }
                        if quoted ? depth == 0 && u[i] == Self.quote : depth == 0 { break }
                        // A line that starts another field or entry: this value should have ended before it.
                        if next == nil, u[i] == TeXChar.newline, isField(at: i) || startsEntry(at: i + 1) { next = i }
                        i += 1
                    }
                    // Closed by its entry's own `}`: a value whose last line is `…,` before that brace.
                    if next == nil, !quoted, i < u.count, lineIsCloser(i), endsFile(after: i + 1), text(before: i) == TeXChar.comma { next = i }
                    if let next, !quoted {
                        i = next
                        while i > from + 1, TeXChar.isBlank(u[i - 1]) || u[i - 1] == TeXChar.comma || startsEntry(at: next + 1) && u[i - 1] == TeXChar.closeBrace && lineIsCloser(i - 1) { i -= 1 }
                        unclosed = i
                        inside = NSRange(location: from + 1, length: i - from - 1)
                        break
                    }
                    inside = NSRange(location: from + 1, length: i - from - 1)
                    i = min(i + 1, u.count)
                } else {
                    let r = name()
                    if r.length == 0 { break }
                    (inside, bare) = (r, true)
                }
                let end = i
                blanks()
                if i < u.count, u[i] == Self.hash { i += 1; blanks() } else { i = end; break }
            }
            let source = NSRange(location: start, length: i - start)
            return (source, parts > 1 ? source : inside, bare && parts == 1, unclosed)
        }

        /// Whether the brace at `k` is alone on its line, as an entry's last one is.
        private func lineIsCloser(_ k: Int) -> Bool {
            var j = k - 1
            while j >= 0, u[j] == TeXChar.space || u[j] == TeXChar.tab { j -= 1 }
            return j < 0 || u[j] == TeXChar.newline
        }

        /// The last character before `k` that isn't blank.
        private func text(before k: Int) -> UInt16? { u[..<k].last { !TeXChar.isBlank($0) } }

        /// Whether nothing or another entry comes after `k`.
        private func endsFile(after k: Int) -> Bool { u[k...].firstIndex { !TeXChar.isBlank($0) }.map(startsEntry) ?? true }

        private func startsEntry(at k: Int) -> Bool {
            guard k < u.count, u[k] == Self.at else { return false }
            var r = self
            r.i = k + 1
            let n = r.name()
            r.blanks()
            return n.length > 0 && r.i < u.count && (u[r.i] == TeXChar.openBrace || u[r.i] == Self.openParen)
        }
    }
}

/// The names BibTeX's styles and biblatex give to fields and entry types.
enum BibFields {
    static let core = ["address", "author", "booktitle", "chapter", "edition", "editor", "howpublished", "institution", "journal", "month", "note", "number",
                       "organization", "pages", "publisher", "school", "series", "title", "type", "volume", "year"]
    static let known = Set(core + ["annote", "archive", "archiveprefix", "abstract", "adsnote", "adsurl", "bdsk-url-1", "collaboration", "crossref", "date", "date-added", "date-modified", "day", "doi",
                                   "eid", "eprint", "eprintclass", "eprinttype", "eventtitle", "file", "isbn", "issn", "issue", "issue_date", "journaltitle", "key", "keywords", "langid", "language", "location",
                                   "maintitle", "mrclass", "mrnumber", "mrreviewer", "numpages", "options", "origdate", "pagetotal", "pmid", "primaryclass", "publicationstatus", "pubstate", "related",
                                   "reportnumber", "shortauthor", "shortjournal", "shorttitle", "slaccitation", "subtitle", "translator", "url", "urldate", "urlnote", "venue", "version", "zblnumber"])
    /// Fields whose value isn't typeset as text. (biblatex has TeX read an abstract, though it prints none.)
    static let verbatim: Set<String> = ["adsurl", "archiveprefix", "bdsk-url-1", "crossref", "doi", "eprint", "file", "key", "keywords", "options", "primaryclass", "url"]

    /// What biblatex, or habit, calls a field that BibTeX's styles know by another name.
    static let aliases = ["journaltitle": "journal", "location": "address", "date": "year", "eprinttype": "archiveprefix", "eprintclass": "primaryclass", "eid": "pages",
                          "page": "pages", "authors": "author", "editors": "editor", "vol": "volume", "no": "number", "link": "url", "uri": "url", "arxiv": "eprint", "arxivid": "eprint",
                          "organisation": "organization"]
    static let types: Set<String> = ["article", "book", "booklet", "inbook", "incollection", "inproceedings", "conference", "manual", "mastersthesis", "misc", "phdthesis", "proceedings", "techreport", "unpublished"]
    /// biblatex's types, as BibTeX's styles know them.
    static let typeAliases = ["online": "misc", "electronic": "misc", "www": "misc", "software": "misc", "dataset": "misc", "thesis": "phdthesis", "report": "techreport", "preprint": "misc",
                              "mvbook": "book", "collection": "book", "bookinbook": "inbook", "suppbook": "inbook", "periodical": "misc", "patent": "misc"]
}

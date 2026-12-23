import Foundation

/// What a publisher or arXiv says of one work, looked up by the numbers its entry gives. Only when
/// you ask for it: the DOI goes to Crossref and the arXiv number to arXiv. For an entry without a DOI,
/// Crossref gets its title and authors. Nothing else is sent.
struct BibRecord {
    var title = ""
    var people: [Person] = []
    /// Whether they are the editors of a book, not its authors.
    var isEdited = false
    /// Its journal's names, the short one first if there is one.
    var journals: [String] = []
    var volume = "", number = ""
    /// The pages, and the article number: whichever there are, the one to write first.
    var pages: [String] = []
    /// The years it may be dated by, the one to write first.
    var years: [String] = []
    var doi = ""
    /// arXiv's class of it, as `math.NT`.
    var archiveClass = ""
    /// Its title has a formula that TeX can't be given: to read, not to copy.
    var hasForeignMath = false
    /// A retraction or an erratum, and where to read it.
    var notices: [String] = []
}

/// What a work is looked up by.
enum BibNumber: Equatable {
    case doi(String), arXiv(String), title(String, authors: [String], isBook: Bool)

    /// All to ask for an entry: the first says what the work is, the next what else there is to it.
    static func all(_ entry: BibFile.Entry, in file: BibFile) -> [BibNumber] {
        let first = BibNumber(entry, in: file), title = BibNumber(title: entry, in: file)
        switch first {
        case nil: return title.map { [$0] } ?? []
        case .doi: return [first!] + (BibNumber(entry, in: file, isPreprint: true).map { [$0] } ?? [])
        // A preprint may have been published since.
        default: return [first!] + (["journal", "journaltitle"].compactMap { file.value(entry, $0) }.contains { $0.range(of: "arxiv", options: .caseInsensitive) == nil } ? [] : title.map { [$0] } ?? [])
        }
    }

    /// By its title and authors, as they look.
    init?(title entry: BibFile.Entry, in file: BibFile) {
        guard let title = file.value(entry, "title"), let people = file.value(entry, "author") ?? file.value(entry, "editor"), case let plain = BibPrinted.flat(title) as String, plain.count > 3 else { return nil }
        self = .title(plain, authors: BibNames.split(people).filter { $0.lowercased() != "others" }.prefix(5).map { BibText.plain(BibNames.parts($0).last) }, isBook: ["book", "proceedings", "collection", "mvbook"].contains(entry.type))
    }

    init?(_ entry: BibFile.Entry, in file: BibFile, isPreprint: Bool = false) {
        let all = ["doi", "eprint", "url", "journal", "note", "howpublished"].compactMap { name in file.value(entry, name).map { (name, $0.replacingOccurrences(of: "\\_", with: "_")) } }
        func first(_ pattern: String, in names: Set<String>) -> String? {
            all.lazy.filter { names.contains($0.0) }.compactMap { _, v in
                let ns = v as NSString
                return try! NSRegularExpression(pattern: pattern, options: .caseInsensitive).firstMatch(in: v, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
            }.first
        }
        let id = #"(\d{4}\.\d{4,5}(?:v\d+)?|[a-z-]+(?:\.[a-z]{2})?/\d{7}(?:v\d+)?)"#
        // arXiv's own DOIs aren't Crossref's.
        if let n = first(#"10\.48550/arxiv\."# + id, in: ["doi", "url"]) { self = .arXiv(n); return }
        if !isPreprint, let n = first(#"(10\.\d{4,9}/[^\s{}"]+)"#, in: ["doi"]) ?? first(#"doi\.org/(10\.\d{4,9}/[^\s{}"]+)"#, in: ["url", "note", "howpublished"]) { self = .doi(n); return }
        let isElsewhere = (file.value(entry, "archiveprefix") ?? file.value(entry, "eprinttype")).map { $0.lowercased() != "arxiv" } ?? false
        if !isElsewhere, let n = first(#"^\s*(?:arxiv:\s*)?"# + id, in: ["eprint"]) { self = .arXiv(n); return }
        if !isElsewhere, let n = file.value(entry, "eprint"), n.range(of: #"^\d{7}$"#, options: .regularExpression) != nil, let c = file.value(entry, "primaryclass") {
            self = .arXiv(c.prefix { $0 != "." } + "/" + n)
            return
        }
        guard let n = first(#"arxiv(?:\.org/(?:abs|pdf)/|:\s*|\s+)"# + id, in: ["url", "journal", "note", "howpublished"]) else { return nil }
        self = .arXiv(n)
    }

    var value: String { switch self { case .doi(let n), .arXiv(let n), .title(let n, _, _): return n } }
    var service: String { if case .arXiv = self { return "arXiv" } else { return "Crossref" } }

    var url: URL {
        switch self {
        case .doi(let n):
            return URL(string: "https://api.crossref.org/works/" + n.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))!)!
        case .title(let title, let authors, let isBook):
            var c = URLComponents(string: "https://api.crossref.org/works")!
            c.queryItems = [URLQueryItem(name: "query.bibliographic", value: title), URLQueryItem(name: "query.author", value: authors.joined(separator: " ")), URLQueryItem(name: "rows", value: "5")]
                + (isBook ? [URLQueryItem(name: "filter", value: "type:book,type:monograph,type:edited-book,type:reference-book")] : [])
            return c.url!
        case .arXiv(let n):
            var c = URLComponents(string: "https://export.arxiv.org/api/query")!
            c.queryItems = [URLQueryItem(name: "id_list", value: n)]
            return c.url!
        }
    }

    struct Failure: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    /// Ask for the record.
    func lookUp() async throws -> BibRecord {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Leaf", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)            // no cookies, nothing kept
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || status == 400 { throw unknown }
        guard status == 200 else { throw Failure(reason: status == 429 ? "\(service) has had too many questions for now. Try again in a minute." : "\(service) couldn't answer (error \(status)). Try again later.") }
        return try read(data)
    }

    private var unknown: Failure {
        if case .doi = self { return Failure(reason: "Crossref has no record of \(value). Check it for a slip. A few services, such as Zenodo, register their DOIs elsewhere.") }
        if case .title = self { return Failure(reason: "Crossref has no work with this title and these authors. That alone is no sign of a mistake: many theses, preprints and older books aren't there.") }
        return Failure(reason: "arXiv has no paper with the number \(value). Check it for a slip.")
    }

    /// The record in what the service answered.
    func read(_ data: Data) throws -> BibRecord {
        if service == "Crossref" {
            guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let work = all["message"] as? [String: Any] else { throw Failure(reason: "Crossref's answer couldn't be read.") }
            guard case .title(let title, let authors, let isBook) = self else { return BibRecord(crossref: work) }
            let found = (work["items"] as? [[String: Any]] ?? []).filter { isBook == ($0["type"] as? String ?? "").contains(#/book$|monograph/#) }.map(BibRecord.init(crossref:))
            guard let same = found.first(where: { BibComparison.isSame(title, $0.title, subtitle: isBook) && $0.isBy(authors) }) else { throw unknown }
            return same
        }
        guard let feed = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever) else { throw Failure(reason: "arXiv's answer couldn't be read.") }
        // For a number it doesn't know, the feed is empty or its entry is an error.
        guard let entry = try feed.nodes(forXPath: "//*[local-name()='entry']").first, let record = BibRecord(arXiv: entry) else { throw unknown }
        return record
    }
}

extension BibRecord {
    fileprivate init(crossref work: [String: Any]) {
        let text = { (name: String) in (work[name] as? String ?? (work[name] as? [String])?.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let coded = Formulas(text("title"), published: true)
        hasForeignMath = !coded.isWhole
        // The notices say this better.
        title = coded.tex.replacingOccurrences(of: #"^(RETRACTED|WITHDRAWN)( ARTICLE)?: "#, with: "", options: .regularExpression)
        let authors = work["author"] as? [[String: Any]] ?? []
        isEdited = work["type"] as? String == "edited-book" || authors.isEmpty && ["book", "monograph", "proceedings"].contains(work["type"] as? String)
        people = (authors.isEmpty && isEdited ? work["editor"] as? [[String: Any]] ?? [] : authors).compactMap { a in
            let text = { (k: String) in Formulas(a[k] as? String ?? "", published: true).tex }
            guard a["family"] is String else { return text("name").isEmpty ? nil : Person(group: text("name")) }
            return Person(family: text("family"), given: text("given"), suffix: text("suffix"))
        }
        journals = ["short-container-title", "container-title"].map { Formulas(text($0), published: true).tex }.filter { !$0.isEmpty }
        (volume, number, doi) = (text("volume"), text("issue"), text("DOI"))
        pages = ["article-number", "page"].map(text).filter { !$0.isEmpty }
        years = ["published-print", "issued", "published-online"].compactMap { name in
            ((work[name] as? [String: Any])?["date-parts"] as? [[Any]])?.first?.first.flatMap { $0 as? Int }.map(String.init)
        }
        var seen = Set<String>()
        notices = (work["updated-by"] as? [[String: Any]] ?? []).compactMap { u in
            guard let doi = u["DOI"] as? String, let type = u["type"] as? String, seen.insert(doi.lowercased()).inserted else { return nil }
            let kinds = ["retraction": "It was retracted", "withdrawal": "It was withdrawn", "removal": "It was removed", "erratum": "It has an erratum", "correction": "It has a correction",
                         "corrigendum": "It has a corrigendum", "expression_of_concern": "The journal has expressed concern about it"]
            return kinds[type].map { "\($0): doi.org/\(doi)" }
        }
    }

    fileprivate init?(arXiv entry: XMLNode) {
        let texts = { (path: String) in ((try? entry.nodes(forXPath: path)) ?? []).compactMap { $0.stringValue.map(Self.oneLine) } }
        let text = { (name: String) in texts("*[local-name()='\(name)']").first ?? "" }
        guard !text("published").isEmpty, !text("id").contains("/api/errors"), text("title") != "Error" else { return nil }
        title = Formulas(text("title"), published: true).tex
        people = texts("*[local-name()='author']/*[local-name()='name']").map(Person.init(whole:))
        years = ["published", "updated"].map { String(text($0).prefix(4)) }
        doi = text("doi")
        archiveClass = ((try? entry.nodes(forXPath: "*[local-name()='primary_category']/@term")) ?? []).first?.stringValue ?? ""
        let journal = text("journal_ref")
        if !journal.isEmpty { notices = ["It has been published: \(journal)"] }
    }

    /// Whether one of `authors`, by their last names, wrote it.
    func isBy(_ authors: [String]) -> Bool {
        let theirs = BibNames.lastNames(people.map(\.name))
        return authors.contains { !BibNames.Person.keys($0).isDisjoint(with: theirs) }
    }

    static func oneLine(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// An entry to look up.
struct BibQuery: Identifiable {
    let file: BibFile, entry: BibFile.Entry, numbers: [BibNumber]
    /// Whether Biber reads it, which knows letters that BibTeX wants as commands.
    let isBiblatex: Bool
    var id: String { file.path + "|" + entry.key }
}

/// Where an entry and the record of its work part ways.
struct BibComparison {
    struct Difference: Identifiable {
        /// The field, by the name it has in the entry.
        let field: String
        /// Empty when the entry has no such field.
        let yours: String, theirs: String
        /// What makes the entry say `theirs`; nil when that can't be written in one go.
        let edit: (range: NSRange, new: String)?
        var id: String { field }
        var canTake: Bool { edit != nil || yours.isEmpty }
    }

    let differences: [Difference]
    /// How many fields say the same.
    let agreeing: Int

    init(_ entry: BibFile.Entry, in file: BibFile, with record: BibRecord, from number: BibNumber, isBiblatex: Bool) {
        var found: [Difference] = [], agreeing = 0
        let isArXiv = { if case .arXiv = number { return true } else { return false } }()
        /// `field`, or one of its other names, against `theirs`.
        func compare(_ names: [String], _ theirs: String, adds: Bool = true, canWrite: Bool = true, _ agrees: (String) -> Bool) {
            guard !theirs.isEmpty else { return }
            let theirs = ["doi", "author"].contains(names[0]) ? theirs : Formulas(theirs).tex
            let f = names.lazy.compactMap { entry[$0] }.first { !file.value($0).allSatisfy(\.isWhitespace) }
            guard let f else {
                if adds, canWrite { found.append(Difference(field: names[0], yours: "", theirs: theirs, edit: nil)) }
                return
            }
            let yours = file.value(f)
            if f.isBare, !yours.allSatisfy(\.isNumber) { return }               // an @string, or parts joined by #
            if agrees(yours) { agreeing += 1; return }
            let new = f.isBare && !theirs.allSatisfy(\.isNumber) ? "{\(theirs)}" : theirs
            found.append(Difference(field: f.name, yours: yours, theirs: theirs, edit: canWrite ? (f.value, new) : nil))
        }

        // The entry's own words and formulas stay where they print the same.
        let title = entry["title"].flatMap { Formulas.matched(file.value($0), to: record.title) } ?? Formulas.shielded(record.title)
        // An online edition may have a year of its own, and leave out the subtitle.
        let isBook = { if case .title(_, _, let isBook) = number { return isBook } else { return false } }()
        compare(["title"], title, canWrite: !record.hasForeignMath) { isBook || $0 == title || Self.plain($0) == Self.plain(title) && !record.title.contains("$") }
        let role = record.isEdited ? "editor" : "author", authors = record.authors(for: file.value(entry, role) ?? file.value(entry, "author") ?? "", isBiblatex: isBiblatex)
        if record.isEdited, entry[role] == nil, let f = entry["author"] {
            found.append(Difference(field: role, yours: "author = \(file.value(f))", theirs: "editor = \(file.value(f))", edit: (f.nameRange, role)))
        } else { compare([role], record.people.isEmpty ? "" : authors) { $0 == authors } }
        let isPublished = ["journal", "journaltitle"].contains { file.value(entry, $0) != nil }
        if !isArXiv {
            let usual = entry.type == "article", byYear = record.years.contains(record.volume)
            let abbreviates = (entry["journal"] ?? entry["journaltitle"]).map { file.value($0).contains(".") } ?? true
            compare(usual ? ["journal", "journaltitle"] : ["booktitle"], (abbreviates ? record.journals.first : record.journals.last) ?? "", adds: usual) { yours in
                // `SIGMA. Symmetry, Integrability…` has the short name before the long one.
                let long = yours.replacingOccurrences(of: #"^\p{Lu}{3,}[.:]\s+"#, with: "", options: .regularExpression)
                return record.journals.contains { Self.sameJournal(yours, $0) || Self.sameJournal(long, $0) }
            }
            // A journal whose volume is the year goes by its month, as `08` (JHEP) or `0408` (JSTAT).
            let volumes = byYear ? [record.volume, record.number, record.volume.suffix(2) + record.number] : [record.volume]
            compare(["volume"], byYear ? record.number : record.volume, adds: usual) { yours in volumes.contains { Self.plain($0) == Self.plain(yours) } }
            if !byYear { compare(["number", "issue"], record.number, adds: false) { Self.plain($0) == Self.plain(record.number) } }
            let first = { (s: String) in Self.plain(String(s.drop { !$0.isLetter && !$0.isNumber }.prefix { $0.isLetter || $0.isNumber })) }
            compare(["pages", "eid"], record.pages.first.map { $0.replacingOccurrences(of: #"\s*[-–]+\s*"#, with: "--", options: .regularExpression) } ?? "", adds: usual) { yours in
                // The first page alone, where the record has the last too.
                let isRange = { (s: String) in s.range(of: #"\w\s*[-–]+\s*\w"#, options: .regularExpression) != nil }
                return record.pages.contains { first($0) == first(yours) && (isRange(yours) || !isRange($0) || record.pages.count > 1) }
            }
        }
        if !isBook, !isArXiv || !isPublished {
            compare(["year", "date"], record.years.first ?? "") { yours in record.years.contains { yours.trimmingCharacters(in: .whitespaces).hasPrefix($0) } }
        }
        if isArXiv { compare(["primaryclass", "eprintclass"], record.archiveClass, adds: false) { $0.trimmingCharacters(in: .whitespaces) == record.archiveClass } }
        if entry["doi"] == nil || isArXiv { compare(["doi"], record.doi) { $0.lowercased().contains(record.doi.lowercased()) } }
        (differences, self.agreeing) = (found, agreeing)
    }

    /// The text of `file` with `chosen` made as the record has them.
    static func apply(_ chosen: [Difference], to entry: BibFile.Entry, in file: BibFile) -> String {
        let missing = chosen.filter { $0.yours.isEmpty }.map { (name: $0.field, value: $0.theirs) }
        let edits = chosen.compactMap(\.edit) + (missing.isEmpty ? [] : [file.insertion(of: missing, in: entry)])
        let new = NSMutableString(string: file.text as String)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) { new.replaceCharacters(in: e.range, with: e.new) }
        return new as String
    }

    /// What a second record says, beside the first: a preprint's class or that it is another paper, or where a preprint was published.
    func adding(_ second: BibRecord, from number: BibNumber, to entry: BibFile.Entry, in file: BibFile) -> (comparison: BibComparison, notice: String?) {
        if case .arXiv(let n) = number {
            guard second.isBy(BibNames.split(file.value(entry, "author") ?? "").map { BibText.plain(BibNames.parts($0).last) }) || Self.isSame(file.value(entry, "title") ?? "", second.title) else {
                return (self, "arXiv:\(n) is another paper: “\(BibPrinted.flat(second.title) as String)”")
            }
            guard !second.archiveClass.isEmpty, let f = entry["primaryclass"] ?? entry["eprintclass"], case let yours = file.value(f), yours.trimmingCharacters(in: .whitespaces) != second.archiveClass else { return (self, nil) }
            return (BibComparison(differences: differences + [Difference(field: f.name, yours: yours, theirs: second.archiveClass, edit: (f.value, second.archiveClass))], agreeing: agreeing), nil)
        }
        let place = [second.journals.last ?? "", second.volume, second.years.first.map { "(\($0))" } ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        return (self, second.journals.isEmpty || second.doi.isEmpty || differences.contains { $0.field == "doi" } ? nil : "It has been published: \(place), doi.org/\(second.doi)")
    }

    private init(differences: [Difference], agreeing: Int) { (self.differences, self.agreeing) = (differences, agreeing) }

    // MARK: The same, written otherwise

    /// One title, or one of a book whose `subtitle` the other leaves out.
    static func isSame(_ a: String, _ b: String, subtitle: Bool = false) -> Bool {
        let (a, b) = (BibPrinted.flat(a) as String, BibPrinted.flat(b) as String), main = { (s: String) in plain(String(s.prefix { $0 != ":" })) }
        return plain(a) == plain(b) || subtitle && a.contains(":") != b.contains(":") && main(a) == main(b) && main(a).count > 9
    }

    /// Letters and digits alone, without accents, TeX's or Unicode's, or a number's leading zeros.
    private static func plain(_ s: String) -> String {
        var t = s
        if s.contains("\\") || !s.allSatisfy(\.isASCII) {
            for (p, new) in [(#"\\(?:aa|AA)(?![A-Za-z])"#, "a"), (#"\\(ss|ae|AE|oe|OE|o|O|l|L|i|j)(?![A-Za-z])"#, "$1"), (#"\\(?:[A-Za-z]+|.)"#, "")] { t = t.replacingOccurrences(of: p, with: new, options: .regularExpression) }
            for (c, new) in ["ø": "o", "Ø": "o", "ł": "l", "Ł": "l", "ß": "ss", "æ": "ae", "Æ": "ae", "œ": "oe", "đ": "d", "ı": "i"] { t = t.replacingOccurrences(of: c, with: new) }
            t = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
        }
        t = t.lowercased().filter { $0.isLetter || $0.isNumber }
        return t.allSatisfy(\.isNumber) ? String(t.drop { $0 == "0" }) : t
    }

    /// `Phys. Rev. Lett.`, `PRL` and `Physical Review Letters` are one journal.
    static func sameJournal(_ a: String, _ b: String) -> Bool {
        // A command names one journal: `\apj` and `\apjl` are two.
        if a.hasPrefix("\\") || b.hasPrefix("\\") { return a == b }
        if plain(a) == plain(b) { return true }
        let small: Set<String> = ["of", "the", "and", "in", "for", "on", "de", "la", "a"]
        let words = { (s: String) in s.replacingOccurrences(of: "\\", with: "").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }
        let main = { (w: [String]) in w.enumerated().filter { $0.offset > 0 && !($0.element == $0.element.uppercased()) ? !small.contains($0.element.lowercased()) : true }.map { $0.element.lowercased() } }
        let acronyms = Set((words(a) + words(b)).filter { (2...4).contains($0.count) && $0 == $0.uppercased() }.map { $0.lowercased() })
        /// Whether `s` abbreviates `l`: its letters, in order, from the first.
        func shortens(_ s: String, _ l: String) -> Bool {
            // An acronym is short already: `A\&A` isn't `ARA\&A`.
            guard s.first == l.first, s == l || !acronyms.contains(l) else { return false }
            // A long one only leaves out the end: `Hydrology` isn't `Hydrometeorology`.
            if s.count > 5 { return l.hasPrefix(s) }
            var rest = l[...]
            return s.allSatisfy { c in guard let i = rest.firstIndex(of: c) else { return false }; rest = rest[rest.index(after: i)...]; return true }
        }
        // A journal's section may leave out what follows its letter: `J. Phys. A`.
        for (x, y) in [(a, b), (b, a)] {
            // One letter at the end is a section: `Physical Review A` isn't `Physical Review Applied`.
            if let section = words(x).last, section.count == 1, section != "J", !x.hasSuffix("."), words(x).count > 2, words(y).last!.count > 1, !y.contains(":"), !y.contains("(") { return false }
            for long in Set([y, y.range(of: #"(?<=\s\p{Lu}):|\("#, options: .regularExpression).map { String(y[..<$0.lowerBound]) } ?? y]) {
                let s = main(words(x)), l = main(words(long))
                // One word is too little to go by: `Neuron` isn't `Neuroscience`.
                if s.count == l.count, s.count > 1, zip(s, l).allSatisfy({ shortens($0, $1) || shortens($1, $0) }) { return true }
                if s.count == 1, l.count > 1, s[0] == String(l.compactMap(\.first)) { return true }
            }
        }
        return false
    }
}

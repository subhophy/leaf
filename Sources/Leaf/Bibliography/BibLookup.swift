import Foundation

/// What a publisher or arXiv says of one work, looked up by the number its entry gives. Only when
/// you ask for it: the DOI goes to Crossref, or the arXiv number to arXiv, and nothing else.
struct BibRecord {
    struct Person { let last: String, first: String, suffix: String }

    var title = ""
    var people: [Person] = []
    /// Its journal's names, the short one first if there is one.
    var journals: [String] = []
    var volume = "", number = ""
    /// The pages, and the article number: whichever there are, the one to write first.
    var pages: [String] = []
    /// The years it may be dated by, the one to write first.
    var years: [String] = []
    var doi = ""
    /// Its own title has formulas, which come as MathML: to read, not to copy.
    var hasMathML = false
    /// A retraction or an erratum, and where to read it.
    var notices: [String] = []
}

/// The number a work is looked up by.
enum BibNumber: Equatable {
    case doi(String), arXiv(String)

    init?(_ entry: BibFile.Entry, in file: BibFile) {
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
        if let n = first(#"(10\.\d{4,9}/[^\s{}"]+)"#, in: ["doi"]) ?? first(#"doi\.org/(10\.\d{4,9}/[^\s{}"]+)"#, in: ["url", "note", "howpublished"]) { self = .doi(n); return }
        let isElsewhere = (file.value(entry, "archiveprefix") ?? file.value(entry, "eprinttype")).map { $0.lowercased() != "arxiv" } ?? false
        if !isElsewhere, let n = first(#"^\s*(?:arxiv:\s*)?"# + id, in: ["eprint"]) { self = .arXiv(n); return }
        if !isElsewhere, let n = file.value(entry, "eprint"), n.range(of: #"^\d{7}$"#, options: .regularExpression) != nil, let c = file.value(entry, "primaryclass") {
            self = .arXiv(c.prefix { $0 != "." } + "/" + n)
            return
        }
        guard let n = first(#"arxiv(?:\.org/(?:abs|pdf)/|:\s*|\s+)"# + id, in: ["url", "journal", "note", "howpublished"]) else { return nil }
        self = .arXiv(n)
    }

    var value: String { switch self { case .doi(let n), .arXiv(let n): return n } }
    var service: String { if case .doi = self { return "Crossref" } else { return "arXiv" } }

    var url: URL {
        switch self {
        case .doi(let n):
            return URL(string: "https://api.crossref.org/works/" + n.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))!)!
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
        return Failure(reason: "arXiv has no paper with the number \(value). Check it for a slip.")
    }

    /// The record in what the service answered.
    func read(_ data: Data) throws -> BibRecord {
        if case .doi = self {
            guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let work = all["message"] as? [String: Any] else { throw Failure(reason: "Crossref's answer couldn't be read.") }
            return BibRecord(crossref: work)
        }
        guard let feed = try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever) else { throw Failure(reason: "arXiv's answer couldn't be read.") }
        // For a number it doesn't know, the feed is empty or its entry is an error.
        guard let entry = try feed.nodes(forXPath: "//*[local-name()='entry']").first, let record = BibRecord(arXiv: entry) else { throw unknown }
        return record
    }
}

private extension BibRecord {
    init(crossref work: [String: Any]) {
        let text = { (name: String) in (work[name] as? String ?? (work[name] as? [String])?.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let raw = text("title")
        hasMathML = raw.contains("<mml:") || raw.contains("<math")
        // The notices say this better.
        title = Self.oneLine(BibText.withoutWebFormatting(raw)).replacingOccurrences(of: #"^(RETRACTED|WITHDRAWN)( ARTICLE)?: "#, with: "", options: .regularExpression)
        people = (work["author"] as? [[String: Any]] ?? []).compactMap { a in
            guard let last = a["family"] as? String else { return nil }
            // Some publishers send the whole name as the last one.
            if a["given"] == nil, last.contains(" "), !BibNames.isOrganisation(last) { return Self.person(last) }
            return Person(last: last, first: a["given"] as? String ?? "", suffix: a["suffix"] as? String ?? "")
        }
        journals = ["short-container-title", "container-title"].map { BibText.withoutWebFormatting(text($0)) }.filter { !$0.isEmpty }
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

    init?(arXiv entry: XMLNode) {
        let texts = { (path: String) in ((try? entry.nodes(forXPath: path)) ?? []).compactMap { $0.stringValue.map(Self.oneLine) } }
        let text = { (name: String) in texts("*[local-name()='\(name)']").first ?? "" }
        guard !text("published").isEmpty, !text("id").contains("/api/errors"), text("title") != "Error" else { return nil }
        title = text("title")
        people = texts("*[local-name()='author']/*[local-name()='name']").map(Self.person)
        years = ["published", "updated"].map { String(text($0).prefix(4)) }
        doi = text("doi")
        let journal = text("journal_ref")
        if !journal.isEmpty { notices = ["It has been published: \(journal)"] }
    }

    static func oneLine(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// `Jan van der Berg Jr.` in its parts: a last name starts at its first small word.
    static func person(_ name: String) -> Person {
        var words = name.split(separator: " ").map(String.init), suffix = ""
        if words.count > 2, words.last!.range(of: #"^([JS]r\.?|II|III|IV)$"#, options: .regularExpression) != nil { suffix = words.removeLast() }
        let from = words.dropFirst().dropLast().firstIndex { $0.first!.isLowercase } ?? words.count - 1
        return Person(last: words[from...].joined(separator: " "), first: words[..<from].joined(separator: " "), suffix: suffix)
    }
}

/// An entry to look up.
struct BibQuery: Identifiable {
    let file: BibFile, entry: BibFile.Entry, number: BibNumber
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

    init(_ entry: BibFile.Entry, in file: BibFile, with record: BibRecord, from number: BibNumber) {
        var found: [Difference] = [], agreeing = 0
        let isArXiv = { if case .arXiv = number { return true } else { return false } }()
        /// `field`, or one of its other names, against `theirs`.
        func compare(_ names: [String], _ theirs: String, adds: Bool = true, canWrite: Bool = true, _ agrees: (String) -> Bool) {
            guard !theirs.isEmpty else { return }
            let theirs = names[0] == "doi" ? theirs : BibText.escaped(theirs).0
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

        compare(["title"], record.title, canWrite: !record.hasMathML) { Self.sameTitle($0, record.title) }
        let people = record.people.map { p in ([p.last] + [p.suffix, p.first].filter { !$0.isEmpty }).joined(separator: ", ") }
        compare(["author"], people.joined(separator: " and ")) { Self.samePeople($0, record.people) }
        let isPublished = ["journal", "journaltitle"].contains { file.value(entry, $0) != nil }
        if !isArXiv {
            let usual = entry.type == "article", byYear = record.years.contains(record.volume)
            let abbreviates = (entry["journal"] ?? entry["journaltitle"]).map { file.value($0).contains(".") } ?? true
            compare(usual ? ["journal", "journaltitle"] : ["booktitle"], (abbreviates ? record.journals.first : record.journals.last) ?? "", adds: usual) { yours in record.journals.contains { Self.sameJournal(yours, $0) } }
// A journal whose volume is the year goes by its month, as `08` (JHEP) or `0408` (JSTAT).
            let volumes = byYear ? [record.volume, record.number, record.volume.suffix(2) + record.number] : [record.volume]
            compare(["volume"], byYear ? record.number : record.volume, adds: usual) { yours in volumes.contains { Self.plain($0) == Self.plain(yours) } }
            if !byYear { compare(["number", "issue"], record.number, adds: false) { Self.plain($0) == Self.plain(record.number) } }
            let first = { (s: String) in Self.plain(String(s.drop { !$0.isLetter && !$0.isNumber }.prefix { $0.isLetter || $0.isNumber })) }
            compare(["pages", "eid"], record.pages.first.map { $0.replacingOccurrences(of: #"\s*[-–]+\s*"#, with: "--", options: .regularExpression) } ?? "", adds: usual) { yours in record.pages.contains { first($0) == first(yours) } }
        }
        if !isArXiv || !isPublished {
            compare(["year", "date"], record.years.first ?? "") { yours in record.years.contains { yours.trimmingCharacters(in: .whitespaces).hasPrefix($0) } }
        }
        if isArXiv { compare(["doi"], record.doi) { $0.lowercased().contains(record.doi.lowercased()) } }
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

    // MARK: The same, written otherwise

    /// Letters and digits alone, without accents, TeX's or Unicode's, or a number's leading zeros.
    private static func plain(_ s: String) -> String {
        var t = s
        for (p, new) in [(#"\\(?:aa|AA)(?![A-Za-z])"#, "a"), (#"\\(ss|ae|AE|oe|OE|o|O|l|L|i|j)(?![A-Za-z])"#, "$1"), (#"\\(?:[A-Za-z]+|.)"#, "")] { t = t.replacingOccurrences(of: p, with: new, options: .regularExpression) }
        for (c, new) in ["ø": "o", "Ø": "o", "ł": "l", "Ł": "l", "ß": "ss", "æ": "ae", "Æ": "ae", "œ": "oe", "đ": "d", "ı": "i"] { t = t.replacingOccurrences(of: c, with: new) }
        t = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).lowercased().filter { $0.isLetter || $0.isNumber }
        return t.allSatisfy(\.isNumber) ? String(t.drop { $0 == "0" }) : t
    }

    /// Formulas are written in too many ways to compare: the words around them have to agree.
    private static func sameTitle(_ a: String, _ b: String) -> Bool {
        let math = #"(?s)\$[^$]*\$|\\\(.*?\\\)|<(mml:math|math|inline-formula)\b.*?</\1>"#
        let forms = { (s: String) in Set([s, s.replacingOccurrences(of: math, with: "", options: .regularExpression)].map { plain($0.replacingOccurrences(of: #"<[^<>]*>"#, with: "", options: .regularExpression)) }) }
        return !forms(a).isDisjoint(with: forms(b))
    }

    private static func samePeople(_ yours: String, _ theirs: [BibRecord.Person]) -> Bool {
        var names = BibNames.split(yours), isOpen = false
        if let last = names.last, last == "others" || BibNames.isEtAl(last) { names.removeLast(); isOpen = true }
        names = names.filter { !BibNames.isOrganisation($0) && !$0.hasPrefix("{") || $0.contains(",") }
        guard isOpen ? names.count <= theirs.count : names.count == theirs.count else { return names.isEmpty }
        return zip(names, theirs).allSatisfy { name, their in
            let last = plain(their.last), parts = name.components(separatedBy: ",")
            let first: String
            if parts.count > 1 {
                guard plain(parts[0]) == last || plain(parts[0]) == last + plain(their.suffix) else { return false }
                first = plain(parts.last!)
            } else {
                var whole = plain(name)
                if !their.suffix.isEmpty, whole.hasSuffix(plain(their.suffix)) { whole.removeLast(plain(their.suffix).count) }
                guard whole.hasSuffix(last) else { return false }
                first = String(whole.dropLast(last.count))
            }
            // An initial is as good as the name.
            return first.isEmpty || their.first.isEmpty || first.first == plain(their.first).first
        }
    }

    /// `Phys. Rev. Lett.`, `PRL` and `Physical Review Letters` are one journal.
    private static func sameJournal(_ a: String, _ b: String) -> Bool {
        if plain(a) == plain(b) { return true }
        let small: Set<String> = ["of", "the", "and", "in", "for", "on", "de", "la", "a"]
        let words = { (s: String) in s.replacingOccurrences(of: "\\", with: "").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }
        let main = { (w: [String]) in w.enumerated().filter { $0.offset > 0 && !($0.element == $0.element.uppercased()) ? !small.contains($0.element.lowercased()) : true }.map { $0.element.lowercased() } }
        /// Whether `s` abbreviates `l`: its letters, in order, from the first.
        func shortens(_ s: String, _ l: String) -> Bool {
            guard s.first == l.first else { return false }
            var rest = l[...]
            return s.allSatisfy { c in guard let i = rest.firstIndex(of: c) else { return false }; rest = rest[rest.index(after: i)...]; return true }
        }
        // A journal's section may leave out what follows its letter: `J. Phys. A`.
        for (x, y) in [(a, b), (b, a)] {
            for long in Set([y, String(y.prefix { $0 != ":" && $0 != "(" })]) {
                let s = main(words(x)), l = main(words(long))
                if s.count == l.count, zip(s, l).allSatisfy({ shortens($0, $1) || shortens($1, $0) }) { return true }
                if s.count == 1, l.count > 1, s[0] == String(l.compactMap(\.first)) { return true }
            }
        }
        return false
    }
}

import Foundation

/// The checks of an entry's smaller fields, and of what it leaves out.
extension BibChecks {
    // MARK: Letters

    /// Text whose accented letters were lost on the way into the file.
    func restored(_ f: BibFile.Field) -> BibProblem? {
        guard !BibFields.verbatim.contains(f.name), f.name != "abstract", f.name != "annotation", !f.isBare, case let old = file.value(f), let new = BibText.restored(old), flat.contains(BibPrinted.flat(old) as String) || f.name == "author" || f.name == "editor" else { return nil }
        let written = !isBiblatex && ["author", "editor"].contains(f.name) ? BibText.coded(new) : new
        let (a, b) = (old.split(separator: " "), new.split(separator: " ")), at = zip(a, b).first { $0 != $1 }.map { ($0.trimmingCharacters(in: .punctuationCharacters.subtracting(["&", "#"])), $1.trimmingCharacters(in: .punctuationCharacters)) }
        return problem(f, "“\(at?.0 ?? "")” was “\(at?.1 ?? "")” before its letters were garbled", written, "Write", at?.1, rank: old.contains("&") ? .breaks : .misprints).of(f.name == "author" || f.name == "editor" ? .names : .details)
    }

    // MARK: Formulas in plain letters

    func symbols(_ name: String) -> [BibProblem] {
        guard let f = entry[name], !f.isBare, case let title = file.value(f), case let found = BibSymbols.found(in: title), let first = found.first(where: \.isGarbled) ?? found.first else { return [] }
        let text = (title as NSString).substring(with: first.range), printed = flat.lowercased()
        guard printed.contains((BibPrinted.flat(text) as String).lowercased()) else { return [] }
        let write = { (s: String) in isBiblatex || !s.contains(where: \.isUppercase) ? s : "{\(s)}" }
        // Another reading of the first, with the others as they are.
        let fixes = (0..<first.readings.count).map { k in
            [file.fix(found.map { s in (NSRange(location: f.value.location + s.range.location, length: s.range.length), write(s.readings[s.range == first.range ? k : 0])) }, "Write",
                      found.map { $0.readings[$0.range == first.range ? k : 0] }.joined(separator: " and "))]
        }
        return [BibProblem(range: NSRange(location: f.value.location + first.range.location, length: first.range.length),
                           message: first.isGarbled ? "“\(text)” is a formula that lost its form" : "“\(text)” is printed in the letters of text, not as a formula",
                           fixes: fixes, rank: first.isGarbled ? .misprints : .untidy, isGuess: first.readings.count > 1)]
    }

    // MARK: Capitals

    /// A title in braces as a whole keeps the capitals that the others lose.
    func braced() -> [BibProblem] {
        guard lowers, entry.type == "article", let f = entry["title"], !f.isBare, case let v = file.value(f).trimmingCharacters(in: .whitespacesAndNewlines), v.hasPrefix("{"), v.hasSuffix("}") else { return [] }
        var depth = 0
        for c in v.dropLast() { depth += c == "{" ? 1 : c == "}" ? -1 : 0; if depth == 0 { return [] } }
        let inner = String(v.dropFirst().dropLast()), long = inner.components(separatedBy: CharacterSet.letters.inverted).dropFirst().filter { $0.count > 3 }
        guard long.count > 1, long.filter({ $0.first!.isUppercase }).count * 2 > long.count, flat.contains(BibPrinted.flat(inner) as String) else { return [] }
        return [problem(f, "This title keeps its capitals, as braces hold it, while the others are printed in small letters", Formulas.shielded(shielded(inner)), "Take off", "its braces", rank: .untidy).of(.capitals, isGuess: true)]
    }

    // MARK: Dates and links

    func dates() -> [BibProblem] {
        var found: [BibProblem] = []
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        if !isBiblatex, let f = entry["month"], case let v = file.value(f).trimmingCharacters(in: .whitespaces), let n = Int(v), (1...12).contains(n), has(#"(?<![\d-])"# + v + #"[ ~/]\d{4}|\d{4}[, ]+"# + v + #"\b"#) {
            found.append(BibProblem(range: f.value, message: "The month is printed as the number \(v)", fixes: [[file.fix([(f.source, months[n - 1])], "Write", months[n - 1])]]))
        }
        if isBiblatex, let f = entry["date"], case let v = file.value(f), let r = v.range(of: #"^\s*\d{4}([/.]\d{1,2}){1,2}\s*$"#, options: .regularExpression) {
            let parts = v[r].trimmingCharacters(in: .whitespaces).split(whereSeparator: { "/.".contains($0) }).map { $0.count == 1 ? "0\($0)" : String($0) }
            found.append(problem(f, "biblatex can't read this date, and leaves it out", Self.isPlaceholder(parts) ? parts[0] : parts.joined(separator: "-"), "Write"))
        } else if isBiblatex, entry.type == "article", let f = entry["date"], case let parts = file.value(f).trimmingCharacters(in: .whitespaces).components(separatedBy: "-"), Self.isPlaceholder(parts) {
            found.append(problem(f, "1 January is what a website writes when it knows only the year", parts[0], "Write", rank: .untidy).of(.details, isGuess: true))
        }
        if let p = yearless() { found.append(p) }
        if let f = entry["isbn"], entry["issn"] == nil, isBiblatex, Self.isISSN(file.value(f)) {
            found.append(BibProblem(range: f.nameRange, message: "“\(file.value(f))” is the number of a journal, not of a book", fixes: [[file.fix([(f.nameRange, "issn")], "Call it", "issn")]], explains: "isbn"))
        }
        // The publisher's page, where the DOI leads too.
        if let f = entry["url"], isBiblatex, let doi = file.value(entry, "doi"), case let v = file.value(f), printed.contains(v),
           v.range(of: #"^\s*https?://(www\.)?(sciencedirect\.com/science/article|link\.springer\.com|journals\.aps\.org|iopscience\.iop\.org|onlinelibrary\.wiley\.com|pubs\.(aip|acs|rsc)\.org|academic\.oup\.com|www\.nature\.com|nature\.com/articles|tandfonline\.com|dl\.acm\.org|ieeexplore\.ieee\.org|jstor\.org/stable)"#, options: .regularExpression) != nil
            || v.range(of: "doi.org/") == nil && doi.count > 8 && v.lowercased().contains(doi.lowercased()) {
            found.append(BibProblem(range: f.nameRange, message: "The address is printed after the DOI, which leads to the same page", fixes: [[file.removing(f, "the address")]], rank: .untidy))
        }
        // The DOI's own address, printed after the DOI.
        if let f = entry["url"], let doi = file.value(entry, "doi"), case let v = file.value(f), v.range(of: #"^\s*https?://(dx\.)?doi\.org/"#, options: [.regularExpression, .caseInsensitive]) != nil, doi.hasPrefix("10."), v.lowercased().contains(doi.lowercased()),
           flat.components(separatedBy: doi).count > 2, isBiblatex || has(#"\\(url|path|texttt)"#, printed) {
            found.append(BibProblem(range: f.nameRange, message: "The DOI is printed twice, as itself and as an address", fixes: [[file.removing(f, "the address")]], rank: .untidy))
        }
        if entry.type == "article", BibHabits.countsYears(entry, file) != true, let f = entry["number"], case let v = file.value(f), v.range(of: #"^0+[1-9]\d*$"#, options: .regularExpression) != nil, flat.contains(v) {
            found.append(problem(f, "The number is printed with a zero in front", String(v.drop { $0 == "0" }), "Write", rank: .untidy))
        }
        return found
    }

    /// What it prints, without the addresses of its links.
    private var unlinked: String { BibPrinted.flat(printed.replacingOccurrences(of: "%\n", with: "").replacingOccurrences(of: #"\\(href|url|path|Eprint)\s*(\\@noop\s*)?\{[^{}]*\}"#, with: "", options: .regularExpression)) }

    /// An article printed without its year: REVTeX takes the volume of some journals for the year, by their names.
    private func yearless() -> BibProblem? {
        guard !isBiblatex, entry.type == "article", let journal = entry["journal"], let volume = entry["volume"], let year = BibHabits.year(entry, file).map(String.init), reads?.contains("year") != false,
              case let text = unlinked,
              text.contains(BibPrinted.flat(file.value(journal)) as String), !text.contains(year) else { return nil }
        let name = file.value(journal), month = file.value(volume).trimmingCharacters(in: .whitespaces), number = file.value(entry, "number")
        var fixes: [[IssueFix]] = []
        // These two do count their volumes by the year.
        if BibHabits.countsYears(entry, file) == false, number.map({ Int($0) == Int(month) }) != false, has(#"(?i)^(JHEP|JCAP|J(ournal)?\.? (of )?(High Energ|Cosmol))"#, name) {
            let issue = entry["number"].map { ($0.value, month) } ?? file.insertion(of: [("number", month)], in: entry)
            fixes.append([file.fix([(volume.value, year), issue], "Make it", "volume \(year), number \(month)")])
        }
        // In braces, the style no longer knows the name.
        fixes.append([file.fix([(journal.value, journal.isBare ? "{{\(name)}}" : "{\(name)}")], "Keep the name in braces:", "{\(name)}")])
        return BibProblem(range: volume.value, message: "The year \(year) isn't printed: this style takes the journal's volume for it", fixes: fixes)
    }

    private static func isPlaceholder(_ date: [String]) -> Bool { date.count == 3 && date[1...].allSatisfy { Int($0) == 1 } }

    /// A word joined by a dash here and by a hyphen elsewhere, or the other way round.
    func dashes(_ name: String) -> [BibProblem] {
        guard let f = entry[name], !f.isBare else { return [] }
        for c in BibHabits.compounds(in: file.value(f)) {
            guard let other = habits.otherwise(c.word, isDash: c.isDash) else { continue }
            let joint = NSRange(location: f.value.location + c.joint.location, length: c.joint.length)
            return [BibProblem(range: joint, message: "“\(c.shown)” has a \(c.isDash ? "dash" : "hyphen") here and a \(c.isDash ? "hyphen" : "dash") in “\(other)”", fixes: [[file.fix([(joint, c.isDash ? "-" : "--")], "Write", c.isDash ? "a hyphen" : "a dash")]], rank: .untidy, isGuess: true)]
        }
        return []
    }

    private static func isISSN(_ s: String) -> Bool {
        let d = s.uppercased().filter { $0.isNumber || $0 == "X" }.map { $0 == "X" ? 10 : $0.wholeNumberValue ?? 0 }
        return d.count == 8 && zip(d, (1...8).reversed()).reduce(0) { $0 + $1.0 * $1.1 } % 11 == 0
    }

    // MARK: The journal

    func journal() -> [BibProblem] {
        guard let f = entry["journal"] ?? entry["journaltitle"], !f.isBare else { return [] }
        let v = file.value(f)
        // arXiv preprint arXiv:1234.56789, in a style that prints arXiv numbers with their links.
        if let r = v.range(of: #"(?<=arXiv:)\s*(\d{4}\.\d{4,5}|[a-z-]+(\.[A-Z]{2})?/\d{7})(v\d+)?"#, options: [.regularExpression, .caseInsensitive]), v.range(of: "preprint", options: .caseInsensitive) != nil,
           entry["eprint"] == nil, entry.type == "article", isBiblatex || reads?.contains("eprint") == true {
            let id = v[r].trimmingCharacters(in: .whitespaces), kind = isBiblatex ? "eprinttype" : "archivePrefix"
            let source = NSRange(location: f.nameRange.location, length: NSMaxRange(f.source) - f.nameRange.location)
            return [BibProblem(range: f.value, message: "This arXiv number is printed as a journal, and has no link", fixes: [[file.fix([(entry.typeRange, "misc"), (source, "eprint = {\(id)}, \(kind) = {arXiv}")], "Write", "eprint = {\(id)}")]], rank: .untidy)]
        }
        if let other = habits.volume(like: entry, file), let volume = entry["volume"], let year = BibHabits.year(entry, file) {
            let isYear = file.value(volume).contains(String(year))
            // Where the volume is all that tells the year, it stays.
            if !isBiblatex, isYear ? unlinked.components(separatedBy: String(year)).count < 3 : yearless() != nil { return [] }
            let number = entry["number"], month = Int(file.value(isYear ? number! : volume)) ?? 0
            let new = isYear ? String(format: "%02d", month) : String(year)
            let edits = [(volume.value, new)] + (isYear ? [(file.whole(number!), "")] : [number.map { ($0.value, String(format: "%02d", month)) } ?? file.insertion(of: [("number", String(format: "%02d", month))], in: entry)])
            return [BibProblem(range: volume.value, message: "This journal's volume is \(isYear ? "the year here and the month" : "the month here and the year") in “\(other)”", fixes: [[file.fix(edits, "Make the volume", new)]], rank: .untidy)]
        }
        guard flat.contains(BibPrinted.flat(v) as String), let own = BibHabits.journal(entry, file) else { return [] }
        if let other = habits.better(own) { return [problem(f, "“\(own)” is “\(other.name)” in “\(other.entry)”", other.name, "Write", rank: .untidy)] }
        if let new = BibHabits.capitalised(own) { return [problem(f, "This journal is printed without its capitals", new, "Write", rank: .untidy)] }
        return []
    }

    // MARK: What isn't there

    /// What a reader needs to find the work, and the style prints nothing of or never had.
    func unprinted() -> [BibProblem] {
        let has = { (names: [String]) in names.contains { file.value(entry, $0) != nil } }
        if let f = entry["eprint"], case let v = file.value(f).trimmingCharacters(in: .whitespaces), v.range(of: #"^https?://(?!arxiv)"#, options: .regularExpression) != nil {
            guard flat.contains(BibPrinted.flat(v) as String) || printed.contains(v) else { return [] }
            return [BibProblem(range: f.value, message: "This address is printed as if it were an arXiv number", fixes: [[has(["url", "doi"]) ? file.removing(f, "it") : file.fix([(f.nameRange, "url")], "Call it", "url")]])]
        }
        // biblatex says nothing of a work whose journal or book isn't there.
        let whole = ["article": ["journal", "journaltitle"], "inproceedings": ["booktitle"], "incollection": ["booktitle"]][entry.type]
        if isBiblatex, let whole, !has(whole + ["crossref", "xdata", "maintitle", "eventtitle"]) {
            let isOnline = has(["eprint", "url"]), type = isOnline ? "online" : "misc", isArticle = whole.count < 2 && has(["journal", "journaltitle"])
            return [BibProblem(range: entry.keyRange, message: "This reference has no \(whole[0])" + (saysIn ? ", and “In:” is printed with nothing after it" : ""), fixes: [[file.fix([(entry.typeRange, isArticle ? "article" : type)], "Make it", "@" + (isArticle ? "article" : type))]], explains: whole[0])]
        }
        // An arXiv number that the style doesn't know, in an entry that names nothing else to find it by.
        if !isBiblatex, let v = file.value(entry, "eprint"), !flat.contains(v), !has(["journal", "booktitle", "publisher", "school", "institution", "howpublished", "note"]) {
            let id = "arXiv:" + (withArchive(v) ?? v.replacingOccurrences(of: "arxiv:", with: "", options: .caseInsensitive)), field = ["article": "journal", "misc": "howpublished"][entry.type] ?? "note"
            if reads?.contains(field) != false { return [BibProblem(range: entry.keyRange, message: "This is printed without its arXiv number, which this style doesn't know", fixes: [[file.adding(field, id, to: entry)]], explains: field)] }
        }
        let isEmpty = entry.type == "article" && has(["journal", "journaltitle"]) && file.value(entry, "volume") != nil && !has(["pages", "eid", "articleno", "note", "crossref", "xdata"])
        if isEmpty, file.value(entry, "doi").flatMap(BibDOI.fields) == nil {
            return [BibProblem(range: entry.keyRange, message: "This article is printed without a page or article number" + (has(["doi"]) ? ". Look Up Reference finds it" : ""), explains: "pages")]
        }
        return []
    }
}

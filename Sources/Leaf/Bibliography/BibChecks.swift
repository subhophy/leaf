import Foundation

/// What is wrong with a reference, for the list of them all.
struct ReferenceIssue: Hashable, Sendable {
    /// How bad, the worst first: TeX or BibTeX stops at it, it prints otherwise than it was meant, or it
    /// prints well enough but not as its like do.
    enum Rank: Int, Comparable {
        case breaks, misprints, untidy
        static func < (a: Rank, b: Rank) -> Bool { a.rawValue < b.rawValue }
    }
    enum Kind: Int { case entry, names, formulas, capitals, details, missing }

    /// The entry's key; empty for a problem of none.
    var key = ""
    var rank: Rank, kind: Kind
    /// Its fix is a reading of what was meant: to look at before it is made.
    var isGuess = false
}

/// Something wrong with a reference, where in its file, and the edits that mend it, by kind.
struct BibProblem {
    let range: NSRange
    var message: String
    var fixes: [[IssueFix]] = []
    var rank = ReferenceIssue.Rank.misprints, kind = ReferenceIssue.Kind.entry
    var isGuess = false
    /// The field the style found missing, that this explains.
    var explains: String?

    func of(_ kind: ReferenceIssue.Kind, _ rank: ReferenceIssue.Rank? = nil, isGuess: Bool = false) -> BibProblem {
        var p = self
        (p.kind, p.rank, p.isGuess) = (kind, rank ?? p.rank, isGuess || p.isGuess)
        return p
    }
}

/// Looks for entries that print otherwise than they were meant to. No program warns of most of
/// these: each check holds an entry against what BibTeX or Biber made of it for the last typeset.
struct BibChecks {
    let file: BibFile
    let entry: BibFile.Entry
    /// What the reference prints, as written for TeX and flattened (see `BibPrinted.flat`).
    let printed: String, flat: String
    let isBiblatex: Bool
    /// The fields the style reads; nil if unknown.
    let reads: Set<String>?
    /// Whether the style shortens first names to initials, and whether it puts titles in small letters.
    let abbreviates: Bool, lowers: Bool
    /// Whether most articles print the range of their pages.
    let givesRanges: Bool
    /// Whether biblatex puts “In:” before a journal's name, there or not.
    let saysIn: Bool
    /// Whether text has all of ASCII: TeX's first fonts lack `<`, `>` and `|`.
    let hasASCII: Bool
    /// Whether TeX stopped somewhere, as it does at a formula without `$`: a document's own command may bring its own.
    let stops: Bool
    /// Its label or text has a letter of which BibTeX left only a part.
    let isCut: Bool
    /// It stands out of its alphabetical place.
    let isMisplaced: Bool
    let names: ProperNames, habits: BibHabits

    func problems() -> [BibProblem] {
        let unread = entry.fields.compactMap(unread), restored = entry.fields.compactMap(restored), lost = Set(restored.map(\.range))
        let misnamed = Set(unread.compactMap(\.explains)), unprinted = unprinted().filter { $0.explains.map(misnamed.contains) != true }, explained = misnamed.union(unprinted.compactMap(\.explains))
        let guesses = symbols("title") + symbols("booktitle")
        var all = (people("author") + people("editor")).map { $0.of(.names) }
        all += (capitals("title") + capitals("booktitle") + braced()).map { $0.of(.capitals) }
        all += (entry.fields.compactMap(formulas) + guesses).map { $0.of(.formulas) }
        all += (identifiers() + numbers() + strayDot() + dates() + journal() + dashes("title")).map { $0.of(.details) }
        all += (fromDOI(besides: explained) + unprinted).map { $0.of($0.explains == nil ? .details : .missing) } + unread.map { $0.of(.details) }
        // Letters come first: what else is wrong with that text may be their doing.
        return restored + all.filter { !lost.contains($0.range) }
    }

    func problem(_ f: BibFile.Field, _ message: String, _ new: String, _ action: String, _ label: String? = nil, rank: ReferenceIssue.Rank = .misprints) -> BibProblem {
        // A bare number or name gets the braces that text needs.
        let text = f.isBare && !new.allSatisfy(\.isNumber) ? "{\(new)}" : new
        return BibProblem(range: f.value, message: message, fixes: [[file.fix([(f.value, text)], action, label ?? new)]], rank: rank)
    }

    func has(_ pattern: String, _ s: String? = nil) -> Bool { (s ?? flat).range(of: pattern, options: .regularExpression) != nil }

    // MARK: Capitals

    /// Capitals that the style made small and that belong to a name, an acronym or a formula.
    private func capitals(_ name: String) -> [BibProblem] {
        guard !isBiblatex, let f = entry[name], !f.isBare, Formulas(file.value(f)).slips.subtracting(hasASCII ? [.relation, .symbol] : [.symbol]).isEmpty else { return [] }
        let source = Array(file.value(f).utf16), lower = { (c: UInt16) in (65...90).contains(c) ? c + 32 : c }
        let (want, map) = BibPrinted.flat(file.value(f)) as (text: [UInt16], map: [Int])
        let got = BibPrinted.flat(printed) as (text: [UInt16], map: [Int])
        guard want.count > 2, let at = Self.find(want.map(lower), in: got.text.map(lower)) else { return [] }
        let lost = Set(want.indices.filter { (65...90).contains(want[$0]) && got.text[at + $0] == want[$0] + 32 }.map { map[$0] })
        guard !lost.isEmpty else { return [] }

        // A formula typed as text gets more than braces.
        let typed = BibSymbols.found(in: file.value(f)).map(\.range)
        let groups = capitalised(source) { k in lost.contains(k) && !typed.contains { NSLocationInRange(k, $0) } }
        guard !groups.isEmpty else { return [] }
        let text = { (r: Range<Int>) in String(decoding: source[r], as: UTF16.self) }
        let edits = groups.map { (range: NSRange(location: f.value.location + $0.lowerBound, length: $0.count), new: "{\(text($0))}") }
        var first = groups[0]
        if first.count == 1 {                                       // the T of T-duality: say the whole word
            while first.upperBound < source.count, !TeXChar.isBlank(source[first.upperBound]) { first = first.lowerBound..<(first.upperBound + 1) }
        }
        let start = map.firstIndex { first.contains($0) }!, end = map.lastIndex { first.contains($0) }!
        let shown = String(decoding: got.text[(at + start)...(at + end)], as: UTF16.self)
        let more = groups.count > 1 ? ", and \(groups.count - 1) more" : ""
        return [BibProblem(range: edits[0].range, message: "“\(text(first))” is printed as “\(shown)”\(more)", fixes: [[file.fix(edits, "Keep the capitals:", edits.map(\.new).joined(separator: " "))]])]
    }

    /// The formulas, names and acronyms of a title whose capitals should stay, of those that a style makes small (`isLost`).
    func capitalised(_ source: [UInt16], _ isLost: (Int) -> Bool) -> [Range<Int>] {
        let pieces = Self.pieces(source), words = pieces.filter { !$0.isMath }, text = { (r: Range<Int>) in String(decoding: source[r], as: UTF16.self) }
        // A title in small letters has its capitals on purpose; one all in capitals has none to keep.
        let long = words.dropFirst().filter { $0.range.count > 3 }.map { text($0.range) }
        guard words.contains(where: { text($0.range).contains { $0.isLowercase } }) else { return [] }
        let small = long.filter { $0.first!.isLowercase }.count, isSentence = small > 0 && small * 2 >= long.count
        var groups: [Range<Int>] = []
        for p in pieces where p.range.contains(where: isLost) {
            let r = p.range
            guard p.isMath || isSentence && isLost(r.lowerBound) || names.contains(text(r)) else { continue }
            // Neighbours joined by a hyphen or slash share one pair of braces.
            if let last = groups.last, last.upperBound < r.lowerBound, source[last.upperBound..<r.lowerBound].allSatisfy(Self.joints.contains) { groups[groups.count - 1] = last.lowerBound..<r.upperBound }
            else { groups.append(r) }
        }
        return groups
    }

    /// `title` with braces around those, for a style that makes capitals small.
    func shielded(_ title: String) -> String {
        let source = Array(title.utf16), out = NSMutableString(string: title)
        // The first letter stays, and so do those in braces.
        for g in capitalised(source, { $0 > 0 && (65...90).contains(source[$0]) }).reversed() {
            let r = NSRange(location: g.lowerBound, length: g.count)
            out.replaceCharacters(in: r, with: "{" + out.substring(with: r) + "}")
        }
        return out as String
    }

    private static func find(_ needle: [UInt16], in all: [UInt16]) -> Int? {
        guard needle.count <= all.count else { return nil }
        return (0...(all.count - needle.count)).first { k in all[k] == needle[0] && all[k..<(k + needle.count)].elementsEqual(needle) }
    }

    /// Hyphen, slash and dashes.
    private static let joints: Set<UInt16> = [45, 47, 0x2013, 0x2014]

    /// A title's words (split at those too) and formulas, outside braces, whose case BibTeX changes.
    private static func pieces(_ u: [UInt16]) -> [(range: Range<Int>, isMath: Bool)] {
        var out: [(range: Range<Int>, isMath: Bool)] = [], i = 0, depth = 0, start: Int?
        func close(_ end: Int) {
            guard var from = start else { return }
            var to = end
            start = nil
            // Without the punctuation around it, but with the `)` of `SU(2)`.
            let trims = Set(".,:;!?'\"`".utf16), opens = u[from..<to].filter { $0 == 40 }.count, closes = u[from..<to].filter { $0 == 41 }.count
            while from < to, trims.contains(u[from]) || u[from] == 40 && opens > closes { from += 1 }
            while to > from, trims.contains(u[to - 1]) || u[to - 1] == 41 && closes > opens { to -= 1 }
            // A possessive's name alone.
            if to - from > 3, u[to - 1] == 115, u[to - 2] == 39 || u[to - 2] == 0x2019 { to -= 2 }
            if from < to { out.append((from..<to, false)) }
        }
        while i < u.count {
            let c = u[i]
            switch c {
            case TeXChar.backslash: close(i); i += 1; while i + 1 < u.count, TeXChar.isLetter(u[i]), TeXChar.isLetter(u[i + 1]) { i += 1 }
            case TeXChar.openBrace: close(i); depth += 1
            case TeXChar.closeBrace: depth -= 1
            case TeXChar.dollar where depth == 0:
                close(i)
                let end = u[(i + 1)...].firstIndex(of: TeXChar.dollar) ?? u.count - 1
                out.append((i..<(end + 1), true))
                i = end
            case _ where c == 126 || Self.joints.contains(c): close(i)      // ~
            default:
                if TeXChar.isBlank(c) { close(i) } else if depth == 0, start == nil { start = i }
            }
            i += 1
        }
        close(u.count)
        return out
    }

    // MARK: People

    /// Names that BibTeX reads as other people, or as one.
    private func people(_ name: String) -> [BibProblem] {
        guard let f = entry[name], !f.isBare else { return [] }
        let old = file.value(f)
        // TeX stops at half a letter.
        var why: String?, rank = isCut ? ReferenceIssue.Rank.breaks : .misprints
        func because(_ s: String) { why = why ?? s }

        // One name each, whatever separates them.
        var list = BibNames.split(old).flatMap { n -> [String] in
            var n = n
            if n.hasSuffix(",") { n = String(n.dropLast()).trimmingCharacters(in: .whitespaces); because("“\(n),” ends with a comma, which isn't a name to BibTeX") }
            if BibNames.isEtAl(n) { because("“\(n)” is read as a person. “others” prints as “et al.”"); return ["others"] }
            if let r = n.range(of: #",?\s+et\.? al\.?$"#, options: .regularExpression) { because("“et al.” is read as part of a name. “others” prints as it"); return [String(n[..<r.lowerBound]), "others"] }
            if let people = BibNames.people(in: n) { because("Names need “and” between them: “\(n)” is read as \(BibNames.count(n, ",") > 0 && !n.contains(";") ? "one person" : "one name")"); return people }
            return [n]
        }
        // An organisation's name with an “and” of its own, in two halves.
        var k = 0
        while k + 1 < list.count {
            if BibNames.isOrganisation(list[k]), list[k + 1].range(of: #"^\p{Lu}\p{L}+$"#, options: .regularExpression) != nil, list[k].contains(" of ") {
                list[k] = "{\(list[k]) and \(list[k + 1])}"
                list.remove(at: k + 1)
                because("“\(BibPrinted.flat(list[k]) as String)” is read as two people")
            }
            k += 1
        }
        let prints = { (s: String) in flat.contains(BibPrinted.flat(s) as String) }
        list = list.map { n in
            if BibNames.isOrganisation(n), isBiblatex || !prints(n) { because("“\(n)” is read as a person's first and last names"); return "{\(n)}" }
            if let turned = BibNames.lastFirst(n) { because("“\(n)” is read as if the initials were the last name"); return turned }
            if let ordered = BibNames.juniorSecond(n) { because("“\(n)” is printed in the wrong order: “\(BibNames.split(ordered, at: ",")[1])” comes second in a .bib file"); return ordered }
            if let whole = BibNames.whole(n) { because("“The” is read as a first name of “\(BibText.plain(n))”"); return whole }
            // A misread part shows where first names are shortened, and in how the entry is sorted and cited.
            if let p = BibNames.rearranged(n, isBiblatex: isBiblatex) { because(p.why); return abbreviates ? BibNames.shortenable(p.name, isBiblatex: isBiblatex)?.name ?? p.name : p.name }
            if abbreviates, let p = BibNames.shortenable(n, isBiblatex: isBiblatex) { because(p.why); return p.name }
            if !isBiblatex, abbreviates, let bare = unbraced(n) { because("“\(BibText.plain(n))” isn't shortened, as braces make it one word"); return bare }
            if !isBiblatex, n.range(of: #"(?<!\{)\\(o|O|l|L|i|ss|ae|AE|oe|OE|aa|AA|dj|DJ|dh|DH|th|TH)\s+\p{L}"#, options: .regularExpression) != nil, case let new = BibText.coded(n), new != n {
                because("“\(BibText.plain(n))” is read as two words, split at the space after its command"); return new
            }
            // The al of al-Khwarizmi is read as a small word before the last name.
            if !isBiblatex, case let p = BibNames.parts(n), let r = p.last.range(of: #"^\p{Ll}{2}-\p{Lu}[^\s]*$"#, options: .regularExpression), !flat.contains(p.last[r]) {
                because("“\(p.last)” loses its hyphen"); return "{\(p.last)}" + p.text.dropFirst(p.last.count)
            }
            return n
        }
        if why == nil, isCut, name == "author" || entry["author"] == nil {
            let coded = list.map(BibText.coded)
            if coded != list { list = coded; because("BibTeX cut a letter of “\(BibText.plain(zip(BibNames.split(old), coded).first { $0 != $1 }?.1 ?? old))” in two: it knows only those written as commands") }
        }
        if why == nil, isMisplaced, name == "author", let first = list.first, case let coded = BibText.coded(first), coded != first {
            list = list.map(BibText.coded)
            because("“\(BibText.plain(BibNames.parts(first).last))” isn't sorted by its letter: BibTeX knows only those written as commands")
        }
        if why == nil {
            // Nothing misread: only what differs from how others are written.
            rank = .untidy
            let writers = BibNames.writers(list)
            list = list.map { n in
                if n.lowercased() != "others", !n.hasPrefix("{"), let other = habits.better(BibNames.Person(n, in: entry.key, among: writers), abbreviates) {
                    because("“\(BibText.plain(n))” is “\(BibText.plain(other.name))” in “\(other.entry)”")
                    var p = BibNames.parts(other.name)
                    guard let dotted = BibNames.dotted(p.first) else { return other.name }
                    p.first = dotted
                    return p.text
                }
                var p = BibNames.parts(n)
                if n.lowercased() != "others", !n.hasPrefix("{"), let other = habits.namesake(BibNames.Person(n, in: entry.key, among: writers)) {
                    because("“\(BibText.plain(n))” may be “\(BibText.plain(other.name))” in “\(other.entry)”")
                    return other.name
                }
                guard !abbreviates, !n.hasPrefix("{"), let dotted = BibNames.dotted(p.first), prints(p.last) else { return n }
                because("“\(BibText.plain(n))” is printed without a full stop after the initial")
                p.first = dotted
                return p.hasComma ? p.text : p.first + " " + p.last
            }
        }
        guard let why else { return [] }
        // As BibTeX sorts and cites them too.
        if !isBiblatex, rank < .untidy { list = list.map(BibText.coded) }
        let before = BibNames.split(old), new = list.joined(separator: " and "), changed = zip(before, list).filter { $0 != $1 }.map(\.1)
        // Of a long list, the names that change.
        let label = before.count == list.count && !changed.isEmpty && changed.count < list.count ? changed.joined(separator: "; ") : new
        return [problem(f, why, new, "Write", label.count > 60 ? String(label.prefix(58)) + "…" : label, rank: rank).of(.names, isGuess: rank == .untidy && !why.contains("full stop"))]
    }

    /// `{A. B. Smith}` without its braces: a person, as the initials tell, or another entry.
    private func unbraced(_ s: String) -> String? {
        guard s.hasPrefix("{"), s.hasSuffix("}"), case let inner = String(s.dropFirst().dropLast()), !inner.contains("{\\relax"), BibNames.words(inner).count > 1, !BibNames.isOrganisation(BibText.plain(inner)),
              inner.range(of: #"(^|[\s,.])\p{Lu}\.(\s|$|\p{Lu}\.)"#, options: .regularExpression) != nil || habits.knows(inner), inner.filter({ $0 == "{" }).count == inner.filter({ $0 == "}" }).count, !inner.hasPrefix("\\") else { return nil }
        return BibNames.shortenable(inner, isBiblatex: false)?.name ?? inner
    }

    // MARK: Numbers and links

    private func identifiers() -> [BibProblem] {
        var found: [BibProblem] = []
        if let f = entry["doi"], case let v = file.value(f), printed.contains(v), let r = v.range(of: #"^\s*(https?://(dx\.)?doi\.org/|doi:\s*)"#, options: [.regularExpression, .caseInsensitive]) {
            found.append(problem(f, "The link of this DOI is broken: it starts with “doi.org” twice", String(v[r.upperBound...]), "Write just"))
        }
        guard let f = entry["eprint"], !f.isBare || file.value(f).contains(".") else { return found }
        let v = file.value(f).trimmingCharacters(in: .whitespaces), kind = entry["archiveprefix"] ?? entry["eprinttype"]
        guard printed.contains(v) else { return found }
        let isArXiv = kind.map { file.value($0).lowercased() == "arxiv" } ?? true
        if isArXiv, let r = v.range(of: #"^(arxiv:\s*|https?://arxiv\.org/(abs|pdf)/)"#, options: [.regularExpression, .caseInsensitive]) {
            if kind != nil || has(#"(?i)arxiv[:.org/abs]*\s*arxiv:"#) || has(#"(?i)(abs/|arxiv:)(arxiv:|http)"#, printed) {
                found.append(problem(f, "“arXiv” is printed twice, and the link is broken", v[r.upperBound...].replacingOccurrences(of: ".pdf", with: ""), "Write just"))
            }
        } else if isArXiv, let whole = withArchive(v), has("(?<!/)" + v, printed) {
            found.append(problem(f, "The arXiv link is broken: numbers from before 2007 need their archive", whole, "Write"))
        } else if kind == nil, v.range(of: #"^(\d{4}\.\d{4,5}|[a-z-]+(\.[A-Z]{2})?/\d{7})(v\d+)?$"#, options: .regularExpression) != nil,
                  isBiblatex || reads?.contains("archiveprefix") == true, !has(#"(?i)arxiv:\s*"# + NSRegularExpression.escapedPattern(for: v)) {
            found.append(BibProblem(range: f.value, message: "“\(v)” is printed without “arXiv”", fixes: [[file.adding(isBiblatex ? "eprinttype" : "archivePrefix", "arXiv", to: entry)]]))
        }
        return found
    }

    /// `9711200` as `hep-th/9711200`, by the entry's class.
    func withArchive(_ number: String) -> String? {
        guard number.range(of: #"^\d{7}$"#, options: .regularExpression) != nil, let c = entry["primaryclass"] ?? entry["eprintclass"] else { return nil }
        return file.value(c).prefix { $0 != "." } + "/" + number
    }

    /// Labels the style adds itself, and forms it doesn't print as numbers.
    private func numbers() -> [BibProblem] {
        var found: [BibProblem] = []
        for (name, label) in [("volume", #"^\s*vol(ume)?\b\.?\s*(?=\d)"#), ("number", #"^\s*(no|nr|number|issue)\b\.?\s*(?=\d)"#), ("pages", #"^\s*(pp?|pages?)\b\.?\s*(?=\w?\d)"#), ("edition", #"\s*\b(ed|edition)\.?\s*$"#)] {
            guard let f = entry[name], !f.isBare, case let v = file.value(f), let r = v.range(of: label, options: [.regularExpression, .caseInsensitive]) else { continue }
            let word = v[r].trimmingCharacters(in: .whitespaces)
            guard name == "edition" || flat.contains(word) else { continue }
            found.append(problem(f, "“\(word)” is printed as part of the \(name == "pages" ? "page" : name). The style adds its own", v.replacingCharacters(in: r, with: "").trimmingCharacters(in: .whitespaces), "Write just"))
        }
        if !isBiblatex, let f = entry["pages"], case let v = file.value(f).trimmingCharacters(in: .whitespaces), v.range(of: #"^\w*\d\s*-\s*\w*\d+$"#, options: .regularExpression) != nil, flat.contains(v) {
            found.append(problem(f, "The page range is printed with a hyphen", v.replacingOccurrences(of: #"\s*-\s*"#, with: "--", options: .regularExpression), "Write"))
        }
        if entry.type == "article", givesRanges, let f = entry["pages"], case let v = file.value(f).trimmingCharacters(in: .whitespaces), v.range(of: #"^[1-9]\d{0,4}$"#, options: .regularExpression) != nil, flat.contains(v), habits.countsPages(entry, file) {
            found.append(BibProblem(range: f.value, message: "Only the first page is printed, where the others have a range" + (file.value(entry, "doi") == nil ? "" : ". Look Up Reference finds it"), rank: .untidy, isGuess: true))
        }
        let ordinals = ["First", "Second", "Third", "Fourth", "Fifth", "Sixth", "Seventh", "Eighth", "Ninth", "Tenth", "Eleventh", "Twelfth"]
        if !isBiblatex, let f = entry["edition"], let n = Int(file.value(f).trimmingCharacters(in: .whitespaces)), ordinals.indices.contains(n - 1), has(#"\b\#(n) ed(ition|\.)"#) {
            found.append(problem(f, "This prints as “\(n) edition”", ordinals[n - 1], "Write"))
        }
        return found
    }

    /// A title's own full stop, before the style's comma.
    private func strayDot() -> [BibProblem] {
        guard let f = entry["title"], case let v = file.value(f), v.range(of: #"[^.]\.\s*$"#, options: .regularExpression) != nil,
              flat.lowercased().contains((BibPrinted.flat(v) as String).lowercased() + ",") else { return [] }
        return [problem(f, "The title is printed with “.,” at its end", String(v.trimmingCharacters(in: .whitespacesAndNewlines).dropLast()), "Leave out", "the full stop")]
    }

    /// What the DOI of some journals spells out: a field that says otherwise, or that is missing
    /// (`besides` those that are there under another name).
    private func fromDOI(besides misnamed: Set<String>) -> [BibProblem] {
        guard entry.type == "article", let doi = file.value(entry, "doi"), let known = BibDOI.fields(doi) else { return [] }
        var found: [BibProblem] = []
        for (name, value) in known where name != "journal" {
            guard let f = entry[name] ?? (name == "pages" ? entry["eid"] : nil), !f.isBare || Int(file.value(f)) != nil else { continue }
            let v = file.value(f).trimmingCharacters(in: .whitespaces), first = v.prefix { $0.isLetter || $0.isNumber }
            guard !first.isEmpty, first.contains(where: \.isNumber), name == "pages" ? first.drop(while: { $0 == "0" }) != value.drop(while: { $0 == "0" }) : Int(first) != nil && Int(first) != Int(value) else { continue }
            // JHEP's volume is its year too, with the DOI's number as the issue.
            if name == "volume", known.contains(where: { $0.name == "year" && $0.value == first }) {
                guard let number = file.value(entry, "number") else {
                    found.append(BibProblem(range: f.value, message: "The volume is the year here, and the issue isn't given: \(value), by the DOI", fixes: [[file.adding("number", value, to: entry)]], rank: .untidy))
                    continue
                }
                if Int(number) == Int(value) { continue }
            }
            let what = name == "pages" ? "page" : name
            found.append(problem(f, "The DOI is of \(what) \(value), and this says \(first)", value, "Make it"))
        }
        // Journal but neither volume nor page: the style prints it so without a word.
        let missing = known.filter { file.value(entry, $0.name) == nil && !misnamed.contains($0.name) && !($0.name == "pages" && entry["eid"] != nil) && !(isBiblatex && $0.name == "journal" && entry["journaltitle"] != nil) }
        if found.isEmpty, missing.contains(where: { $0.name == "volume" || $0.name == "pages" || $0.name == "journal" }), entry["date"] == nil || !missing.contains(where: { $0.name == "year" }) {
            let names = missing.map { $0.name == "pages" ? "page" : $0.name }.joined(separator: " or ")
            found.append(BibProblem(range: entry.keyRange, message: "This is printed without \(names), which its DOI gives", fixes: [[file.adding(missing, to: entry)]], explains: "journal"))
        }
        return found
    }

    // MARK: Characters and formulas

    /// Formulas and characters that aren't written as TeX needs them: what TeX stops at, and what it prints otherwise.
    private func formulas(_ f: BibFile.Field) -> BibProblem? {
        guard !BibFields.verbatim.contains(f.name), !f.isBare, case let old = file.value(f), case let coded = Formulas(old), let slip = coded.slip,
              // TeX itself says which symbols its fonts lack, and later fonts have the `<`.
              !coded.slips.isSubset(of: hasASCII ? [.symbol, .relation] : [.symbol]),
              case let plain = BibPrinted.flat(old) as String, flat.lowercased().contains(plain.lowercased()) else { return nil }
        let new = !isBiblatex && !flat.contains(plain) ? shielded(coded.tex) : coded.tex, what = slip.what.count > 40 ? String(slip.what.prefix(38)) + "…" : slip.what
        guard new != old, slip.kind != .bare || stops else { return nil }
        let message: String
        switch slip.kind {
        case .web: message = "Formatting from a web page is printed as it is"
        case .address: message = "This address isn't printed as written: some of its characters are commands to TeX"
        case .bare: message = "“\(what)” is known only in formulas, and needs $ around it"
        case .script: message = what == "%" ? "“%” starts a comment here, so the rest of the line isn't printed" : what.count == 1 ? "“\(what)” is a command to TeX here" : "“\(what)” is a formula, and needs $ around it"
        case .typed: message = "“\(what)” is printed as it is typed, not as a sign"
        case .relation: message = "“\(what)” is printed as “\(["<": "¡", ">": "¿"][what] ?? "—")”: outside formulas this font has no such character"
        case .display: message = "“$$” puts this formula on a line of its own"
        case .symbol: return nil
        }
        return problem(f, message, new, "Write", Formulas.change(from: old, to: new), rank: coded.slips.contains(where: \.breaks) ? .breaks : .misprints)
    }

    // MARK: Field names

    /// A field the style never reads, under a name that is a slip away from one it does.
    private func unread(_ f: BibFile.Field) -> BibProblem? {
        if let reads { guard !reads.contains(f.name) else { return nil } } else if BibFields.known.contains(f.name) { return nil }
        let value = file.value(f).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count < 3 || !flat.contains(BibPrinted.flat(value) as String) else { return nil }
        let isOpen = { (n: String) in reads?.contains(n) != false && file.value(entry, n) == nil }
        var target = BibFields.aliases[f.name].flatMap { isOpen($0) ? $0 : nil }
        if target == nil, !BibFields.known.contains(f.name) {
            target = BibFields.core.map { ($0, ProjectNames.distance($0, f.name)) }.filter { $0.1 <= (f.name.count > 5 ? 2 : 1) && isOpen($0.0) }.min { $0.1 < $1.1 }?.0
        }
        guard let target else { return nil }
        let written = file.text.substring(with: f.nameRange)
        var edits = [(range: f.nameRange, new: target)]
        if f.name == "date" {
            guard let year = value.range(of: #"^\d{4}"#, options: .regularExpression) else { return nil }
            edits.append((f.value, String(value[year])))
        }
        return BibProblem(range: f.nameRange, message: "“\(written)” isn't printed: \(isBiblatex ? "biblatex" : "this style") doesn't know that field", fixes: [[file.fix(edits, "Call it", target)]], explains: target)
    }

    // MARK: What the style misses

    /// The style found no `field` in the entry.
    func missing(_ field: String) -> BibProblem {
        var fixes: [[IssueFix]] = []
        let eprint = file.value(entry, "eprint"), retype = { (t: String) in [file.fix([(entry.typeRange, t)], "Make it", "@" + t)] }
        // The style printed the arXiv number all the same.
        let isPrinted = ["journal", "note", "howpublished"].contains(field) && eprint.map { flat.contains($0) } ?? false
        if field == "journal" {
            if entry["booktitle"] != nil { fixes.append(retype("inproceedings")) }
            else if let eprint {
                if reads?.contains("eprint") == true { fixes.append(retype("misc")) }
                let id = withArchive(eprint) ?? eprint.replacingOccurrences(of: "arxiv:", with: "", options: .caseInsensitive)
                fixes.append([file.adding("journal", "arXiv:" + id, to: entry)])
            } else if entry["howpublished"] != nil || entry["url"] != nil { fixes.append(retype("misc")) }
        }
        if field == "year", let id = eprint?.range(of: #"\d{4}\.\d{4,5}"#, options: .regularExpression).map({ eprint![$0] }) { fixes.append([file.adding("year", "20" + id.prefix(2), to: entry)]) }
        if field == "booktitle", entry["journal"] != nil { fixes.append(retype("article")) }
        if field == "school", let f = entry["institution"] { fixes.append([file.fix([(f.nameRange, "school")], "Call it", "school")]) }
        if field == "institution", let f = entry["school"] { fixes.append([file.fix([(f.nameRange, "institution")], "Call it", "institution")]) }
        return BibProblem(range: entry.keyRange, message: "This reference has no \(field.replacingOccurrences(of: " and ", with: " or "))", fixes: fixes, rank: isPrinted ? .untidy : .misprints, kind: .missing, explains: field)
    }
}

/// What a DOI says in plain sight, for journals that build theirs from volume and page.
enum BibDOI {
    private static let aps = ["PhysRev": "Phys. Rev.", "PhysRevLett": "Phys. Rev. Lett.", "RevModPhys": "Rev. Mod. Phys.", "PhysRevResearch": "Phys. Rev. Res.",
                              "PhysRevApplied": "Phys. Rev. Appl.", "PhysRevMaterials": "Phys. Rev. Mater.", "PhysRevFluids": "Phys. Rev. Fluids", "PRXQuantum": "PRX Quantum"]
        .merging("ABCDEX".map { ("PhysRev\($0)", "Phys. Rev. \($0)") }) { $1 }
    private static let iop = ["1367-2630": "New J. Phys.", "1751-8121": "J. Phys. A: Math. Theor.", "0305-4470": "J. Phys. A: Math. Gen.", "0264-9381": "Class. Quantum Grav.",
                              "0953-8984": "J. Phys.: Condens. Matter", "0034-4885": "Rep. Prog. Phys."]

    static func fields(_ doi: String) -> [(name: String, value: String)]? {
        func groups(_ p: String) -> [String]? {
            let ns = doi as NSString
            return try! NSRegularExpression(pattern: p).firstMatch(in: doi, range: NSRange(location: 0, length: ns.length)).map { m in (1..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) } }
        }
        if let m = groups(#"10\.1103/(\w+)\.(\d+)\.([A-Z]?\d+)\s*$"#), let j = aps[m[0]] { return [("journal", j), ("volume", m[1]), ("pages", m[2])] }
        if let m = groups(#"10\.21468/SciPostPhys\.(\d+)\.\d+\.(\d+)\s*$"#) { return [("journal", "SciPost Phys."), ("volume", m[0]), ("pages", m[1])] }
        if let m = groups(#"10\.22331/q-(\d{4})-\d\d-\d\d-(\d+)\s*$"#), let y = Int(m[0]) { return [("journal", "Quantum"), ("volume", String(y - 2016)), ("pages", m[1]), ("year", m[0])] }
        if let m = groups(#"10\.1007/JHEP(\d\d)\((\d{4})\)(\d+)\s*$"#) { return [("journal", "J. High Energy Phys."), ("volume", m[0]), ("pages", m[2]), ("year", m[1])] }
        if let m = groups(#"10\.1088/(\d{4}-\d{3}[\dX])/(\d+)/\d+/(\w+)\s*$"#), let j = iop[m[0]] {
            // Papers with pages have their place in the issue here: `023`.
            return [("journal", j), ("volume", m[1])] + (m[2].count > 4 || m[0] == "1367-2630" ? [("pages", m[2])] : [])
        }
        return nil
    }
}

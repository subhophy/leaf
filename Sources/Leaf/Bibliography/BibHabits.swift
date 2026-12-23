import Foundation

/// How the references of one document write people, journals, volumes and compound words, to find the one that does it otherwise.
struct BibHabits {
    private var people: [String: [BibNames.Person]] = [:]
    /// Journals that others write otherwise: with their capitals, or in the form most use.
    private var journals: [String: (name: String, entry: String)] = [:]

    /// The words that a title joins, by what they join: how many titles do it with a dash, and with a hyphen, and the first of each.
    private var joined: [String: [Bool: (count: Int, entry: String)]] = [:]
    /// Those that some title writes in small letters, so that they aren't two people's names.
    private var common: Set<String> = []
    /// Journals that give their year as the volume, or its month.
    private var volumes: [(journal: String, isYear: Bool, entry: String)] = []
    /// The last year from which a journal's article has a range of pages.
    private var paged: [String: Int] = [:]

    init() {}

    init(_ entries: [(BibFile, BibFile.Entry)]) {
        /// How often each is there, and the first entry with it.
        var written: [String: (count: Int, entry: String)] = [:]
        for (file, e) in entries {
            for f in ["author", "editor"].compactMap({ e[$0] }) where !f.isBare {
                let all = BibNames.split(file.value(f)), writers = BibNames.writers(all)
                for n in all where !n.hasPrefix("{") && n.lowercased() != "others" && !BibNames.isOrganisation(n) {
                    var parts = BibNames.parts(n)
                    if let dotted = BibNames.dotted(parts.first) { parts.first = dotted }          // the form to suggest
                    let p = BibNames.Person(parts.hasComma ? parts.text : parts.first + " " + parts.last, in: e.key, among: writers)
                    for k in p.keys { people[k, default: []].append(p) }
                }
            }
            if let title = e["title"], !title.isBare {
                for c in Dictionary(grouping: Self.compounds(in: file.value(title)), by: \.word).values {
                    joined[c[0].word, default: [:]][c[0].isDash, default: (0, e.key)].count += 1
                    if !c[0].isNames { common.insert(c[0].word) }
                }
            }
            guard let j = Self.journal(e, file) else { continue }
            written[j, default: (0, e.key)].count += 1
            if let isYear = Self.countsYears(e, file) { volumes.append((j, isYear, e.key)) }
            if let y = Self.year(e, file), file.value(e, "pages")?.range(of: #"\d\s*[-–]+\s*\w*\d"#, options: .regularExpression) != nil { paged[j.lowercased()] = max(y, paged[j.lowercased()] ?? y) }
        }
        for (j, own) in written { journals[j] = Self.better(j, own.count, written) }
    }

    static func journal(_ e: BibFile.Entry, _ file: BibFile) -> String? {
        guard let f = e["journal"] ?? e["journaltitle"], !f.isBare, case let j = file.value(f).trimmingCharacters(in: .whitespacesAndNewlines), !j.isEmpty, j.range(of: "arxiv", options: .caseInsensitive) == nil else { return nil }
        return j
    }

    /// The same person in another entry, where the name says more and prints otherwise.
    func better(_ p: BibNames.Person, _ abbreviates: Bool) -> BibNames.Person? {
        let others = p.keys.flatMap { people[$0] ?? [] }.filter { $0.entry != p.entry && $0.isWhole && $0.isLikely(p) }
        guard let best = others.max(by: { $0.fullness < $1.fullness }), best.fullness > p.fullness, best.shown(abbreviates).filter(\.isLetter) != p.shown(abbreviates).filter(\.isLetter) else { return nil }
        // Two people who share the initials of this one: no telling which it is.
        guard !p.given[0].isInitial || Set(others.filter { !$0.given[0].isInitial }.map { $0.given[0].keys.min()! }).count < 2 else { return nil }
        return best
    }

    /// Someone else's entry that may be this person's, under another first name: `D. E. Smith` and `Edward Smith`, who write with the same people.
    func namesake(_ p: BibNames.Person) -> BibNames.Person? {
        let isShort = p.given.count > 1 && p.given.allSatisfy(\.isInitial), all = p.keys.flatMap { people[$0] ?? [] }
        func fits(_ a: BibNames.Person, _ b: BibNames.Person) -> Bool {
            a.given.count > 1 && a.given.allSatisfy(\.isInitial) && b.given.first.map { g in !g.isInitial && g.initial != a.given[0].initial && a.given.dropFirst().contains { $0.initial == g.initial } } ?? false
        }
        let others = all.filter { q in q.entry != p.entry && !q.coauthors.isDisjoint(with: p.coauthors) && (isShort ? fits(p, q) : fits(q, p)) }
        guard let other = others.first, case let like = Set(all.filter { $0.given.first?.initial == p.given.first?.initial }.map(\.entry)).count, case let unlike = Set(all.filter { $0.given.first?.initial == other.given.first?.initial }.map(\.entry)).count else { return nil }
        // Someone who goes by that first name too, or a third of the name, is another person.
        guard all.allSatisfy({ [p.given.first?.initial, other.given.first?.initial].contains($0.given.first?.initial) }), !all.contains(where: { q in q.given.first.map { !$0.isInitial && $0.initial == (isShort ? p : other).given[0].initial } ?? false }) else { return nil }
        return unlike > like || unlike == like && isShort ? other : nil
    }

    /// Whether another entry names this person, in so many words.
    func knows(_ name: String) -> Bool {
        let p = BibNames.Person(name, in: "", among: [])
        guard let first = p.given.first else { return false }
        return p.keys.contains { people[$0]?.contains { $0.given.first.map { !$0.keys.isDisjoint(with: first.keys) } ?? false } ?? false }
    }

    /// The same journal as others have it: with its capitals, or in the form most use.
    func better(_ journal: String) -> (name: String, entry: String)? { journals[journal] }

    /// Another entry of the same journal that counts its volumes the other way, if that is how most do.
    func volume(like e: BibFile.Entry, _ file: BibFile) -> String? {
        guard let j = Self.journal(e, file), let isYear = Self.countsYears(e, file), case let same = volumes.filter({ $0.journal == j || BibComparison.sameJournal($0.journal, j) }),
              let other = same.first(where: { $0.isYear != isYear }), case let count = same.filter({ $0.isYear == isYear }).count else { return nil }
        return same.count > 2 * count || same.count == 2 * count && isYear ? other.entry : nil
    }

    /// Whether a volume is the year, or its month as in `JHEP 09 (2024)`; nil if it is a volume.
    static func countsYears(_ e: BibFile.Entry, _ file: BibFile) -> Bool? {
        guard let v = file.value(e, "volume")?.trimmingCharacters(in: .whitespaces), let year = year(e, file) else { return nil }
        if v == String(year) { return file.value(e, "number").flatMap { Int($0) }.map { (1...12).contains($0) } == true ? true : nil }
        return v.count == 2 && (1...12).contains(Int(v) ?? 0) ? false : nil
    }

    static func year(_ e: BibFile.Entry, _ file: BibFile) -> Int? { (file.value(e, "year") ?? file.value(e, "date")).flatMap { Int($0.trimmingCharacters(in: .whitespaces).prefix(4)) } }

    /// Whether the journal still counted pages when `e` appeared, and not articles.
    func countsPages(_ e: BibFile.Entry, _ file: BibFile) -> Bool {
        guard let year = Self.year(e, file) else { return false }
        // The first journals to number their articles did so in 1997.
        return year < 1997 || Self.journal(e, file).flatMap { paged[$0.lowercased()] }.map { year <= $0 } == true
    }

    /// The words of `title` that a hyphen or a dash joins, in twos, and where.
    static func compounds(in title: String) -> [(word: String, shown: String, isDash: Bool, joint: NSRange, isNames: Bool)] {
        let ns = title as NSString, isName = { (s: String) in s.first?.isUppercase == true && s.dropFirst().contains(where: \.isLowercase) }
        return compound.matches(in: title, range: NSRange(location: 0, length: ns.length)).map { m in
            let (a, b) = (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 3)))
            let word = (a + "-" + (b.count > 3 && b.hasSuffix("s") ? String(b.dropLast()) : b)).lowercased()
            return (word, a + ns.substring(with: m.range(at: 2)).replacingOccurrences(of: "--", with: "–") + b, ns.substring(with: m.range(at: 2)) != "-", m.range(at: 2), isName(a) && isName(b))
        }
    }
    private static let compound = try! NSRegularExpression(pattern: #"(?<![\p{L}\d\\$}–-])(\p{L}{2,})\}?(--|–|-)\{?(\p{L}{2,})(?![\p{L}\d{–-]|\}[–-])"#)

    /// The entry that joins this word the other way, if that is how most do; of as many, people's names have the dash.
    func otherwise(_ word: String, isDash: Bool) -> String? {
        guard let all = joined[word], let own = all[isDash]?.count, let other = all[!isDash] else { return nil }
        return other.count > own || other.count == own && isDash == common.contains(word) ? other.entry : nil
    }

    private static func better(_ journal: String, _ count: Int, _ all: [String: (count: Int, entry: String)]) -> (name: String, entry: String)? {
        let low = journal.lowercased()
        // Words with a capital in front, as `eLife` and `bioRxiv` have on purpose without one; then what most write (`Phys. ReV.` is a slip).
        let capitals = { (s: String) in s.split(separator: " ").filter { $0.first!.isUppercase }.count + (s.range(of: #"^\p{Ll}+\p{Lu}"#, options: .regularExpression) != nil ? 2 : 0) }
        let same = all.filter { $0.key != journal && $0.key.lowercased() == low }
        if let best = same.max(by: { (capitals($0.key), $0.value.count, $0.key) < (capitals($1.key), $1.value.count, $1.key) }) { return (capitals(best.key), best.value.count) > (capitals(journal), count) ? (best.key, best.value.entry) : nil }
        let printed = { (s: String) in (BibPrinted.flat(s) as String).lowercased() }
        let rivals = all.filter { $0.key.lowercased().first == low.first && printed($0.key) != printed(journal) && BibComparison.sameJournal($0.key, journal) }
        guard let most = rivals.max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) }), (most.value.count, most.key) > (count, journal) else { return nil }
        return better(most.key, most.value.count, rivals) ?? (most.key, most.value.entry)
    }

    /// `Journal of applied physics` with its capitals: an English name, as its small words tell.
    static func capitalised(_ journal: String) -> String? {
        let small: Set<String> = ["of", "and", "the", "in", "for", "on", "to", "its", "a", "an"]
        var words = journal.components(separatedBy: " ")
        guard words.count > 2, words.contains(where: { small.contains($0) && $0 != "a" && $0 != "on" && $0 != "in" }) else { return nil }
        for k in words.indices.dropFirst() where words[k].count > 3 && words[k].allSatisfy({ $0.isASCII && ($0.isLowercase || $0 == ",") }) { words[k] = words[k].prefix(1).uppercased() + words[k].dropFirst() }
        let new = words.joined(separator: " ")
        return new == journal ? nil : new
    }
}

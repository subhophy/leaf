import Foundation

/// How the references of one document name people and journals, to find the one that does it otherwise.
struct BibHabits {
    private var people: [String: [BibNames.Person]] = [:]
    /// Journals that others write otherwise: with their capitals, or in the form most use.
    private var journals: [String: (name: String, entry: String)] = [:]

    init() {}

    init(_ entries: [(BibFile, BibFile.Entry)]) {
        /// How often each is there, and the first entry with it.
        var written: [String: (count: Int, entry: String)] = [:]
        for (file, e) in entries {
            for f in ["author", "editor"].compactMap({ e[$0] }) where !f.isBare {
                let all = BibNames.split(file.value(f)), last = BibNames.lastNames(all)
                for n in all where !n.hasPrefix("{") && n.lowercased() != "others" && !BibNames.isOrganisation(n) {
                    var parts = BibNames.parts(n)
                    if let dotted = BibNames.dotted(parts.first) { parts.first = dotted }          // the form to suggest
                    let p = BibNames.Person(parts.hasComma ? parts.text : parts.first + " " + parts.last, in: e.key, among: last)
                    for k in p.keys { people[k, default: []].append(p) }
                }
            }
            if let j = Self.journal(e, file) { written[j, default: (0, e.key)].count += 1 }
        }
        for (j, own) in written { journals[j] = Self.better(j, own.count, written) }
    }

    static func journal(_ e: BibFile.Entry, _ file: BibFile) -> String? {
        guard let f = e["journal"] ?? e["journaltitle"], !f.isBare, case let j = file.value(f).trimmingCharacters(in: .whitespacesAndNewlines), !j.isEmpty, j.range(of: "arxiv", options: .caseInsensitive) == nil else { return nil }
        return j
    }

    /// The same person in another entry, where the name says more and prints otherwise.
    func better(_ p: BibNames.Person, _ abbreviates: Bool) -> BibNames.Person? {
        let others = p.keys.flatMap { people[$0] ?? [] }.filter { $0.entry != p.entry && $0.isLikely(p) }
        guard let best = others.max(by: { $0.fullness < $1.fullness }), best.fullness > p.fullness, best.shown(abbreviates) != p.shown(abbreviates) else { return nil }
        // Two people who share the initials of this one: no telling which it is.
        guard !p.given[0].isInitial || Set(others.filter { !$0.given[0].isInitial }.map { $0.given[0].keys.min()! }).count < 2 else { return nil }
        return best
    }

    /// Whether another entry names this person, in so many words.
    func knows(_ name: String) -> Bool {
        let p = BibNames.Person(name, in: "", among: [])
        guard let first = p.given.first else { return false }
        return p.keys.contains { people[$0]?.contains { $0.given.first.map { !$0.keys.isDisjoint(with: first.keys) } ?? false } ?? false }
    }

    /// The same journal as others have it: with its capitals, or in the form most use.
    func better(_ journal: String) -> (name: String, entry: String)? { journals[journal] }

    private static func better(_ journal: String, _ count: Int, _ all: [String: (count: Int, entry: String)]) -> (name: String, entry: String)? {
        let low = journal.lowercased(), capitals = { (s: String) in s.filter(\.isUppercase).count }
        if let same = all.first(where: { $0.key != journal && $0.key.lowercased() == low }) { return capitals(same.key) > capitals(journal) ? (same.key, same.value.entry) : nil }
        let rivals = all.filter { $0.key != journal && $0.key.lowercased().first == low.first && BibComparison.sameJournal($0.key, journal) }
        guard let most = rivals.max(by: { ($0.value.count, $0.key) < ($1.value.count, $1.key) }), (most.value.count, most.key) > (count, journal) else { return nil }
        return (most.key, most.value.entry)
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

import Foundation

/// The authors a record gives, written as the entry's program reads them, and held against the entry's own.
extension BibRecord {
    struct Person {
        /// As it goes into an entry, in Unicode: `van der Berg, Jan`.
        let name: String

        private init(name: String) { self.name = name }

        /// A person whose names the service knows apart; `family` may hold all of them.
        init(family: String, given: String, suffix: String) {
            var family = BibRecord.oneLine(family), given = BibRecord.oneLine(given), suffix = suffix.trimmingCharacters(in: .whitespaces)
            // A last name in capitals, as some publishers print them.
            if family.count > 3, family.contains(where: \.isLetter), !family.contains(where: \.isLowercase) {
                family = Self.lowered(family)
                // Then MAX is no M. A. X.
                given = BibNames.words(given).map { w in w.count > 2 && !w.contains(".") && w.folding(options: .diacriticInsensitive, locale: nil).contains { "AEIOUY".contains($0) } ? Self.lowered(w) : w }.joined(separator: " ")
            }
            // What isn't a Jr. is one more first name.
            if !suffix.isEmpty, !BibNames.isJunior(suffix) { (given, suffix) = (given + " " + suffix, "") }
            guard !given.isEmpty else {
                self.init(whole: family)
                return
            }
            given = given.replacingOccurrences(of: #"[‐‑–−]"#, with: "-", options: .regularExpression)
            let p = BibNames.Parts(last: family, junior: suffix, first: BibNames.dotted(BibNames.spaced(given) ?? given) ?? BibNames.spaced(given) ?? given, hasComma: true)
            self.init(name: BibNames.rearranged(p.text, isBiblatex: true)?.name ?? p.text)
        }

        /// `Jan van der Berg Jr.`, in its parts.
        init(whole: String) {
            let whole = BibRecord.oneLine(whole)
            if BibNames.isOrganisation(whole) || !whole.contains(" ") { self.init(group: whole); return }
            let p = BibNames.parts(BibNames.rearranged(whole, isBiblatex: false)?.name ?? whole)
            self.init(family: p.last, given: p.first, suffix: p.junior)
        }

        /// A collaboration, or anyone with one name.
        init(group: String) { self.init(name: group.contains(" ") ? "{\(BibRecord.oneLine(group))}" : group) }

        var isGroup: Bool { name.hasPrefix("{") }

        private static func lowered(_ s: String) -> String {
            BibNames.words(s).map { w in
                BibNames.isParticle(w.lowercased()) ? w.lowercased() : w.split(separator: "-", omittingEmptySubsequences: false).map { $0.prefix(1) + $0.dropFirst().lowercased(with: Locale(identifier: w.contains("İ") ? "tr" : "en")) }.joined(separator: "-")
            }.joined(separator: " ")
        }
    }

    /// The author field of an entry that has `yours`: the same where they agree, with only those names put right that say less or otherwise.
    func authors(for yours: String, isBiblatex: Bool) -> String {
        let write = { (p: Person) in isBiblatex ? p.name : BibText.coded(p.name) }
        let all = people.map(write).joined(separator: " and ")
        var names = BibNames.split(yours), end: [String] = []
        if let last = names.last, last == "others" || BibNames.isEtAl(last) { end = [names.removeLast()] }
        let isGroup = { (n: String) in BibNames.isOrganisation(n) || n.hasPrefix("{") && !n.contains(",") }
        let own = names.indices.filter { !isGroup(names[$0]) }, theirs = people.filter { !$0.isGroup }
        // Only the collaboration, or a list that stops early on purpose.
        if own.isEmpty, !names.isEmpty { return yours }
        guard end.isEmpty ? own.count == theirs.count : own.count <= theirs.count else { return all }
        var isSame = true
        for (k, their) in zip(own, theirs) {
            switch Self.compare(names[k], their.name) {
            case .same: break
            case .less: names[k] = write(their); isSame = false
            case .other: return all
            }
        }
        return isSame ? yours : (names + end).joined(separator: " and ")
    }

    private enum Agreement { case same, less, other }

    /// `yours` against `theirs`: an initial is as good as the name, but not a letter without its mark.
    private static func compare(_ yours: String, _ theirs: String) -> Agreement {
        let a = BibNames.Person(BibNames.rearranged(yours, isBiblatex: false)?.name ?? yours, in: "", among: []), b = BibNames.Person(theirs, in: "", among: [])
        guard let x = a.given.first, let y = b.given.first else { return a.keys.isDisjoint(with: b.keys) ? .other : .same }
        guard !a.keys.isDisjoint(with: b.keys), x.initial == y.initial else {
            // The same letters, divided otherwise: a double last name.
            let whole = { (p: BibNames.Person) in BibNames.Person.keys(p.given.map(\.shown).joined() + p.last) }
            return whole(a).isDisjoint(with: whole(b)) ? .other : .less
        }
        let isMarked = { (s: String) in s.contains { !$0.isASCII && $0.isLetter } }
        if isMarked(b.last), !isMarked(a.last) { return .less }
        // First names, where both are spelt out.
        return zip(a.given, b.given).contains { g, h in !g.isInitial && !h.isInitial && isMarked(h.shown) && !isMarked(g.shown) && !g.keys.isDisjoint(with: h.keys) } ? .less : .same
    }
}

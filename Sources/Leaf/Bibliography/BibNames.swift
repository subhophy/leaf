import Foundation

/// People's names as BibTeX reads them: a list joined by `and`, each `First von Last`,
/// `von Last, First` or `von Last, Jr, First`.
enum BibNames {
    /// `s` split where `separator` stands outside braces.
    static func split(_ s: String, at separator: String = #"\s+and\s+"#) -> [String] {
        let ns = s as NSString
        // Inside braces, characters that match nothing.
        var u = ns.utf16Units, depth = 0
        for i in u.indices {
            if u[i] == TeXChar.openBrace { depth += 1 } else if u[i] == TeXChar.closeBrace { depth -= 1 } else if depth > 0 { u[i] = 0 }
        }
        var out: [String] = [], from = 0
        for m in try! NSRegularExpression(pattern: separator, options: .caseInsensitive).matches(in: String(decoding: u, as: UTF16.self), range: NSRange(location: 0, length: u.count)) {
            out.append(ns.substring(with: NSRange(location: from, length: m.range.location - from)))
            from = NSMaxRange(m.range)
        }
        return (out + [ns.substring(from: from)]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func count(_ s: String, _ separator: String) -> Int { split(s, at: separator).count - 1 }

    private static func `is`(_ s: String, _ pattern: String) -> Bool { s.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }

    static func isEtAl(_ s: String) -> Bool { `is`(s.lowercased(), #"\{?(\\(emph|textit)\{|\\(it|em) )?et\.?[\s~]*al\.?\}*|\.\.\.|…|\\l?dots(\{\})?|other"#) }

    private static let initials = #"(?:\p{Lu}\.?[\s~-]*){1,4}"#
    /// The same before a last name: the A of Afacan is none.
    private static let leading = #"(?:\p{Lu}(?:\.[\s~-]*|[\s~-]+)){1,4}"#
    private static let surname = #"(?:\p{Ll}+ ){0,2}\p{Lu}[\p{L}'’-]*\p{Ll}[\p{L}'’-]*"#
    private static let roman = #"I{2,3}|IV|VI{0,3}"#

    static func isOrganisation(_ s: String) -> Bool {
        s.contains(" ") && !s.contains("{") && !s.contains(",")
            && s.range(of: #"\b(Collaborations?|Consortium|Team|Group|Institute|University|Society|Organi[sz]ation|Association|Agency|Laborator(y|ies)|Foundation|Committee|Administration|Bureau|Office|Ministry|Commission|Company|Council|Corporation|Inc|Ltd|Department|Cent(er|re))\b"#, options: .regularExpression) != nil
    }

    /// The people in what BibTeX takes for one name; nil if it is one.
    static func people(in s: String) -> [String]? {
        if count(s, ";") > 0 { return split(s, at: ";").flatMap { people(in: $0) ?? [$0] } }
        if count(s, #"\s(?:\\?&)\s"#) > 0, !isOrganisation(s) { return split(s, at: #",?\s+\\?&\s+"#).flatMap { people(in: $0) ?? [$0] } }
        let parts = split(s, at: ",")
        guard parts.count > 1 else { return nil }
        // A. Smith, B. Jones
        if parts.allSatisfy({ `is`($0, leading + surname) }) || parts.count > 2 && parts.allSatisfy({ $0.contains(" ") && !`is`($0, initials) }) && !parts.contains(where: isJunior) {
            return parts.map { lastFirst($0) ?? $0 }
        }
        // Smith, J., Jones, B.
        if parts.count > 3, parts.count % 2 == 0, stride(from: 1, to: parts.count, by: 2).allSatisfy({ `is`(parts[$0], initials) }) {
            return stride(from: 0, to: parts.count, by: 2).map { parts[$0] + ", " + parts[$0 + 1] }
        }
        // Smith J, Jones AB
        if parts.allSatisfy({ lastFirst($0) != nil }) { return parts.map { lastFirst($0)! } }
        return nil
    }

    /// `Smith, John, Jr` in BibTeX's order, `Smith, Jr, John`.
    static func juniorSecond(_ s: String) -> String? {
        let parts = split(s, at: ",")
        return parts.count == 3 && isJunior(parts[2]) ? [parts[0], parts[2], parts[1]].joined(separator: ", ") : nil
    }

    static func isJunior(_ s: String) -> Bool { `is`(s, #"[JS]r\.?|"# + roman) }

    /// `Smith J.` or `Smith JB` as `Smith, J. B.`; nil if the name isn't so.
    static func lastFirst(_ s: String) -> String? {
        guard let r = s.range(of: #"\s(\p{Lu}{1,3}|(\p{Lu}\.[\s-]?){1,4})$"#, options: .regularExpression), `is`(String(s[..<r.lowerBound]), surname) else { return nil }
        let given = s[r].trimmingCharacters(in: .whitespaces)
        guard !`is`(given, roman) else { return nil }
        return s[..<r.lowerBound] + ", " + (given.contains(".") ? spaced(given) ?? given : given.map { "\($0)." }.joined(separator: " "))
    }

    /// `J.J. Sakurai` with a space between the initials.
    static func spaced(_ s: String) -> String? {
        let new = s.replacingOccurrences(of: #"\b(\p{Lu}\.)(?=\p{Lu})"#, with: "$1 ", options: .regularExpression)
        return new == s ? nil : new
    }

    // MARK: A name's parts

    /// `von Last`, `Jr` and `First`, as BibTeX tells them apart, near enough.
    struct Parts {
        var last: String, junior = "", first: String
        /// Whether it was written `Last, First`.
        let hasComma: Bool

        var text: String { ([last] + [junior, first].filter { !$0.isEmpty }).joined(separator: ", ") }
        /// The first names, one by one.
        var given: [String] { words(first) }
    }

    /// `s` split at spaces and ties outside braces.
    static func words(_ s: String) -> [String] {
        var depth = 0
        return s.split(omittingEmptySubsequences: true) { c in
            if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            return depth == 0 && (c == "~" || c.isWhitespace)
        }.map(String.init)
    }

    static func parts(_ s: String) -> Parts {
        let p = split(s, at: ",")
        if p.count > 1 { return Parts(last: p[0], junior: p.count > 2 ? p[1] : "", first: p.count > 2 ? p[2] : p[1], hasComma: true) }
        let w = words(s)
        guard w.count > 1 else { return Parts(last: s, first: "", hasComma: false) }
        let from = w.dropFirst().dropLast().firstIndex { $0.first!.isLowercase } ?? w.count - 1
        return Parts(last: w[from...].joined(separator: " "), first: w[..<from].joined(separator: " "), hasComma: false)
    }

    private static let particle = #"(?:van|von|der|den|de|la|di|du|da|das|do|dos|del|della|ter|ten|te|zu|zur|af|av|le|'t)"#

    static func isParticle(_ s: String) -> Bool { `is`(s, particle) }

    /// A name whose parts BibTeX (or Biber) can't tell apart as it stands: what is misread, and the name written so that it isn't.
    static func rearranged(_ s: String, isBiblatex: Bool) -> (why: String, name: String)? {
        let shown = BibText.plain(s)
        if !s.contains(","), !s.hasPrefix("{") {
            // Martin Luther King Jr.
            if let r = s.range(of: #"\s([JS]r\.?|"# + roman + ")$", options: .regularExpression), words(String(s[..<r.lowerBound])).count > 1 {
                var p = parts(String(s[..<r.lowerBound]))
                p.junior = s[r].trimmingCharacters(in: .whitespaces)
                return ("“\(p.junior)” is read as the last name of “\(shown)”", p.text)
            }
            // Ludwig Van Beethoven, but not Nguyen Van Thanh, whose Van is a first name.
            let w = words(s)
            if w.count > 2, !isVietnamese(w), let k = w.dropFirst().dropLast().firstIndex(where: { `is`($0, #"V[ao]n|De|Der|Den|Di|Du|Del|Della|La|Le|Ter|Ten"#) }) {
                return ("“\(w[k])” is read as a middle name of “\(shown)”", Parts(last: w[k...].joined(separator: " "), first: w[..<k].joined(separator: " "), hasComma: true).text)
            }
            // Kyung-hwan Kim: a small letter after a hyphen starts the last name.
            if !isBiblatex, let k = w.dropLast().firstIndex(where: { `is`($0, #"\p{Lu}\p{L}*-\p{Ll}\p{L}*"#) }) {
                return ("“\(w[k].drop { $0 != "-" }.dropFirst())” is read as part of the last name of “\(shown)”", Parts(last: w[(w.count - 1)...].joined(), first: w[..<(w.count - 1)].joined(separator: " "), hasComma: true).text)
            }
            // Gerard 't Hooft
            if isBiblatex, let k = w.dropFirst().dropLast().firstIndex(where: { `is`($0, "['’]t") }) {
                return ("“\(w[k])” is read as a middle name of “\(shown)”", Parts(last: w[k...].joined(separator: " "), first: w[..<k].joined(separator: " "), hasComma: true).text)
            }
        }
        // Beethoven, Ludwig van
        var p = parts(s)
        if p.hasComma, let r = p.first.range(of: #"(?<=\s)"# + particle + #"(?:\s+"# + particle + ")*$", options: .regularExpression) {
            (p.last, p.first) = (p.first[r] + " " + p.last, p.first[..<r.lowerBound].trimmingCharacters(in: .whitespaces))
            return ("“\(p.last.prefix { $0 != " " })” is read as a first name of “\(shown)”", p.text)
        }
        return nil
    }

    private static func isVietnamese(_ w: [String]) -> Bool {
        w.contains { $0.contains { BibText.isVietnamese($0) || $0 == "Đ" || $0 == "đ" } }
            || ["Nguyen", "Tran", "Le", "Pham", "Phan", "Hoang", "Huynh", "Vu", "Vo", "Dang", "Bui", "Do", "Ho", "Ngo", "Duong", "Ly", "Dinh", "Trinh", "Truong", "Doan", "Luong", "Mai", "Ta", "Cao"].contains(w[0])
    }

    /// First names that a style shortens to something else, written so that it doesn't: why, and the name.
    /// Biber knows letters; BibTeX knows bytes.
    static func shortenable(_ s: String, isBiblatex: Bool) -> (why: String, name: String)? {
        var p = parts(s)
        guard !p.first.isEmpty, !s.hasPrefix("{") else { return nil }
        let old = p.first
        // Smith, JB: one name to either program.
        if !(p.last.count > 2 && !p.last.contains(where: \.isLowercase)) { p.first = apart(p.first) }
        if let new = spaced(p.first) { p.first = new }
        if p.first != old {
            p.first = dotted(p.first) ?? p.first
            return ("“\(BibText.plain(s))” loses an initial: \(isBiblatex ? "Biber" : "BibTeX") needs a space between them", p.text)
        }
        let spaces = p.first.replacingOccurrences(of: #"[\x{A0}\x{2000}-\x{200B}\x{202F}]+"#, with: " ", options: .regularExpression)
        if spaces != p.first { p.first = spaces; return ("“\(BibText.plain(s))” loses an initial: the space between its first names isn't the plain one", p.text) }
        let hyphens = p.first.replacingOccurrences(of: #"[‐‑–−]"#, with: "-", options: .regularExpression)
        if hyphens != p.first { p.first = hyphens; return ("“\(BibText.plain(s))” loses the initial after its hyphen, which isn't the plain one", p.text) }
        guard !isBiblatex else { return nil }
        // Yu. Manin: one letter in Russian.
        if let r = p.first.range(of: #"\b(Yu|Ya|Ye|Zh|Ch|Sh|Kh|Ts|Ju)(?=\.)"#, options: .regularExpression) {
            p.first.replaceSubrange(r, with: "{\\relax \(p.first[r])}")
            return ("“\(BibText.plain(s))” is shortened to one letter: “\(old[r])” is one in Russian", p.text)
        }
        // A letter that isn't ASCII, or an accent outside braces, starts one of them.
        if p.first.range(of: #"(?:^|[\s~-])(?:[^\x00-\x7F]|\\)"#, options: .regularExpression) != nil, case let new = BibText.coded(s), new != s {
            return ("BibTeX can't shorten “\(BibText.plain(s))”, as a first name starts with an accented letter", new)
        }
        return nil
    }

    /// `JB` as `J. B.`, where the other names are initials too.
    private static func apart(_ given: String) -> String {
        let w = words(given), isRun = { (s: String) in `is`(s, #"\p{Lu}{2,3}"#) && !`is`(s, roman) }
        guard w.contains(where: isRun), w.allSatisfy({ isRun($0) || $0.filter(\.isLetter).count == 1 }) else { return given }
        return w.map { isRun($0) ? $0.map { "\($0)." }.joined(separator: " ") : $0 }.joined(separator: " ")
    }

    /// Full stops for initials that have none: `Donald E` is `Donald E.`
    static func dotted(_ given: String) -> String? {
        let new = words(apart(given)).map { w in `is`(w, #"\p{Lu}(-\p{Lu})?"#) ? w.replacingOccurrences(of: "-", with: ".-") + "." : w }.joined(separator: " ")
        return new == words(given).joined(separator: " ") ? nil : new
    }

    /// An organisation with a word outside its braces, `The {ATLAS Collaboration}`, in one piece.
    static func whole(_ s: String) -> String? {
        guard !s.contains(","), s.contains("{"), case let w = words(s), w.count > 1, w.contains(where: { $0.hasPrefix("{") && $0.contains(" ") && isOrganisation($0.filter { $0 != "{" && $0 != "}" }) }) else { return nil }
        return "{" + s.replacingOccurrences(of: #"\{([^{}\\]*)\}"#, with: "$1", options: .regularExpression) + "}"
    }

    // MARK: The same person, written twice

    /// A person as some entry names them.
    struct Person {
        /// One of the first names, as it looks, and as people type it who have no accents.
        struct Given { let shown: String, keys: Set<String>, initial: Character?, isInitial: Bool }

        let name: String, entry: String
        let last: String, keys: Set<String>, given: [Given]
        let coauthors: Set<String>

        init(_ s: String, in entry: String, among coauthors: Set<String>) {
            let p = parts(s), names = p.given.count > 0 && !s.hasPrefix("{") ? shortenable(s, isBiblatex: false).map { parts($0.name).given } ?? p.given : p.given
            let keys = Self.keys(p.last)
            (name, self.entry, last, self.keys) = (s, entry, BibText.plain(p.last), keys)
            given = names.map { w in
                let shown = BibText.plain(w), keys = Self.keys(w)
                return Given(shown: shown, keys: keys, initial: keys.first?.first, isInitial: shown.filter(\.isLetter).count < 2)
            }
            self.coauthors = coauthors.filter { !keys.contains(String($0.prefix { $0 != " " })) }
        }

        /// `s` in small ASCII letters: with its umlauts as plain vowels, and as `oe`.
        static func keys(_ s: String) -> Set<String> {
            let low = BibText.plain(s).lowercased()
            guard !low.allSatisfy(\.isASCII) else { return [low.filter { $0.isLetter || $0.isNumber }] }
            let vowels = low.map { ["ä": "ae", "ö": "oe", "ü": "ue", "ø": "oe", "å": "aa"][$0] ?? String($0) }.joined()
            return Set([low, vowels].map { t in
                t.map { ["ø": "o", "ł": "l", "đ": "d", "ð": "d", "ı": "i", "æ": "ae", "œ": "oe", "ß": "ss", "þ": "th"][$0] ?? String($0) }.joined()
                    .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en")).filter { $0.isLetter || $0.isNumber }
            })
        }

        /// Whether `other`, of the same last name, is likely the same person: someone they both write with, two names in
        /// common, or the same names but for accents.
        func isLikely(_ other: Person) -> Bool {
            guard !given.isEmpty, !other.given.isEmpty else { return false }
            var full = given.count == other.given.count, agreed = 0
            for (a, b) in zip(given, other.given) {
                guard a.initial != nil, a.initial == b.initial else { return false }
                if a.isInitial || b.isInitial { full = false } else if a.keys.isDisjoint(with: b.keys) { return false }
                agreed += 1
            }
            return !coauthors.isDisjoint(with: other.coauthors) || agreed > 1 || full
        }

        /// Not `J. érôme` or `J. -P.`, which a program has cut up.
        var isWhole: Bool { !name.contains("\\if") && given.allSatisfy { $0.shown.first?.isUppercase == true } }

        /// How much the name says: accents first, then how many first names, then how many in full.
        var fullness: (Int, Int, Int) {
            ((last + given.map(\.shown).joined()).filter { !$0.isASCII && $0.isLetter }.count, given.count, given.filter { !$0.isInitial }.count)
        }
        /// As it prints: with initials alone in a style that shortens.
        func shown(_ abbreviates: Bool) -> String {
            (given.map { g in abbreviates || g.isInitial ? g.shown.split(separator: "-").map { "\($0.prefix(1))." }.joined(separator: "-") : g.shown } + [last]).joined(separator: " ").replacingOccurrences(of: "’", with: "'")
        }
    }

    static func lastNames(_ all: [String]) -> Set<String> { Set(all.filter { $0.lowercased() != "others" }.flatMap { Person.keys(parts($0).last) }) }

    /// The last names of `all` with an initial each, to tell people by those they write with.
    static func writers(_ all: [String]) -> Set<String> {
        Set(all.filter { $0.lowercased() != "others" }.flatMap { n -> [String] in
            let p = parts(n), initial = Person.keys(p.first).compactMap(\.first).min().map(String.init) ?? ""
            return Person.keys(p.last).map { "\($0) \(initial)" }
        })
    }
}

/// Which words of a title keep their capital in any style: acronyms, and people's and places' names.
struct ProperNames {
    /// Last names of the authors in the bibliography.
    let people: Set<String>
    /// Words the document's own prose writes with a capital in mid-sentence, and with a small letter.
    let capital: Set<String>, small: Set<String>
    /// Words the Mac's dictionary has only with a capital.
    let dictionary: Set<String>

    func contains(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        // QED, SU(2), McKay, the T of T-duality; not the article A.
        if letters.dropFirst().contains(where: \.isUppercase) || word.count == 1 && word != "A" || letters.count < word.count && letters.count < 3 && letters.first?.isUppercase == true { return true }
        guard word.first?.isUppercase == true else { return false }
        if Self.known.contains(word) { return true }
        return !small.contains(word.lowercased()) && (capital.contains(word) || people.contains(word) || dictionary.contains(word))
    }

    /// Read from the document's `.tex` files (`prose`) and its bibliography.
    init(prose: [String], authors: [String], dictionary: Set<String>) {
        self.dictionary = dictionary
        people = Set(authors.flatMap { BibNames.split($0) }.compactMap { n in
            let last = n.contains(",") ? String(n.prefix { $0 != "," }) : n.components(separatedBy: " ").last ?? n
            return last.count > 3 ? last.trimmingCharacters(in: .whitespaces) : nil
        })
        var capital = Set<String>(), small = Set<String>()
        let isLetter = { (c: UInt8) in (65...90).contains(c) || (97...122).contains(c) }
        for text in prose {
            for line in Array(text.utf8).split(separator: 10) where line.first != 37 {
                // Not headings, which may capitalise every word.
                if String(decoding: line.prefix(24), as: UTF8.self).range(of: #"^\s*\\(title|chapter|(sub)*section|paragraph|bibitem)"#, options: .regularExpression) != nil { continue }
                var afterSmall = false, i = line.startIndex
                while i < line.endIndex {
                    guard isLetter(line[i]) else { if line[i] != 32 { afterSmall = false }; i += 1; continue }
                    let from = i
                    while i < line.endIndex, isLetter(line[i]) { i += 1 }
                    let isSmall = line[from] >= 97, command = from > line.startIndex && line[from - 1] == 92
                    if !command, i - from > 3 {
                        let w = String(decoding: line[from..<i], as: UTF8.self)
                        if isSmall { small.insert(w) } else if afterSmall { capital.insert(w) }
                    }
                    afterSmall = isSmall && !command
                }
            }
        }
        (self.capital, self.small) = (capital, small)
    }

    private static let known = Set("""
        Abelian Aharonov Anderson Ashkin Avogadro Baker Banach Bardeen Bayes Bayesian Becchi Bell Berezinskii Bernoulli Berry Bessel Bethe Bloch Bogoliubov Boltzmann Born Bose Boson Brillouin Brouwer Brown Brownian \
        Burgers Calabi Carlo Cartan Casimir Cauchy Chern Clifford Cooper Coulomb Curie Debye Dedekind Dirac Dirichlet Doppler Dyson Ehrenfest Einstein Euclidean Euler Fermi Feynman Floquet Fock Fokker Fourier Fredholm \
        Frobenius Galerkin Galilean Galois Gauss Gaussian Gibbs Ginzburg Glauber Goldstone Grassmann Grothendieck Hadamard Haldane Hamilton Hamiltonian Hamiltonians Hausdorff Hawking Heisenberg Hermite Hermitian Hilbert \
        Hodge Hopf Hubbard Ising Jacobi Jaynes Jordan Josephson Kac Killing Kitaev Klein Kohn Kondo Kosterlitz Kubo Lagrange Lagrangian Lagrangians Landau Langevin Laplace Laplacian Laughlin Lebesgue Lie Lieb Lindblad \
        Lindbladian Liouville Liouvillian Lorentz Lorentzian Luttinger Majorana Markov Markovian Maxwell Meissner Minkowski Monte Moore Mott Moody Newton Newtonian Noether Onsager Pauli Peierls Penrose Planck Poincare \
        Poisson Potts Rabi Rayleigh Read Ricci Riemann Riemannian Rydberg Schmidt Schrodinger Schur Schwarz Schwarzschild Schwinger Shannon Shor Simons Sobolev Stark Stokes Thouless Trotter Turing Virasoro Vlasov Wannier Wess \
        Weyl Wick Wiener Wightman Wigner Wilson Witten Yang Yukawa Zeeman Zeno American British Chinese English European French German Greek Italian Japanese Russian Bayes Earth Mars Internet
        """.split { $0 == " " || $0 == "\n" }.map(String.init)).subtracting(["Boson", "Read", "Killing", "Brown", "Born", "Stark", "Bell"])
}

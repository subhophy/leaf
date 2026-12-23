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
    private static let surname = #"(?:\p{Ll}+ ){0,2}\p{Lu}[\p{L}'’-]*\p{Ll}[\p{L}'’-]*"#
    private static let roman = #"I{2,3}|IV|VI{0,3}"#

    static func isOrganisation(_ s: String) -> Bool {
        s.contains(" ") && !s.contains("{") && !s.contains(",")
            && s.range(of: #"\b(Collaborations?|Consortium|Team|Group|Institute|University|Society|Organi[sz]ation|Association|Agency|Laborator(y|ies)|Foundation|Committee|Council|Corporation|Inc|Ltd|Department|Cent(er|re))\b"#, options: .regularExpression) != nil
    }

    /// The people in what BibTeX takes for one name; nil if it is one.
    static func people(in s: String) -> [String]? {
        if count(s, ";") > 0 { return split(s, at: ";").flatMap { people(in: $0) ?? [$0] } }
        if count(s, #"\s(?:\\?&)\s"#) > 0, !isOrganisation(s) { return split(s, at: #",?\s+\\?&\s+"#).flatMap { people(in: $0) ?? [$0] } }
        let parts = split(s, at: ",")
        guard parts.count > 1 else { return nil }
        // A. Smith, B. Jones
        if parts.allSatisfy({ `is`($0, initials + surname) }) || parts.count > 2 && parts.allSatisfy({ $0.contains(" ") && !`is`($0, initials) }) && !parts.contains(where: isJunior) {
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

    private static func isJunior(_ s: String) -> Bool { `is`(s, #"[JS]r\.?|"# + roman) }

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

    /// `Émile Borel` with its first letter as BibTeX can read it, one letter to it whatever its bytes.
    static func accented(_ s: String) -> String? {
        // The first name: after the comma, or at the start.
        let at = s.firstIndex(of: ",").map { s[s.index(after: $0)...].firstIndex { !$0.isWhitespace } ?? s.startIndex } ?? s.startIndex
        guard s.contains(" "), let c = s[at...].first, !c.isASCII, let tex = BibText.accent(c) else { return nil }
        return s.replacingCharacters(in: at...at, with: tex)
    }
}

/// Which words of a title keep their capital in any style: acronyms, and people's and places' names.
struct ProperNames {
    /// Last names of the authors in the bibliography.
    let people: Set<String>
    /// Words the document's own prose writes with a capital in mid-sentence, and with a small letter.
    let capital: Set<String>, small: Set<String>

    func contains(_ word: String) -> Bool {
        let letters = word.filter(\.isLetter)
        // QED, SU(2), McKay, the T of T-duality; not the article A.
        if letters.dropFirst().contains(where: \.isUppercase) || word.count == 1 && word != "A" || letters.count < word.count && letters.count < 3 && letters.first?.isUppercase == true { return true }
        guard word.first?.isUppercase == true else { return false }
        if Self.known.contains(word) { return true }
        return !small.contains(word.lowercased()) && (capital.contains(word) || people.contains(word))
    }

    /// Read from the document's `.tex` files (`prose`) and its bibliography.
    init(prose: [String], authors: [String]) {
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

/// Text that has to become LaTeX before a style can print it.
enum BibText {
    private static let accents: [UInt32: String] = [0x300: "`", 0x301: "'", 0x302: "^", 0x303: "~", 0x304: "=", 0x306: "u", 0x307: ".", 0x308: "\"", 0x30A: "r", 0x30B: "H", 0x30C: "v", 0x327: "c", 0x328: "k"]
    private static let letters: [Character: String] = ["Ø": "O", "Ł": "L", "Æ": "AE", "Œ": "OE", "Å": "AA", "Þ": "TH", "Đ": "DJ", "ø": "o", "ł": "l"]

    /// An accented letter as `{\'E}`.
    static func accent(_ c: Character) -> String? {
        if let name = letters[c] { return "{\\\(name)}" }
        let u = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard u.count == 2, u[0].isASCII, let a = accents[u[1].value] else { return nil }
        return "{\\\(a)" + (a.first!.isLetter ? "{\(u[0])}" : "\(u[0])") + "}"
    }

    private static let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": "~", "&ndash;": "--", "&mdash;": "---", #"$\less$"#: "<", #"$\greater$"#: ">"]
    private static let tags = [("i|em|jats:italic", "\\emph{", "}"), ("b|strong|jats:bold", "\\textbf{", "}"), ("sub|jats:sub", "$_{", "}$"), ("sup|jats:sup", "$^{", "}$"),
                               (#"(?:mml:|jats:|/)?[a-z][\w:]*"#, "", "")]

    /// Without HTML's tags and entities, and what Crossref's BibTeX makes of them.
    static func withoutWebFormatting(_ s: String) -> String {
        var s = s
        for _ in 0..<2 { for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) } }
        for (tag, open, close) in tags {
            let re = try! NSRegularExpression(pattern: "<(?:\(tag))(?: [^<>]*)?>([^<>]*)</(?:\(tag))>")
            for _ in 0..<3 {
                s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                                withTemplate: NSRegularExpression.escapedTemplate(for: open) + "$1" + NSRegularExpression.escapedTemplate(for: close))
            }
        }
        return s
    }

    /// `s` with TeX's own characters escaped where they stand as text, and which it was first:
    /// the character, or "u" for a web address, which goes in `\url`.
    static func escaped(_ s: String) -> (String, String?) {
        let u = Array(s.utf16)
        var out: [UInt16] = [], i = 0, math = false, first: String?
        func rest(_ i: Int, starts p: String) -> Bool { u[i...].starts(with: p.utf16) }
        while i < u.count {
            let c = u[i]
            if c == TeXChar.backslash {
                if ["\\url", "\\href", "\\path"].contains(where: { rest(i, starts: $0) }), let end = u[i...].firstIndex(of: TeXChar.closeBrace) { out += u[i...end]; i = end + 1; continue }
                out += u[i..<min(i + 2, u.count)]
                i += 2
                continue
            }
            if !math, rest(i, starts: "http://") || rest(i, starts: "https://") {
                var end = i
                while end < u.count, !TeXChar.isBlank(u[end]), u[end] != TeXChar.comma, u[end] != TeXChar.closeBrace { end += 1 }
                while end > i, u[end - 1] == 46 { end -= 1 }
                if u[i..<end].contains(where: { "_%#&^~".utf16.contains($0) }) {
                    first = first ?? "u"
                    out += Array("\\url{".utf16) + u[i..<end] + [TeXChar.closeBrace]
                } else { out += u[i..<end] }
                i = end
                continue
            }
            if c == TeXChar.dollar { math.toggle() }
            if "&%#".utf16.contains(c) || !math && "_^".utf16.contains(c) {
                first = first ?? String(decoding: [c], as: UTF16.self)
                // `x_1` is a formula; elsewhere the character is meant.
                if "_^".utf16.contains(c), let last = out.last, TeXChar.isLetter(last), i + 1 < u.count, (48...57).contains(u[i + 1]), out.count < 2 || !TeXChar.isLetter(out[out.count - 2]) {
                    out.removeLast()
                    out += [TeXChar.dollar, last, c, u[i + 1], TeXChar.dollar]
                    i += 2
                    continue
                }
                out += c == 94 ? Array("\\^{}".utf16) : [TeXChar.backslash, c]
            } else { out.append(c) }
            i += 1
        }
        return (String(decoding: out, as: UTF16.self), first)
    }
}

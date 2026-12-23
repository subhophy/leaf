import Foundation

/// The formulas of a title, written so that TeX prints them: from the ways publishers send them
/// (MathML, HTML, TeX between `$$`), and from the slips of a `.bib` file (no `$`, Unicode symbols).
struct Formulas {
    /// What was amiss with a title, the first to say first: formatting of a web page, an address, a command or
    /// a character that only math takes, `->` for an arrow, `<` in text, `$$`, and a Unicode symbol.
    enum Slip: Int, Comparable {
        case web, address, bare, script, typed, relation, display, symbol
        static func < (a: Slip, b: Slip) -> Bool { a.rawValue < b.rawValue }
        /// TeX stops at it.
        var breaks: Bool { [.address, .bare, .script].contains(self) }
    }

    /// The title for TeX.
    let tex: String
    /// The first thing put right, and the characters it was; nil if the title was in order.
    let slip: (kind: Slip, what: String)?
    /// All that was put right.
    let slips: Set<Slip>
    /// It has a formula that TeX can't be given, such as a matrix.
    let isWhole: Bool

    /// `published`: a publisher's record, whose typography gives way to TeX's, and which may say a
    /// formula twice, once for each kind of reader. Otherwise the title is an entry's, already TeX in the main.
    init(_ title: String, published: Bool = false) {
        // A title copied into an entry as the publisher has it is a publisher's too.
        let isCopied = title.contains("{\\$}{\\$}"), published = published || isCopied || title.range(of: #"\$\$|<(\w+:)?(math|su[bp]|inline-formula)\b"#, options: .regularExpression) != nil
        let title = (isCopied ? Self.unescaped(title) : title).replacingOccurrences(of: #"&(?:amp;)?lt;(/?(?:i|em|b|strong|su[bp])\s*/?)&(?:amp;)?gt;"#, with: "<$1>", options: .regularExpression)
        var writer = Writer(published: published)
        let s = published ? Self.decoded(title.replacingOccurrences(of: #"\s{2,}<sup>[\d*†‡]+</sup>\s*$"#, with: "", options: .regularExpression)) : title
        writer.read(s)
        if published { writer.dropEchoes(); writer.space() }
        (tex, isWhole, slips) = (writer.text(), writer.isWhole, Set(writer.slips.map(\.kind)))
        slip = writer.slips.min { $0.kind < $1.kind }
    }

    /// `{\$}{\$}{\backslash}Lambda{\$}{\$}`, as Springer's `.bib` files have it: its TeX with every character escaped.
    private static func unescaped(_ s: String) -> String {
        s.replacingOccurrences(of: "{\\backslash}", with: "\\").replacingOccurrences(of: #"\{\\([$_{}&%#])\}|\{\\(\^)\{\}\}"#, with: "$1$2", options: .regularExpression)
    }

    /// Character references as characters, but for the `<` that would read as a tag.
    private static func decoded(_ s: String) -> String {
        var s = s.precomposedStringWithCanonicalMapping
        for _ in 0..<2 {
            for (k, v) in ["&amp;": "&", "&quot;": "\"", "&apos;": "'", "&nbsp;": " ", "&ndash;": "–", "&mdash;": "—"] { s = s.replacingOccurrences(of: k, with: v) }
        }
        // The preamble the American Institute of Physics sends along with each formula.
        return s.replacingOccurrences(of: #"\\(?:documentclass(?:\[[^\]]*\])?|usepackage(?:\[[^\]]*\])?|begin|end)\{(?:minimal|document|ams\w+|article)\}"#, with: "", options: .regularExpression)
    }

    // MARK: Symbols

    /// Characters of mathematics, by the command for each.
    static let symbols: [Character: String] = {
        var all: [Character: String] = [:]
        for (name, c) in TeXOutline.symbols where c.count == 1 && !["le", "ge", "S"].contains(name) { all[c.first!] = name }
        let more = """
            ± pm ∓ mp ∼ sim ≃ simeq ≈ approx ≅ cong ≡ equiv ∝ propto ← leftarrow ↔ leftrightarrow ⇒ Rightarrow ⇔ Leftrightarrow ⇌ rightleftharpoons ⟶ longrightarrow ↦ mapsto \
            ↑ uparrow ↓ downarrow ↗ nearrow ↘ searrow ⇄ rightleftarrows ≪ ll ≫ gg ∉ notin ∋ ni ⊂ subset ⊆ subseteq ⊃ supset ⊇ supseteq ∪ cup ∩ cap ∖ setminus ∅ emptyset ∀ forall ∃ exists ¬ neg \
            ∧ wedge ∨ vee ∑ sum ∏ prod ∫ int ∮ oint ∘ circ ◦ circ • bullet ⋆ star ∗ ast ⋅ cdot ∙ cdot ⊥ perp ∥ parallel ∣ mid ‖ Vert ⊙ odot ⊖ ominus ⊕ oplus ⋉ ltimes ⋊ rtimes ⋈ bowtie ≺ prec ≻ succ \
            ⩽ leqslant ⩾ geqslant ≲ lesssim ≳ gtrsim ≦ leqq ≧ geqq ⊗ otimes ⟂ perp △ triangle □ square ◇ Diamond ∠ angle ℜ Re ℑ Im ℵ aleph ℘ wp ϖ varpi ϱ varrho ς varsigma ϒ Upsilon ɛ varepsilon ℏ hbar µ mu ∆ Delta Ω Omega \
            ⋯ cdots ⋮ vdots 〈 langle 〉 rangle ′ prime ⊤ top ⊢ vdash ⌊ lfloor ⌋ rfloor ⌈ lceil ⌉ rceil ⁎ ast ⟷ longleftrightarrow ⨯ times ⟹ Longrightarrow ⟺ Longleftrightarrow ⊲ triangleleft ▵ triangle
            """.split(whereSeparator: \.isWhitespace)
        for i in stride(from: 0, to: more.count - 1, by: 2) { all[more[i].first!] = String(more[i + 1]) }
        return all
    }()
    /// The character each of those commands prints, and their other names.
    static let characters: [String: Character] = {
        var all = Dictionary(symbols.map { ($0.value, $0.key) }, uniquingKeysWith: { a, b in a < b ? a : b })
        for (name, c) in ["le": "≤", "ge": "≥", "ne": "≠", "rightarrow": "→", "gets": "←", "lbrace": "{", "vert": "|", "lvert": "|", "rvert": "|", "varnothing": "∅", "dag": "†"] as [String: Character] { all[name] = c }
        return all
    }()
    private static let doubled: [Character: String] = ["ℂ": "C", "ℍ": "H", "ℕ": "N", "ℙ": "P", "ℚ": "Q", "ℝ": "R", "ℤ": "Z"]
    private static let script: [Character: String] = ["ℋ": "H", "ℒ": "L", "ℬ": "B", "ℰ": "E", "ℱ": "F", "ℐ": "I", "ℳ": "M", "ℛ": "R"]
    private static let raised: [Character: Character] = ["⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4", "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9", "⁺": "+", "⁻": "-", "ⁿ": "n", "ⁱ": "i"]
    private static let lowered: [Character: Character] = ["₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4", "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9", "₊": "+", "₋": "-", "ₙ": "n", "ₓ": "x"]
    /// Marks over a letter, as Unicode's combining characters and as MathML's.
    private static let overs: [String: String] = ["\u{304}": "bar", "\u{305}": "bar", "¯": "bar", "‾": "bar", "\u{302}": "hat", "^": "hat", "ˆ": "hat", "\u{303}": "tilde", "~": "tilde", "˜": "tilde", "\u{307}": "dot", "˙": "dot",
                                                  "\u{308}": "ddot", "¨": "ddot", "\u{20D7}": "vec", "→": "vec", "\u{30C}": "check", "ˇ": "check"]
    /// Punctuation that TeX has its own way to write.
    private static let marks: [Character: String] = ["–": "--", "—": "---", "‐": "-", "‑": "-", "\u{A0}": " ", "\u{2009}": " ", "\u{200A}": "", "\u{2008}": " ", "\u{2002}": " ", "\u{2003}": " ", "\u{202F}": " ", "\u{200B}": "", "\u{FEFF}": "",
                                                     "‘": "`", "’": "'", "“": "``", "”": "''", "…": "\\ldots{}"]
    /// Commands that only math takes, besides those of `symbols`, and how many arguments follow.
    private static let mathOnly: [String: Int] = ["sqrt": 1, "frac": 2, "mathrm": 1, "mathbf": 1, "mathbb": 1, "mathcal": 1, "mathfrak": 1, "mathscr": 1, "mathsf": 1, "mathit": 1, "bar": 1, "hat": 1, "tilde": 1, "vec": 1, "dot": 1, "ddot": 1,
                                                  "overline": 1, "widetilde": 1, "widehat": 1, "bm": 1, "boldsymbol": 1, "mathds": 1, "mathbbm": 1, "tfrac": 2, "dfrac": 2, "ket": 1, "bra": 1, "braket": 1, "ketbra": 2, "pm": 0, "sin": 0, "cos": 0, "log": 0, "ln": 0, "exp": 0, "lim": 0, "max": 0, "min": 0, "left": 0, "right": 0, "varLambda": 0, "varGamma": 0, "varDelta": 0]
    private static let functions: Set<String> = ["sin", "cos", "tan", "log", "ln", "exp", "det", "dim", "ker", "lim", "max", "min", "sup", "inf", "arg", "deg"]

    private static let greek = Set(symbols.values.filter { characters[$0]?.isLetter == true && $0.count > 1 })
    /// Signs typed as they look.
    private static let typed = ["-->": "to", "->": "to", "=>": "Rightarrow", "<->": "leftrightarrow", "<-": "leftarrow", "<=": "leq", ">=": "geq", "<<": "ll", ">>": "gg"]

    /// The character `c` in math; nil if it isn't mathematics.
    private static func math(_ c: Character) -> String? {
        if let n = symbols[c] { return "\\" + n }
        if c == "−" { return "-" }
        if let l = doubled[c] { return "\\mathbb{\(l)}" }
        return script[c].map { "\\mathcal{\($0)}" }
    }
    /// The letter `c` under its mark, in math; nil if it has none that math knows.
    private static func marked(_ c: Character) -> String? {
        let scalars = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard scalars.count == 2, let over = overs[String(scalars[1])] else { return nil }
        return "\\\(over){\(math(Character(scalars[0])) ?? String(scalars[0]))}"
    }
    /// The inside of a formula with its symbols as commands: `Λ_b` is `\Lambda_b`.
    private static func commanded(_ s: String) -> String {
        guard s.contains(where: { !$0.isASCII }) else { return s }
        var out = ""
        for c in s {
            if c.isASCII { out.append(c); continue }
            let special: [Character: String] = ["°": "^\\circ", "–": "\\mbox{--}", "\u{A0}": "\\ ", "\u{2009}": "\\,"]
            if let d = raised[c] ?? lowered[c] {
                // Digits raised one by one are one number.
                let open = raised[c] != nil ? "^{" : "_{", last = out.range(of: open, options: .backwards)
                if out.last == "}", let last, !out[last.upperBound...].contains("{") { out.insert(d, at: out.index(before: out.endIndex)) } else { out += "\(open)\(d)}" }
            } else { TeXAtom.append(special[c] ?? math(c) ?? marked(c) ?? marks[c] ?? String(c), to: &out) }
        }
        return out
    }

    // MARK: Writing it

    private struct Writer {
        let published: Bool
        /// A stretch of text or of math; `isCoded` if the math came as TeX.
        private struct Piece { var tex: String, isMath = false, isCoded = false }
        private var pieces: [Piece] = []
        private(set) var slips: [(kind: Slip, what: String)] = []
        private(set) var isWhole = true

        init(published: Bool) { self.published = published }

        private mutating func add(text: String) {
            if let last = pieces.last, !last.isMath { pieces[pieces.count - 1].tex += text } else if !text.isEmpty { pieces.append(Piece(tex: text)) }
        }
        private mutating func add(math: String, isCoded: Bool = false) { if !math.isEmpty { pieces.append(Piece(tex: math, isMath: true, isCoded: isCoded)) } }
        private mutating func amiss(_ kind: Slip, _ what: String) { slips.append((kind, what)) }

        mutating func read(_ title: String) {
            let s = Array(title)
            var i = 0
            func starts(_ p: String, _ k: Int) -> Bool { s[k...].starts(with: p) }
            func string(_ r: Range<Int>) -> String { String(s[r]) }
            /// The end of the group, or the one character, at `k`.
            func argument(_ k: Int) -> Int {
                var k = k
                while k < s.count, s[k] == " " { k += 1 }
                guard k < s.count else { return k }
                if s[k] == "\\" { return word(k) }
                guard s[k] == "{" else { return k + 1 }
                var depth = 0
                while k < s.count {
                    if s[k] == "\\" { k += 2; continue }
                    if s[k] == "{" { depth += 1 } else if s[k] == "}" { depth -= 1 }
                    k += 1
                    if depth == 0 { break }
                }
                return min(k, s.count)
            }
            /// The end of the command at `k`.
            func word(_ k: Int) -> Int {
                var e = k + 1
                while e < s.count, s[e].isASCII, s[e].isLetter { e += 1 }
                return e == k + 1 ? min(k + 2, s.count) : e
            }
            /// The end of a run of math commands that starts at `k`: `\sqrt{s_{NN}}`, `\Lambda_b^0`.
            func run(_ k: Int) -> Int {
                var e = k
                while e < s.count {
                    if s[e] == "\\" {
                        let w = word(e), name = string((e + 1)..<w)
                        guard let n = Formulas.mathOnly[name] ?? (Formulas.characters[name] != nil ? 0 : nil) else { break }
                        e = w
                        for _ in 0..<n { e = argument(e) }
                    } else if s[e] == "_" || s[e] == "^" { e = argument(e + 1) } else if s[e] == "'", e > k { e += 1 } else { break }
                }
                return e
            }

            while i < s.count {
                let c = s[i]
                switch c {
                case "$":
                    let isDisplay = i + 1 < s.count && s[i + 1] == "$", mark = isDisplay ? "$$" : "$"
                    var e = i + mark.count
                    while e < s.count, !starts(mark, e) {
                        // `\mbox{$…$}` has a formula of its own.
                        guard s[e] == "\\" else { e += 1; continue }
                        let w = word(e)
                        e = ["mbox", "text", "textrm", "hbox"].contains(string((e + 1)..<w)) ? argument(w) : w
                    }
                    guard e < s.count else { add(text: string(i..<s.count)); return }
                    let inside = string((i + mark.count)..<e)
                    if isDisplay { amiss(.display, "$$" + inside + "$$") }
                    let coded = Formulas.commanded(inside)
                    if !published, coded != inside { amiss(.symbol, String(inside.first { Formulas.commanded(String($0)) != String($0) } ?? "$")) }
                    add(math: published || isDisplay ? tidy(coded) : coded, isCoded: true)
                    i = e + mark.count
                case "\\":
                    let w = word(i), name = string((i + 1)..<w)
                    if name == "(" || name == "[", let close = s[w...].indices.first(where: { starts(name == "(" ? "\\)" : "\\]", $0) }) {
                        if name == "[" { amiss(.display, string(i..<(close + 2))) }
                        add(math: string(w..<close).trimmingCharacters(in: .whitespaces))
                        i = close + 2
                    } else if ["ensuremath", "url", "path", "href", "doi"].contains(name) {
                        let e = argument(w)
                        add(text: string(i..<e))
                        i = e
                    } else if case let e = run(i), e > i {
                        amiss(.bare, string(i..<e))
                        add(math: string(i..<e))
                        i = e
                    } else {
                        add(text: string(i..<w))
                        i = w
                    }
                case "{" where starts("{\\cal", i):
                    let e = argument(i), inside = string((i + 5)..<(e - 1)).trimmingCharacters(in: .whitespaces)
                    amiss(.bare, string(i..<e))
                    add(math: "\\mathcal{\(inside)}")
                    i = e
                case "_", "^": i = script(s, at: i)
                case "&", "%", "#":
                    if c == "&", let e = s[i...].prefix(6).firstIndex(of: ";"), let v = (["&lt;": "<", "&gt;": ">"] as [String: Character])[string(i..<(e + 1))] {
                        amiss(.web, string(i..<(e + 1)))
                        i = relation(s, at: i, sign: v, to: e + 1)
                        continue
                    }
                    amiss(.script, String(c))
                    add(text: "\\" + String(c))
                    i += 1
                case "<" where i + 1 < s.count && (s[i + 1].isLetter || s[i + 1] == "/"):
                    if let e = tag(s, at: i) { i = e } else { i = relation(s, at: i) }
                case "<", ">", "|": i = relation(s, at: i)
                case "√":
                    amiss(.symbol, "√")
                    var k = i + 1
                    while k < s.count, s[k].isWhitespace { k += 1 }
                    var e = k
                    if k < s.count, s[k] == "<", let close = s[k...].firstIndex(of: "/"), let end = s[close...].firstIndex(of: ">") { e = end + 1 }     // √<i>s</i>
                    else if k < s.count, s[k] == "(", let close = s[k...].firstIndex(of: ")") { e = close + 1 }
                    else { while e < s.count, s[e].isLetter || s[e].isNumber, e - k < 3 { e += 1 } }
                    var inner = Writer(published: published)
                    inner.read(string(k..<e))
                    add(math: "\\sqrt{" + inner.asMath() + "}")
                    i = e
                case "h" where starts("http://", i) || starts("https://", i):
                    var e = i
                    while e < s.count, !s[e].isWhitespace, s[e] != ",", s[e] != "}" { e += 1 }
                    while e > i, s[e - 1] == "." { e -= 1 }
                    let address = string(i..<e)
                    if address.contains(where: { "_%#&^~".contains($0) }) { amiss(.address, address); add(text: "\\url{\(address)}") } else { add(text: address) }
                    i = e
                default: i = charges(s, at: i) ?? character(s, at: i)
                }
            }
        }

        /// `e+e−` and `OH−`: signs behind the letters of a word that ends in one are charges.
        private mutating func charges(_ s: [Character], at i: Int) -> Int? {
            let isSign = { (c: Character) in c == "+" || c == "−" }
            guard s[i].isLetter, i == 0 || !(s[i - 1].isLetter || s[i - 1].isNumber || isSign(s[i - 1]) || "\\$".contains(s[i - 1])) else { return nil }
            var e = i
            while e < s.count, s[e].isLetter || isSign(s[e]) && !isSign(s[e - 1]) { e += 1 }
            guard isSign(s[e - 1]), published || s[i..<e].contains("−"), e == s.count || !(s[e].isNumber || "$<\\+".contains(s[e])) else { return nil }
            var k = i
            while k < e {
                if isSign(s[k]) { amiss(.symbol, String(s[i..<e])); add(math: s[k] == "+" ? "^{+}" : "^{-}"); k += 1 } else { k = character(s, at: k) }
            }
            return e
        }

        /// A character that is text, or a symbol of mathematics.
        private mutating func character(_ s: [Character], at i: Int) -> Int {
            let c = s[i], scalars = Array(String(c).unicodeScalars)
            // A letter with a mark that no font has as one: `ν̄`.
            if scalars.count == 2, let over = Formulas.overs[String(scalars[1])], let base = Formulas.math(Character(scalars[0])) ?? (published && String(c).precomposedStringWithCanonicalMapping.unicodeScalars.count == 2 ? String(scalars[0]) : nil) {
                amiss(.symbol, String(c))
                add(math: "\\\(over){\(base)}")
                return i + 1
            }
            if c == "°" { amiss(.symbol, "°"); add(math: "^\\circ"); return i + 1 }
            if let m = Formulas.math(c) {
                amiss(.symbol, String(c))
                // A minus takes its number along.
                var e = i + 1
                if c == "−" { while e < s.count, s[e].isNumber || s[e] == "." && e + 1 < s.count && s[e + 1].isNumber { e += 1 } }
                add(math: m + String(s[(i + 1)..<e]))
                return e
            }
            for (table, sign) in [(Formulas.raised, "^"), (Formulas.lowered, "_")] where table[c] != nil {
                var e = i, inside = ""
                while e < s.count, let d = table[s[e]] { inside.append(d); e += 1 }
                amiss(.symbol, String(s[i..<e]))
                add(math: "\(sign){\(inside)}")
                return e
            }
            if published, let m = Formulas.marks[c] { add(text: m) } else { add(text: c.isWhitespace && published ? " " : String(c)) }
            return i + 1
        }

        /// `_` or `^` in text: `T_c` and `10^{-3}` with what stands before it, `MoS_2` after it.
        private mutating func script(_ s: [Character], at i: Int) -> Int {
            var e = i + 1
            guard e < s.count, !s[e].isWhitespace else { amiss(.script, String(s[i])); add(text: s[i] == "_" ? "\\_" : "\\^{}"); return e }
            var sub: String
            if s[e] == "{", let close = s[e...].firstIndex(of: "}") {
                sub = String(s[(e + 1)..<close])
                e = close + 1
            } else {
                let isNumber = s[e].isNumber || (s[e] == "-" || s[e] == "+") && e + 1 < s.count && s[e + 1].isNumber
                e += 1
                while e < s.count, isNumber ? s[e].isNumber : s[e].isLetter { e += 1 }
                sub = String(s[(i + 1)..<e])
            }
            if sub.count > 1, sub.allSatisfy(\.isLetter) { sub = "\\mathrm{\(sub)}" }
            if pieces.last?.isMath == true { amiss(.script, String(s[i..<e])); add(math: "\(s[i]){\(sub)}"); return e }
            let text = pieces.last?.tex ?? "", base = String(text.reversed().prefix { $0.isLetter || $0.isNumber }.reversed())
            if case let greek = "\\" + base, base.count > 1, Formulas.greek.contains(base) {
                amiss(.script, base + String(s[i..<e]))
                pieces[pieces.count - 1].tex.removeLast(base.count)
                add(math: greek + "\(s[i]){\(sub)}")
                return e
            }
            // A longer word with letters below it is a name with a `_`, and so is `Supplement_1`, but not `YBaCuO_7`.
            if s[i] == "_", base.count > 1, base.contains(where: \.isLetter), sub.contains("mathrm") || base.count > 5 && base.dropFirst().allSatisfy(\.isLowercase) { amiss(.script, "_"); add(text: "\\_"); return i + 1 }
            amiss(.script, base + String(s[i..<e]))
            if base.count == 1 || base.allSatisfy(\.isNumber) {
                pieces[pieces.count - 1].tex.removeLast(base.count)
                if pieces.last?.tex.isEmpty == true { pieces.removeLast() }
                add(math: base + "\(s[i]){\(sub)}")
            } else { add(math: "\(s[i]){\(sub)}") }
            return e
        }

        /// `T<0`: a `<` or `>` in text prints as another character in TeX's first fonts. `sign` stands from `i` to `next`.
        private mutating func relation(_ s: [Character], at i: Int, sign: Character? = nil, to next: Int? = nil) -> Int {
            let sign = sign ?? s[i], next = next ?? i + 1
            // An arrow's shaft is text already.
            let shaft = sign == ">" ? String(s[..<i].reversed().prefix { "-=<".contains($0) }.reversed()) : ""
            // The `<` of a tag is no sign.
            let isBeforeTag = next + 1 < s.count && s[next] == "<" && (s[next + 1].isLetter || s[next + 1] == "/")
            for length in isBeforeTag ? [1] : [3, 2, 1] where next + length - 1 <= s.count {
                guard case let all = shaft + String(sign) + String(s[next..<(next + length - 1)]), let name = Formulas.typed[all] else { continue }
                amiss(.typed, all)
                if !shaft.isEmpty { cut(shaft.count) }
                let end = next + length - 1, math = "\\" + name
                // `B -> K pi`, with the particles on either side of it.
                let text = lastText, before = text.range(of: #"(?<![^\s(])(?:\#(Self.particle)\s+)*\#(Self.particle)\s*$"#, options: .regularExpression).map { String(text[$0]) } ?? ""
                let rest = String(s[end...]), after = rest.range(of: #"^\s*\#(Self.particle)(?:\s+\#(Self.particle))*(?![^\s,.;:)])"#, options: .regularExpression).map { String(rest[$0]) } ?? ""
                cut(before.count)
                add(math: [Self.particles(before), math, Self.particles(after)].filter { !$0.isEmpty }.joined(separator: " "))
                return end + after.count
            }
            // `|x|`, whole.
            if sign == "|", let close = s[next...].prefix(12).firstIndex(of: "|"), close > next, !s[next..<close].contains(where: { $0.isWhitespace || $0 == "$" }) {
                var inner = Writer(published: published)
                inner.read(String(s[next..<close]))
                amiss(.relation, "|")
                add(math: "|" + inner.asMath(isItalic: true) + "|")
                return close + 1
            }
            amiss(.relation, String(sign))
            // One letter or a number on either side is its own.
            let text = lastText, operand = #"(?:\p{L}|\d+(?:\.\d+)?)"#, rest = String(s[next...].prefix(24))
            let before = text.range(of: #"(?<![\p{L}\d.])\#(operand)\s?$"#, options: .regularExpression).map { String(text[$0]) }, isInMath = pieces.last?.isMath == true
            guard sign != "|", isInMath || before != nil, let after = rest.range(of: #"^\s?\#(operand)(?![\p{L}\d])"#, options: .regularExpression).map({ String(rest[$0]) }) else { add(math: String(sign)); return next }
            cut(before?.count ?? 0)
            add(math: (before ?? "") + String(sign) + after)
            return next + after.count
        }

        private var lastText: String { pieces.last.flatMap { $0.isMath ? nil : $0.tex } ?? "" }
        /// Takes the last `n` characters of the text back.
        private mutating func cut(_ n: Int) {
            guard n > 0 else { return }
            pieces[pieces.count - 1].tex.removeLast(n)
            if pieces.last?.tex.isEmpty == true { pieces.removeLast() }
        }

        /// A particle as it is typed: `B`, `K+`, `pi0`, `nu`.
        private static let particle = "(?:" + (["[A-Zpneqbcsdutg]"] + greek.sorted { $0.count > $1.count }).joined(separator: "|") + ")(?:[*'0+-]{0,2})"
        /// Those in `s` as a formula.
        private static func particles(_ s: String) -> String {
            s.split(separator: " ").map { p in
                let name = String(p.prefix { $0.isLetter }), marks = p.dropFirst(name.count)
                return (greek.contains(name) ? "\\" + name : name) + (marks.isEmpty ? "" : "^{\(marks)}")
            }.joined(separator: " ")
        }

        /// The element that starts at `i`, or a stray tag; its end, or nil if it is none.
        private mutating func tag(_ s: [Character], at i: Int) -> Int? {
            guard let close = s[i...].prefix(400).firstIndex(of: ">") else { return nil }
            let inside = String(s[(i + 1)..<close]), name = inside.prefix { !$0.isWhitespace }.replacingOccurrences(of: #"^/|/$"#, with: "", options: .regularExpression)
            guard name.range(of: #"^[A-Za-z][\w:-]*$"#, options: .regularExpression) != nil else { return nil }
            let kind = name.lowercased().split(separator: ":").last.map(String.init) ?? ""
            let known: Set<String> = ["math", "i", "em", "italic", "b", "strong", "bold", "sub", "sup", "inf", "scp", "sc", "span", "p", "br", "u", "tt", "title", "inline-formula", "tex-math", "alternatives", "small", "font", "roman", "monospace", "underline", "overline"]
            guard known.contains(kind) || name.contains(":") else { return nil }
            amiss(.web, String(s[i...close]))
            guard !inside.hasPrefix("/"), !inside.hasSuffix("/") else { return close + 1 }
            let end = Array("</\(name)>")
            guard let stop = s[close...].indices.first(where: { s[$0] == "<" && s[$0...].starts(with: end) }) else { return close + 1 }
            let next = stop + end.count, content = String(s[(close + 1)..<stop])
            if kind == "math" {
                if let tex = MathML.tex(String(s[i..<next])) { add(math: tex) } else { isWhole = false; add(text: content.replacingOccurrences(of: "<[^<>]*>", with: "", options: .regularExpression)) }
                return next
            }
            var inner = Writer(published: published)
            inner.read(content)
            isWhole = isWhole && inner.isWhole
            let plain = content.trimmingCharacters(in: .whitespaces)
            // One letter, or a few with a symbol, is a variable; a word is emphasis.
            let isVariable = plain.count == 1 && plain.first!.isLetter || inner.pieces.contains(where: \.isMath)
            switch kind {
            case "i", "em", "italic":
                if isVariable { add(text: leading(content)); add(math: inner.asMath(isItalic: true)); add(text: trailing(content)) } else if plain.contains(where: \.isLetter) { add(text: "\\emph{" + inner.text() + "}") } else { add(text: inner.text()) }
            case "b", "strong", "bold":
                if isVariable, plain.count == 1, plain.first!.isASCII { add(math: "\\mathbf{\(plain)}") } else {        // a title in bold says nothing
                    if let c = pieces.last?.tex.last, c.isLetter || c == ".", plain.first?.isNumber == true { add(text: " ") }
                    pieces += inner.pieces
                }
            case "sub", "inf", "sup":
                if !plain.isEmpty { add(math: (kind == "sup" ? "^" : "_") + "{" + inner.asMath() + "}") }
            default: pieces += inner.pieces
            }
            return next
        }
        private func leading(_ s: String) -> String { s.first?.isWhitespace == true ? " " : "" }
        private func trailing(_ s: String) -> String { s.last?.isWhitespace == true ? " " : "" }

        /// All of it as math; words upright, unless `isItalic`.
        func asMath(isItalic: Bool = false) -> String {
            var out = ""
            for p in pieces {
                if p.isMath { TeXAtom.append(p.tex, to: &out); continue }
                let t = p.tex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "--", with: "-")
                if isItalic { TeXAtom.append(Formulas.commanded(t), to: &out); continue }
                // `x` and `2-x` are variables, `eff` a word.
                let isVariable = t.range(of: #"^[\dxyzn.,+\-/=()]+$"#, options: .regularExpression) != nil
                TeXAtom.append(isVariable || !t.contains(where: \.isLetter) ? t : t.contains(" ") ? "\\textrm{\(t)}" : "\\mathrm{\(t)}", to: &out)
            }
            return out
        }

        /// TeX as Springer sends it, without the commands of its own fonts.
        private func tidy(_ s: String) -> String {
            var s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            for (p, new) in [(#"\\(?:hbox|mbox|text)\s*\{\s*([A-Za-z0-9]+)\s*\}"#, "\\\\mathrm{$1}"), (#"\\var(Lambda|Gamma|Delta|Sigma|Omega|Phi|Psi|Pi|Xi|Theta|Upsilon)(?![A-Za-z])"#, "\\\\$1"), (#"\\(mathbb|mathcal|mathrm|mathbf|sqrt|bar|hat|tilde|overline|mathfrak)\s+\{"#, "\\\\$1{"),
                             (#"\\up(?=(?:alpha|beta|gamma|delta|epsilon|eta|theta|lambda|mu|nu|xi|pi|rho|sigma|tau|phi|chi|psi|omega)(?![A-Za-z]))"#, "\\\\"), (#"\\(?:varvec|bm)(?![A-Za-z])"#, "\\\\boldsymbol"), (#"\\(?:mathscr|cal)(?=\s*\{)"#, "\\\\mathcal"), (#"\\(?:boldmath|displaystyle|textstyle)\s*"#, ""), ("&lt;", "<"), ("&gt;", ">"), (#"^\{([^{}]*)\}$"#, "$1"), (#"\{\\(setminus|times|otimes|rightarrow|to|pm)\s*\}"#, "\\\\$1 "), (#"\s+"#, " ")] { s = s.replacingOccurrences(of: p, with: new, options: .regularExpression) }
            return s.trimmingCharacters(in: .whitespaces)
        }

        /// `$\Lambda$ Λ CDM`: the formula once more, in characters, on either side of it. Of two formulas alike the TeX one stays.
        mutating func dropEchoes() {
            // A root, a fraction and a mark over a letter are lost in the characters.
            let read = { (p: Piece) in Glyph.read(p.isMath ? "$\(p.tex)$" : p.tex).map(\.key).filter { !"√/¯ˆ˜⃗".contains($0) } }
            var k = 0
            while k < pieces.count {
                defer { k += 1 }
                guard pieces[k].isCoded, case let own = read(pieces[k]), !own.isEmpty else { continue }
                if dropEcho(of: own, at: k, forward: true, read) { continue }
                let count = pieces.count
                if dropEcho(of: own, at: k, forward: false, read) { k += pieces.count - count }
            }
        }

        /// Takes out the characters `own` that follow (or stand before) the formula at `k`.
        private mutating func dropEcho(of own: [String], at k: Int, forward: Bool, _ read: (Piece) -> [String]) -> Bool {
            let step = forward ? 1 : -1, bracket = brackets(of: pieces[k].tex, atEnd: forward)
            // The pieces that say the same, all together.
            var j = k + step, said: [String] = []
            while pieces.indices.contains(j), !pieces[j].isCoded, case let next = read(pieces[j]), said.count < own.count, said.count + next.count < own.count + (pieces[j].isMath ? 1 : 0) {
                said = forward ? said + next : next + said
                j += step
            }
            let left = own.count - said.count, isText = pieces.indices.contains(j) && !pieces[j].isMath
            if left > 0 || isText {
                // The rest is the start (or end) of a longer text, with the bracket that closes it.
                guard isText, case let text = pieces[j].tex as NSString, case let glyphs = Glyph.read(pieces[j].tex), glyphs.count >= left else { return false }
                let part = forward ? glyphs.prefix(left) : glyphs.suffix(left), keys = part.map(\.key)
                guard (forward ? said + keys : keys + said) == own else { return false }
                var cut = forward ? part.last.map { NSMaxRange($0.range) } ?? 0 : part.first?.range.location ?? text.length
                let r = text.range(of: bracket, options: .regularExpression, range: forward ? NSRange(location: cut, length: text.length - cut) : NSRange(location: 0, length: cut))
                if r.location != NSNotFound { cut = forward ? NSMaxRange(r) : r.location }
                let rest = forward ? text.substring(from: cut) : text.substring(to: cut), isInWord = (forward ? rest.first : rest.last)?.isLetter == true
                // One plain letter may well be the word's own.
                if left > 0, own.count == 1, isInWord { return false }
                pieces[j].tex = forward && isInWord ? " " + rest : rest
            } else if said != own { return false }
            pieces.removeSubrange(forward ? (k + 1)..<j : (j + 1)..<k)
            return true
        }

        /// A pattern for the brackets and the sign that `tex` ends or starts with, as they are in characters.
        private func brackets(of tex: String, atEnd: Bool) -> String {
            let edge = atEnd ? #"(?:(?:\\\}|\\(?:right|big|Big)|[-)\]|])[}\s]*)+$"# : #"^(?:[{\s]|\\[A-Za-z]+\{|\\(?:left|big|Big)|\\\{|[(\[|])+"#
            guard let r = tex.range(of: edge, options: .regularExpression) else { return atEnd ? #"^(?!)"# : #"(?!)$"# }
            let each = tex[r].replacingOccurrences(of: #"\\[A-Za-z]+\{?|(?<!\\)[{}]|\\|\s"#, with: "", options: .regularExpression).map { "(?:\\s*\\\\?\\\($0))?" }.joined()
            return atEnd ? "^" + each : each + #"\s*$"#
        }

        /// The spaces publishers lose beside a formula, or put where none belong.
        mutating func space() {
            let isScript = { (t: String) in t.hasPrefix("_") || t.hasPrefix("^") || t.range(of: #"^\{\}([_^]\{[^{}]*\})+$"#, options: .regularExpression) != nil }
            for k in pieces.indices {
                let isMath = pieces[k].isMath
                guard isMath || pieces[k].tex.hasPrefix("\\emph{") else { continue }
                let script = isMath && isScript(pieces[k].tex)
                if script, pieces[k].tex.hasPrefix("{}") { pieces[k].tex.removeFirst(2) }
                if k > 0, !pieces[k - 1].isMath {
                    let t = pieces[k - 1].tex
                    if script { pieces[k - 1].tex = t.replacingOccurrences(of: #"(?<=[\p{L})\]])\s+$"#, with: "", options: .regularExpression) }
                    else if t.range(of: #"(\p{Ll}{3}|(^|\s)(A|a|in|of|by|to|on|at|is|or|as))$"#, options: .regularExpression) != nil { pieces[k - 1].tex += " " }
                    else { pieces[k - 1].tex = t.replacingOccurrences(of: #"(?<=\p{L}-)\s+$"#, with: "", options: .regularExpression) }
                }
                if k + 1 < pieces.count, !pieces[k + 1].isMath {
                    let t = pieces[k + 1].tex
                    if t.range(of: script ? #"^(?!(?:th|nd|rd|st)\b)\p{Ll}{2}"# : #"^(?!(?:th|nd|rd|st)\b)(\p{Ll}{2}|\p{Lu}\p{Ll}{2})"#, options: .regularExpression) != nil { pieces[k + 1].tex = " " + t }
                    else { pieces[k + 1].tex = t.replacingOccurrences(of: #"^\s+(?=-\p{L})"#, with: "", options: .regularExpression) }
                }
            }
            for k in pieces.indices where !pieces[k].isMath {
                pieces[k].tex = pieces[k].tex.replacingOccurrences(of: #"\s+(?=[,;:)\]])"#, with: "", options: .regularExpression).replacingOccurrences(of: #"(?<=[(\[])\s+"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(\\emph\{[^{}]*\})(?=\p{Ll}{2})"#, with: "$1 ", options: .regularExpression)
            }
        }

        func text() -> String {
            var out = "", math = ""
            for p in pieces.filter({ !$0.tex.isEmpty }) + [Piece(tex: "")] {
                if p.isMath { TeXAtom.append(p.tex, to: &math); continue }
                if !math.isEmpty { out += "$" + math.trimmingCharacters(in: .whitespaces) + "$"; math = "" }
                TeXAtom.append(p.tex, to: &out)
            }
            return published ? out.split(whereSeparator: \.isWhitespace).joined(separator: " ") : out
        }
    }

    /// A title with braces around the formulas that BibTeX's styles would put in small letters.
    static func shielded(_ tex: String) -> String {
        let ns = tex as NSString, out = NSMutableString(string: tex)
        var depth = 0, i = 0, spans: [NSRange] = []
        while i < ns.length {
            switch ns.character(at: i) {
            case TeXChar.backslash: i += 1
            case TeXChar.openBrace: depth += 1
            case TeXChar.closeBrace: depth -= 1
            case TeXChar.dollar:
                var e = i + 1
                while e < ns.length, ns.character(at: e) != TeXChar.dollar { e += ns.character(at: e) == TeXChar.backslash ? 2 : 1 }
                let r = NSRange(location: i, length: min(e + 1, ns.length) - i)
                if depth == 0, ns.substring(with: r).contains(where: \.isUppercase) { spans.append(r) }
                i = e
            default: break
            }
            i += 1
        }
        for r in spans.reversed() { out.replaceCharacters(in: r, with: "{" + ns.substring(with: r) + "}") }
        return out as String
    }

    /// What `c` is in TeX, if it is a symbol or punctuation that fonts may lack.
    static func written(_ c: Character) -> String? { math(c).map { "$\($0)$" } ?? marks[c] }

    /// The part of `new` that `old` has otherwise, with its formulas whole, to show the change by.
    static func change(from old: String, to new: String) -> String {
        let a = Array(old), b = Array(new)
        let head = zip(a, b).prefix { $0 == $1 }.count, tail = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count) - head)
        var from = head, to = b.count - tail
        while from > 0, !b[from - 1].isWhitespace || b[..<from].filter({ $0 == "$" }).count % 2 == 1 { from -= 1 }
        while to < b.count, !b[to].isWhitespace || b[to...].filter({ $0 == "$" }).count % 2 == 1 { to += 1 }
        let shown = String(b[from..<to])
        return shown.count > 60 ? String(shown.prefix(58)) + "…" : shown
    }

    // MARK: Two ways to write it

    /// `yours` with those formulas put right that print otherwise than in `theirs`, where the words are
    /// the same: the same title if there are none, nil if the words differ.
    static func matched(_ yours: String, to theirs: String) -> String? {
        let read = { (t: String) in Glyph.read(t).filter { $0.key != "′" } }, a = read(yours), b = read(theirs)
        guard a.count == b.count, zip(a, b).allSatisfy({ $0.key == $1.key }) else { return nil }
        let source = yours as NSString, formula = theirs as NSString
        var edits: [(NSRange, String)] = [], k = 0
        while k < b.count {
            guard let whole = b[k].formula else { k += 1; continue }
            var e = k
            while e < b.count, b[e].formula == whole { e += 1 }
            defer { k = e }
            guard (k..<e).contains(where: { !a[$0].prints(like: b[$0]) }) else { continue }
            // What stands for it in yours, whole formulas and groups only.
            var from = a[k].place.location, to = NSMaxRange(a[e - 1].place)
            for g in a[k..<e] { from = min(from, g.place.location); to = max(to, NSMaxRange(g.place)) }
            let open = { (r: Range<Int>) in source.substring(with: NSRange(r)).reduce(0) { $0 + ($1 == "{" ? 1 : $1 == "}" ? -1 : 0) } }
            while open(from..<to) < 0, from > 0 { from -= 1 }
            while open(from..<to) > 0, to < source.length { to += 1 }
            guard read(source.substring(with: NSRange(from..<to))).count == e - k else { return theirs }
            edits.append((NSRange(from..<to), formula.substring(with: whole)))
        }
        let new = NSMutableString(string: yours)
        for (r, s) in edits.sorted(by: { $0.0.location > $1.0.location }) { new.replaceCharacters(in: r, with: s) }
        return new as String
    }

    /// One character that a title prints, and how.
    struct Glyph {
        /// The character, for comparing: in small letters, without accents or a font's shape.
        let key: String
        let isCapital: Bool, isItalic: Bool
        /// Above (1) or below (-1) the line.
        let level: Int
        let range: NSRange
        /// The formula it is in.
        let formula: NSRange?
        /// It can only be right in math: raised, lowered, slanted or a symbol.
        var place: NSRange { formula ?? range }

        func prints(like other: Glyph) -> Bool { level == other.level && (isCapital == other.isCapital || formula == nil) && (formula != nil || isItalic == other.isItalic && (key.first!.isASCII || other.formula == nil)) }

        /// What `tex` prints, but for spaces and punctuation.
        static func read(_ tex: String) -> [Glyph] {
            let source = tex as NSString
            var out: [Glyph] = []
            func add(_ c: Character, _ range: NSRange, _ level: Int, _ italic: Bool, _ formula: NSRange?) {
                var t = String(c).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
                t = ["ø": "o", "Ø": "O", "ł": "l", "Ł": "L", "ß": "ss", "æ": "ae", "Æ": "AE", "φ": "ϕ", "ε": "ϵ", "ɛ": "ϵ", "ϒ": "Υ", "⩽": "≤", "⩾": "≥", "ħ": "ℏ", "∙": "·", "⋅": "·", "∣": "|", "µ": "μ", "∆": "Δ"][t] ?? doubled[c] ?? script[c] ?? t
                for d in t where d.isLetter || d.isNumber || symbols[d] != nil && d != "·" || "=<>+/*√|".contains(d) {
                    out.append(Glyph(key: d.isASCII ? d.lowercased() : String(d), isCapital: d.isUppercase, isItalic: italic && d.isASCII && d.isLetter, level: level, range: range, formula: formula))
                }
            }
            func walk(_ list: [TeXAtom], _ level: Int, _ italic: Bool, _ formula: NSRange?) {
                var level = level, i = 0, now = level, shape = italic, formula = formula
                /// The next atom alone is raised, lowered or in another font.
                var once = false
                while i < list.count {
                    let a = list[i]
                    i += 1
                    defer { if once { once = false } else { (now, shape) = (level, italic || formula != nil) } }
                    switch a.kind {
                    case .group(let children): walk(children, now, shape, formula)
                    case .command(let n):
                        if n == "(" || n == ")" { continue }
                        if n == "ensuremath" { continue }
                        if n == "skew" { i += 1; continue }
                        if ["mathrm", "textrm", "text", "mbox", "hbox", "rm", "operatorname", "mathbf", "textbf", "mathbb", "mathcal", "mathsf", "mathfrak", "mathscr"].contains(n) { shape = false; once = true; continue }
                        if n == "emph" || n == "textit" || n == "it" { shape = true; once = true; continue }
                        if ["bm", "boldsymbol"].contains(n) { once = true; continue }
                        if n == "textsubscript" { (now, once) = (-1, true); continue }
                        if n == "textsuperscript" { (now, once) = (1, true); continue }
                        if n == "sqrt" { add("√", a.range, now, false, formula); once = true; continue }
                        if n == "frac" || n == "tfrac", i + 1 < list.count { walk([list[i]], now, shape, formula); add("/", list[i].range, now, false, formula); continue }
                        if let c = characters[n] { add(c, a.range, now, false, formula) }
                        else if let c = ["ss": "ß", "o": "ø", "O": "Ø", "l": "ł", "L": "Ł", "ae": "æ", "AE": "Æ", "i": "i", "j": "j", "aa": "a", "AA": "A"][n] as String? { add(c.first!, a.range, now, false, formula) }
                        else if functions.contains(n) { for c in n { add(c, a.range, now, false, formula) } }
                        else if n.first!.isLetter, let accent = ["bar": "¯", "overline": "¯", "hat": "ˆ", "widehat": "ˆ", "tilde": "˜", "widetilde": "˜", "vec": "⃗"][n] {
                            out.append(Glyph(key: accent, isCapital: false, isItalic: false, level: now, range: a.range, formula: formula))
                        }
                    case .char(TeXChar.dollar):
                        if formula == nil {
                            let end = list[i...].first { $0.kind == .char(TeXChar.dollar) }.map { NSMaxRange($0.range) } ?? source.length
                            formula = NSRange(location: a.range.location, length: end - a.range.location)
                        } else { formula = nil; level = 0 }
                    case .char(94) where a.math: now = level + 1; once = true
                    case .char(95) where a.math: now = level - 1; once = true
                    case .char:
                        let r = source.rangeOfComposedCharacterSequence(at: a.range.location)
                        if r.location == a.range.location { add(source.substring(with: r).first!, r, now, shape, formula) }
                    case .opaque: break
                    }
                }
            }
            walk(TeXAtom.read(tex), 0, false, nil)
            return out
        }
    }

    // MARK: MathML

    private enum MathML {
        /// The formula in a `math` element, as TeX without its `$`; nil if it has something TeX can't be given simply.
        static func tex(_ xml: String) -> String? {
            var s = xml
            for (p, new) in [(#"(</?)[A-Za-z]+:"#, "$1"), (#"\sxmlns(:\w+)?="[^"]*""#, ""), (#"&(?!(?:lt|gt|amp|quot|apos|#\w+);)"#, "&amp;")] { s = s.replacingOccurrences(of: p, with: new, options: .regularExpression) }
            guard let root = try? XMLDocument(xmlString: s, options: .nodeLoadExternalEntitiesNever).rootElement() else { return nil }
            return write(root).map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\\mathrm\{(\w+)\}\\mathrm\{(\w+)\}"#, with: "\\\\mathrm{$1$2}", options: .regularExpression).replacingOccurrences(of: #"(?:\\ ){2,}"#, with: "\\\\ ", options: .regularExpression) }
        }

        private static func write(_ list: [XMLElement]) -> String? {
            var out = ""
            for e in list { guard let t = write(e) else { return nil }; TeXAtom.append(t, to: &out) }
            return out
        }

        /// What a script stands on, or an argument: in braces if it is more than one thing.
        private static func base(_ t: String) -> String { t.count == 1 || t.range(of: #"^\\[A-Za-z]+(\{[^{}]*\})?$"#, options: .regularExpression) != nil ? t : "{\(t)}" }

        private static func write(_ e: XMLElement) -> String? {
            let children = (e.children ?? []).compactMap { $0 as? XMLElement }, name = e.name ?? ""
            let text = (e.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines), style = e.attribute(forName: "mathvariant")?.stringValue
            func part(_ i: Int) -> String? { children.indices.contains(i) ? write(children[i]) : nil }
            switch name {
            case "math", "mrow", "mstyle", "mpadded", "merror", "mphantom": return write(children)
            case "semantics": return part(0)
            case "none", "annotation", "annotation-xml", "maligngroup", "malignmark", "mprescripts": return ""
            case "mspace": return e.attribute(forName: "width")?.stringValue?.hasPrefix("-") == true ? "" : "\\,"
            case "mi", "mn", "mtext", "ms":
                let raw = e.stringValue ?? "", isApart = name == "mtext" && raw.first?.isWhitespace == true && !raw.contains("\n")
                return (isApart ? "\\ " : "") + letters(text, name, style)
            case "mo":
                if text.count == 1, let c = text.first, "\u{2061}\u{2062}\u{2063}\u{2064}\u{FEFF}\u{200B}".contains(c) { return "" }
                return ["{": "\\{", "}": "\\}", "%": "\\%", "&": "\\&", "#": "\\#", "–": "-", "‐": "-", "‒": "-", "…": "\\ldots", "·": "\\cdot", "": ""][text] ?? (functions.contains(text) ? "\\" + text : letters(text, name, style ?? "normal"))
            case "msup", "msub", "msubsup":
                guard let b = part(0), let first = part(1) else { return nil }
                let head = b.isEmpty ? "{}" : base(b)
                if name == "msubsup" { return part(2).map { "\(head)_{\(first)}^{\($0)}" } }
                return head + (name == "msup" ? (first == "\\prime" ? "'" : "^{\(first)}") : "_{\(first)}")
            case "mfrac": return part(0).flatMap { a in part(1).map { "\\frac{\(a)}{\($0)}" } }
            case "msqrt": return write(children).map { "\\sqrt{\($0)}" }
            case "mroot": return part(0).flatMap { a in part(1).map { "\\sqrt[\($0)]{\(a)}" } }
            case "mfenced":
                let inside = children.compactMap(write)
                guard inside.count == children.count else { return nil }
                return (e.attribute(forName: "open")?.stringValue ?? "(") + inside.joined(separator: ",") + (e.attribute(forName: "close")?.stringValue ?? ")")
            case "mover":
                guard let b = part(0), let over = part(1) else { return nil }
                if let accent = overs[(children[1].stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)] { return "\\\(accent == "bar" && b.count > 1 && !b.hasPrefix("\\") ? "overline" : accent){\(b)}" }
                return "\\stackrel{\(over)}{\(b)}"
            case "munder": return part(0).flatMap { b in part(1).map { "\\mathop{\(b)}\\limits_{\($0)}" } }
            case "munderover": return part(0).flatMap { b in part(1).flatMap { u in part(2).map { "\\mathop{\(b)}\\limits_{\(u)}^{\($0)}" } } }
            case "mmultiscripts":
                // Base, pairs below and above it, then `mprescripts` and the pairs before it.
                guard let b = part(0) else { return nil }
                let split = children.firstIndex { $0.name?.hasSuffix("mprescripts") == true } ?? children.count
                func scripts(_ r: Range<Int>) -> String? {
                    var out = ""
                    for i in stride(from: r.lowerBound, to: r.upperBound, by: 2) {
                        guard let low = part(i), let high = i + 1 < r.upperBound ? part(i + 1) : "" else { return nil }
                        out += (low.isEmpty ? "" : "_{\(low)}") + (high.isEmpty ? "" : "^{\(high)}")
                    }
                    return out
                }
                guard let after = scripts(1..<split), let before = split < children.count ? scripts((split + 1)..<children.count) : "" else { return nil }
                return (before.isEmpty ? "" : "{}" + before) + (after.isEmpty ? b : base(b)) + after
            default: return nil
            }
        }

        /// The characters of an identifier, a number or a word, in their font.
        private static func letters(_ text: String, _ name: String, _ style: String?) -> String {
            var out = "", isWord = true
            for c in text {
                if c.isWhitespace { out += name == "mtext" ? " " : ""; continue }
                if String(c).unicodeScalars.count == 2, let m = Formulas.marked(c) { TeXAtom.append(m, to: &out); isWord = false; continue }
                if let m = Formulas.math(c) { TeXAtom.append(m, to: &out); isWord = false; continue }
                if "%&#_{}$".contains(c) { out += "\\" + String(c); continue }
                TeXAtom.append(c == "–" ? "\\mbox{--}" : marks[c] ?? (c == "°" ? "^\\circ" : String(c)), to: &out)
                isWord = isWord && c.isLetter
            }
            guard out.contains(where: \.isLetter), !out.isEmpty else { return out.trimmingCharacters(in: .whitespaces).isEmpty ? (out.isEmpty ? "" : "\\ ") : out }
            if name == "mi", functions.contains(text) { return "\\" + text }
            let font: String?
            switch style {
            case "bold", "bold-italic", "bold-sans-serif": font = isWord || out.allSatisfy(\.isASCII) && !out.hasPrefix("\\") ? "mathbf" : "boldsymbol"
            case "double-struck": font = "mathbb"
            case "script", "bold-script": font = "mathcal"
            case "fraktur", "bold-fraktur": font = "mathfrak"
            case "sans-serif", "sans-serif-italic", "sans-serif-bold-italic": font = "mathsf"
            case "italic": font = nil
            default: font = style == nil && name == "mi" && text.count == 1 || !isWord && out.hasPrefix("\\") ? nil : name == "mo" && !isWord ? nil : "mathrm"
            }
            if font == "mathrm", text.contains(" ") { return "\\textrm{\(out)}" }
            return font.map { "\\\($0){\(out)}" } ?? out
        }
    }
}

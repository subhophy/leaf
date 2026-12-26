import CoreGraphics
import Foundation

/// Which source line produced each glyph on a PDF page, found by aligning the page's text with
/// the source.
///
/// SyncTeX is coarse wherever TeX reads a body as a macro argument before typesetting it
/// (beamer frames, amsmath displays): every glyph there is credited to the `\end{…}` line.
/// But two orders survive intact:
///   • the PDF content stream draws glyphs in the order TeX shipped them out, which follows the
///     source (rows of an align top to bottom, numerator before denominator, tikz nodes in order);
///   • the source lines, rendered to the glyphs they print (`\alpha` → α, `\frac{a}{b}` → ab).
/// So we align the two strings P (page glyphs, stream order) and S (rendered lines, source
/// order) by a longest-common-subsequence with a bonus for contiguous runs:
///     M(i,j) = [Pᵢ = Sⱼ] · max(D(i−1,j−1) + 2, M(i−1,j−1) + 3)
///     D(i,j) = max(D(i−1,j), D(i,j−1), M(i,j)),
/// and each matched glyph inherits the line of the source character it matched. Repeated
/// material (identical align rows, a "3" in every denominator) is placed correctly because a
/// source character can be used only once and the alignment is monotone. Glyphs printed out of
/// order (footnotes, floats) are rescued by best similarity; glyphs unmatched, or matched only
/// here and there (theorem numbers, "Figure 1:", list labels), take the line of their neighbours.
enum LayoutAlign {

    // MARK: Source rendering

    struct SourceLine { let line: Int; let scalars: [UInt32] }

    /// A macro's body and how many arguments it takes, the first with a value of its own if left out.
    struct Macro {
        var arguments = 0
        var first: String?
        var body: String
    }

    struct RenderContext {
        /// The document's own macros, and the two of the bra-ket packages.
        var macros: [String: Macro] = ["ket": Macro(arguments: 1, body: #"|#1\rangle"#),
                                       "bra": Macro(arguments: 1, body: #"\langle#1|"#)]
        var theorems: [String: String] = LayoutAlign.defaultTheorems
    }

    static let defaultTheorems: [String: String] = [
        "theorem": "Theorem", "lemma": "Lemma", "definition": "Definition", "corollary": "Corollary",
        "example": "Example", "examples": "Examples", "fact": "Fact", "proof": "Proof",
        "proposition": "Proposition", "conjecture": "Conjecture", "remark": "Remark", "abstract": "Abstract",
    ]

    /// Environments whose braced arguments are printed titles.
    static let titledEnvironments: Set<String> = ["frame", "block", "alertblock", "exampleblock"]

    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ",
        "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν",
        "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ",
        "upsilon": "υ", "phi": "ϕ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ",
        "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "otimes": "⊗", "oplus": "⊕", "cdot": "·", "circ": "◦", "ast": "*", "pm": "±", "mp": "∓",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠", "approx": "≈", "sim": "∼",
        "simeq": "≃", "cong": "∼=", "equiv": "≡", "propto": "∝", "to": "→", "rightarrow": "→", "leftarrow": "←",
        "Rightarrow": "⇒", "Leftrightarrow": "⇔", "longrightarrow": "-→", "mapsto": "↦", "in": "∈", "notin": "∉",
        "subset": "⊂", "subseteq": "⊆", "supset": "⊃", "cup": "∪", "cap": "∩", "sqcup": "⊔", "setminus": "\\",
        "emptyset": "∅", "varnothing": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "wedge": "∧", "vee": "∨",
        "ni": "∋", "implies": "=⇒", "iff": "⇐⇒", "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮",
        "partial": "∂", "nabla": "∇", "infty": "∞", "hbar": "ℏ", "ell": "ℓ", "dagger": "†", "star": "⋆",
        "prime": "′", "langle": "⟨", "rangle": "⟩", "lvert": "|", "rvert": "|", "mid": "|", "vert": "|",
        "Vert": "‖", "|": "‖", "ldots": "...", "cdots": "···", "dots": "...", "sqrt": "√",
        "{": "{", "}": "}", "%": "%", "&": "&", "_": "_", "#": "#", "$": "$",
        "ker": "ker", "det": "det", "dim": "dim", "sin": "sin", "cos": "cos", "tan": "tan", "exp": "exp",
        "log": "log", "ln": "ln", "lim": "lim", "max": "max", "min": "min", "sup": "sup", "inf": "inf",
        "tr": "tr", "Tr": "Tr", "Re": "Re", "Im": "Im", "deg": "deg", "arg": "arg",
        "spadesuit": "♠", "heartsuit": "♡", "diamondsuit": "♢", "clubsuit": "♣",
        "LaTeX": "LaTeX", "TeX": "TeX", "S": "§", "P": "¶", "ss": "ß", "o": "ø", "O": "Ø", "ae": "æ", "AE": "Æ",
        "l": "ł", "L": "Ł",
        "tableofcontents": "Contents", "listoffigures": "ListofFigures", "listoftables": "ListofTables",
    ]

    /// Sizing commands for delimiters: the following `[` is a printed bracket, not an argument.
    static let delimiters: Set<String> = ["left", "right", "middle", "big", "Big", "bigg", "Bigg", "bigl", "bigr",
                                          "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr"]

    /// TikZ's path commands: of what follows, up to the `;`, only the text in braces prints.
    static let paths: Set<String> = ["node", "draw", "path", "fill", "filldraw", "shade", "shadedraw", "clip", "coordinate"]

    /// Commands whose first k braced arguments print nothing.
    static let swallow: [String: Int] = [
        "label": 1, "ref": 1, "eqref": 1, "cite": 1, "citep": 1, "citet": 1, "nocite": 1, "vspace": 1, "hspace": 1,
        "includegraphics": 1, "color": 1, "textcolor": 1, "colorbox": 1, "fcolorbox": 2, "setbeamercolor": 2,
        "setbeamertemplate": 1, "setbeamerfont": 2, "setlength": 2, "setcounter": 2, "addtocounter": 2,
        "rotatebox": 1, "scalebox": 1, "resizebox": 2, "biblink": 1, "hyperlink": 1, "hypertarget": 1, "href": 1,
        "bibliography": 1, "nobibliography": 1, "bibliographystyle": 1, "usepackage": 1, "graphicspath": 1,
        "usetheme": 1, "usecolortheme": 1, "input": 1, "include": 1, "documentclass": 1, "newcommand": 2,
        "renewcommand": 2, "DeclareMathOperator": 2, "newtheorem": 2, "bibentry": 1, "pgfmathsetmacro": 2,
        "usetikzlibrary": 1, "tikzset": 1, "hypersetup": 1, "phantom": 1, "hphantom": 1, "vphantom": 1, "end": 1,
        "renewenvironment": 3, "newenvironment": 3, "multicolumn": 2, "cline": 1,
    ]

    /// What TeX prints around the number it supplies for a reference.
    static let brackets = ["cite": "[]", "citep": "[]", "eqref": "()"]

    /// The line up to its comment (an unescaped %), by a plain scan: it runs on every line of
    /// the file, where a pattern compiled per line took seconds.
    static func stripComment(_ line: String) -> String {
        guard line.utf8.contains(UInt8(TeXChar.percent)) else { return line }
        let u = Array(line.utf16)
        var i = 0
        while i < u.count {
            if u[i] == TeXChar.backslash { i += 2; continue }
            if u[i] == TeXChar.percent { return String(decoding: u[..<i], as: UTF16.self) }
            i += 1
        }
        return line
    }

    /// Macros and theorem names declared in `text`.
    static func context(for text: String) -> RenderContext {
        let t = TeXChar.uncommented(text)
        var ctx = RenderContext()
        func each(_ pattern: String, _ body: ([String]) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                body((1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
            }
        }
        let u = Array(t.utf16)
        /// The macros `pattern` finds, up to the `{` of their body: name, arguments, first's value.
        func macros(_ pattern: String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = t as NSString
            for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                func group(_ k: Int) -> String? { k >= m.numberOfRanges || m.range(at: k).location == NSNotFound ? nil : ns.substring(with: m.range(at: k)) }
                let start = NSMaxRange(m.range)
                var end = start, level = 1
                while end < u.count {
                    if u[end] == TeXChar.backslash { end += 2; continue }
                    if u[end] == TeXChar.openBrace { level += 1 } else if u[end] == TeXChar.closeBrace { level -= 1 }
                    if level == 0 { break }
                    end += 1
                }
                guard level == 0, let name = group(1) else { continue }
                // "[2]", or "#1#2" after \def
                let count = group(2).map { Int($0) ?? $0.filter { $0 == "#" }.count } ?? 0
                ctx.macros[name] = Macro(arguments: count, first: group(3), body: ns.substring(with: NSRange(start..<end)))
            }
        }
        macros(#"\\(?:newcommand|renewcommand|providecommand)\*?\s*\{?\s*\\([A-Za-z]+)\s*\}?\s*(?:\[(\d)\])?\s*(?:\[([^\]]*)\])?\s*\{"#)
        macros(#"\\def\s*\\([A-Za-z]+)\s*((?:#\d)*)\s*\{"#)
        each(#"\\DeclareMathOperator\*?\{\\([A-Za-z]+)\}\{([^{}]*)\}"#) { ctx.macros[$0[0]] = Macro(body: $0[1]) }
        each(#"\\newtheorem\*?\{([^}]*)\}(?:\[[^\]]*\])?\{([^}]*)\}"#) { ctx.theorems[$0[0]] = $0[1] }
        return ctx
    }

    /// The glyphs a LaTeX line prints, normalised (no spaces, marks or decorations).
    static func render(_ line: String, _ ctx: RenderContext) -> [UInt32] {
        normalize(renderRaw(Array(stripComment(line)), ctx, depth: 0))
    }

    static func skipGroup(_ s: [Character], _ start: Int) -> Int {
        var d = 0, i = start
        while i < s.count {
            if s[i] == "\\" { i += 2; continue }
            if s[i] == "{" { d += 1 }
            else if s[i] == "}" { d -= 1; if d == 0 { return i + 1 } }
            i += 1
        }
        return i
    }

    /// Skip `[…]` optional arguments and `<…>` overlay specifications after a command.
    private static func skipOptional(_ s: [Character], _ start: Int) -> Int {
        var j = start
        while j < s.count, s[j] == " " { j += 1 }
        if j < s.count, s[j] == "[" {
            var d = 0
            while j < s.count {
                if s[j] == "[" { d += 1 } else if s[j] == "]" { d -= 1; if d == 0 { return skipOptional(s, j + 1) } }
                j += 1
            }
            return start
        }
        if j < s.count, s[j] == "<", let k = s[j...].firstIndex(of: ">"),
           s[(j + 1)..<k].allSatisfy({ $0.isNumber || "-+,|. abcdefghijklmnopqrstuvwxyz".contains($0) }) {
            return skipOptional(s, k + 1)
        }
        return start
    }

    /// The body of `m`, used at `start` in `s`, with its arguments filled in, and the index after them.
    private static func expand(_ m: Macro, _ s: [Character], _ start: Int) -> (body: [Character], end: Int) {
        guard m.arguments > 0 else { return (Array(m.body), start) }
        var values: [[Character]] = [], k = start
        while values.count < m.arguments {
            var q = k
            while q < s.count, s[q] == " " { q += 1 }
            if values.isEmpty, let first = m.first {
                if q < s.count, s[q] == "[", let close = s[q...].firstIndex(of: "]") {
                    values.append(Array(s[(q + 1)..<close])); k = close + 1
                } else { values.append(Array(first)) }
                continue
            }
            guard q < s.count else { values.append([]); continue }     // it goes on in the next line
            var e = q + 1
            if s[q] == "{" { e = min(skipGroup(s, q), s.count) }
            else if s[q] == "\\" { e = min(q + 2, s.count); while e < s.count, s[e - 1].isLetter, s[e].isLetter { e += 1 } }
            values.append(Array(s[q..<e])); k = e
        }
        var out: [Character] = [], body = Array(m.body)[...]
        while let c = body.popFirst() {
            if c == "#", let n = body.first?.wholeNumberValue, (1...values.count).contains(n) {
                body.removeFirst()
                out += ["{"] + values[n - 1] + ["}"]
            } else { out.append(c) }
        }
        return (out, k)
    }

    private static func renderRaw(_ s: [Character], _ ctx: RenderContext, depth: Int) -> String {
        var out = "", i = 0
        while i < s.count {
            let c = s[i]
            if c == "\\" {
                let j = i + 1
                guard j < s.count else { break }
                var k = j
                while k < s.count, s[k].isLetter, s[k].isASCII { k += 1 }
                let name: String
                if k == j { name = String(s[j]); k = j + 1 } else { name = String(s[j..<k]) }
                if name == "begin" {
                    var k2 = k
                    while k2 < s.count, s[k2] == " " { k2 += 1 }
                    if k2 < s.count, s[k2] == "{" {
                        let e = skipGroup(s, k2)
                        let env = String(s[(k2 + 1)..<max(k2 + 1, e - 1)])
                        k = skipOptional(s, e)
                        if let shown = ctx.theorems[env] {
                            out += shown
                            // theorem title: \begin{theorem}<..>[Title]
                            if k < s.count, s[k] == "[", let close = s[k...].firstIndex(of: "]") {
                                out += renderRaw(Array(s[(k + 1)..<close]), ctx, depth: depth + 1); k = close + 1
                            }
                        } else if !titledEnvironments.contains(env) {
                            // tabular column specs, minipage widths, …: not printed
                            while true {
                                var q = k
                                while q < s.count, s[q] == " " { q += 1 }
                                guard q < s.count, s[q] == "{" else { break }
                                k = skipOptional(s, skipGroup(s, q))
                            }
                        }
                    }
                    i = k; continue
                }
                if let n = swallow[name] {
                    out += brackets[name] ?? ""
                    k = skipOptional(s, k)
                    for _ in 0..<n {
                        while k < s.count, s[k] == " " { k += 1 }
                        if k < s.count, s[k] == "{" { k = skipGroup(s, k) }
                        else if k < s.count, s[k] == "\\" {     // \newcommand\foo{…}
                            k += 1
                            while k < s.count, s[k].isLetter { k += 1 }
                        }
                        k = skipOptional(s, k)
                    }
                    i = k; continue
                }
                if paths.contains(name), ctx.macros[name] == nil {
                    // Names, coordinates and options, in ( ) and [ ], can hold braces of their own.
                    var level = 0
                    while k < s.count, level > 0 || s[k] != ";" {
                        if s[k] == "{" {
                            let e = min(skipGroup(s, k), s.count)
                            if level == 0 { out += renderRaw(Array(s[(k + 1)..<e]), ctx, depth: depth + 1) }
                            k = e; continue
                        }
                        if "([".contains(s[k]) { level += 1 } else if ")]".contains(s[k]) { level -= 1 }
                        k += 1
                    }
                    i = min(k + 1, s.count); continue
                }
                if let m = ctx.macros[name], depth < 4 {
                    let (body, end) = expand(m, s, k)
                    out += renderRaw(body, ctx, depth: depth + 1); i = end
                } else if let sym = symbols[name] {
                    out += sym; i = k
                } else if delimiters.contains(name) {
                    i = k
                } else {
                    // unknown commands (user macros with arguments, \item, \\) print nothing
                    // themselves; their optional argument usually does not print either
                    i = (name == "\\" || name.first!.isLetter) ? skipOptional(s, k) : k
                }
                continue
            }
            if "{}$^_&~".contains(c) || c.isWhitespace { i += 1; continue }
            out.append(c); i += 1
        }
        return out
    }

    private static let mapped: [UInt32: String] = [
        0x2212: "-", 0x2217: "*", 0x22C5: "·", 0x2206: "Δ", 0x2126: "Ω", 0x00B5: "μ", 0xFB01: "fi", 0xFB02: "fl",
        0xFB00: "ff", 0xFB03: "ffi", 0xFB04: "ffl", 0x2018: "'", 0x2019: "'", 0x201C: "\"", 0x201D: "\"",
        0x2013: "-", 0x2014: "-", 0x0060: "'", 0x2032: "'",
    ]
    private static let dropped: Set<UInt32> = [0x2022, 0x25B6, 0x25BA, 0x25C6, 0x25A0, 0x25A1, 0xFFFD, 0x2219,
                                               0x00B8, 0x02D8, 0x02C6, 0x02DC, 0x00A8, 0x00B4, 0x02D9, 0x02DA, 0x02C7, 0x00AF]

    /// Canonical scalars: decomposed, without spaces, marks, private-use glyphs (pieces of big
    /// delimiters) and bullets; a few look-alikes unified.
    static func normalize(_ s: String) -> [UInt32] {
        var out: [UInt32] = []
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars {
            if u.properties.isWhitespace || dropped.contains(u.value) { continue }
            switch u.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .format, .control, .privateUse, .modifierSymbol, .surrogate, .unassigned:
                continue
            default: break
            }
            if let m = mapped[u.value] { out += m.unicodeScalars.map(\.value) } else { out.append(u.value) }
        }
        return out
    }

    // MARK: Page side

    /// One glyph as the PDF shows it, in content-stream order. `rect` is in PDFKit page space.
    struct Glyph { let scalars: [UInt32]; let rect: CGRect }

    /// Consecutive glyphs on one baseline with no word-sized gap.
    struct Run { var glyphs: Range<Int>; var rect: CGRect }

    static func runs(_ g: [Glyph]) -> [Run] {
        var out: [Run] = []
        for (k, x) in g.enumerated() where !x.rect.isEmpty || !x.scalars.isEmpty {
            if var last = out.last {
                let p = g[last.glyphs.upperBound - 1].rect
                let h = max(p.height, x.rect.height, 1)
                let sameLine = abs(p.midY - x.rect.midY) < 0.3 * h
                let gap = x.rect.minX - p.maxX
                if sameLine, gap > -0.15 * h, gap < 0.45 * h, last.glyphs.upperBound == k {
                    last.glyphs = last.glyphs.lowerBound..<(k + 1)
                    last.rect = last.rect.union(x.rect)
                    out[out.count - 1] = last
                    continue
                }
            }
            out.append(Run(glyphs: k..<(k + 1), rect: x.rect))
        }
        return out
    }

    // MARK: Alignment

    private static func lowercase(_ u: UInt32) -> UInt32 {
        UnicodeScalar(u)?.properties.lowercaseMapping.unicodeScalars.first?.value ?? u
    }

    /// Per glyph: the source line it came from, or nil (theme text, page numbers).
    static func align(glyphs g: [Glyph], lines: [SourceLine]) -> [Int?]? {
        // A word all in capitals can be small letters in the source (a title or a heading the
        // class sets in capitals): it matches whatever the case.
        let capitals = Set(runs(g).filter { run in
            let t = g[run.glyphs].flatMap(\.scalars)
            return t.filter { lowercase($0) != $0 }.count > 1 && !t.contains { UnicodeScalar($0)?.properties.isLowercase == true }
        }.flatMap(\.glyphs))
        var P: [UInt32] = [], pOwner: [Int] = []
        for (k, x) in g.enumerated() {
            for u in x.scalars { P.append(capitals.contains(k) ? lowercase(u) : u); pOwner.append(k) }
        }
        var S: [UInt32] = [], sLine: [Int] = []
        for l in lines { for u in l.scalars { S.append(u); sLine.append(l.line) } }
        let small = S.map(lowercase)
        let m = P.count, n = S.count
        guard m > 0, n > 0 else { return Array(repeating: nil, count: g.count) }
        guard m * n <= 80_000_000 else { return nil }      // ~80 MB of back-pointers; never seen in practice

        // Rolling score rows; 2 bits of back-pointer per cell:
        //   bit 0-1 for D: 0 = from M(i,j), 1 = from D(i−1,j), 2 = from D(i,j−1)
        //   bit 2   for M: 1 = extends M(i−1,j−1)
        let NEG = Int32.min / 4
        var Dprev = [Int32](repeating: 0, count: n + 1), Dcur = Dprev
        var Mprev = [Int32](repeating: NEG, count: n + 1), Mcur = Mprev
        var back = [UInt8](repeating: 0, count: (m + 1) * (n + 1))
        for i in 1...m {
            let p = P[i - 1], source = capitals.contains(pOwner[i - 1]) ? small : S
            Dcur[0] = 0; Mcur[0] = NEG
            for j in 1...n {
                var mv = NEG
                if source[j - 1] == p {
                    let fromD = Dprev[j - 1] + 2, fromM = Mprev[j - 1] > NEG ? Mprev[j - 1] + 3 : NEG
                    if fromM >= fromD { mv = fromM; back[i * (n + 1) + j] |= 4 } else { mv = fromD }
                }
                Mcur[j] = mv
                var dv = mv, dc: UInt8 = 0
                if Dprev[j] > dv { dv = Dprev[j]; dc = 1 }
                if Dcur[j - 1] > dv { dv = Dcur[j - 1]; dc = 2 }
                if mv == NEG && dc == 0 { dc = Dprev[j] >= Dcur[j - 1] ? 1 : 2; dv = max(Dprev[j], Dcur[j - 1]) }
                Dcur[j] = dv
                back[i * (n + 1) + j] |= dc
            }
            swap(&Dprev, &Dcur); swap(&Mprev, &Mcur)
        }
        var match = [Int?](repeating: nil, count: m)
        /// Glyphs matched together with a neighbour, as neighbours in the source too.
        var held = Set<Int>()
        var i = m, j = n, inM = false
        while i > 0, j > 0 {
            let b = back[i * (n + 1) + j]
            if inM {
                match[i - 1] = sLine[j - 1]
                inM = b & 4 != 0
                if inM { held.insert(pOwner[i - 1]); held.insert(pOwner[i - 2]) }
                i -= 1; j -= 1
            } else {
                switch b & 3 {
                case 0: inM = true
                case 1: i -= 1
                default: j -= 1
                }
            }
        }

        // Per glyph: majority of its scalars' lines.
        var glyphLine = [Int?](repeating: nil, count: g.count)
        var k = 0
        while k < m {
            let owner = pOwner[k]; var votes: [Int: Int] = [:]
            while k < m, pOwner[k] == owner { if let l = match[k] { votes[l, default: 0] += 1 }; k += 1 }
            glyphLine[owner] = votes.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
        }
        return refine(glyphs: g, glyphLine: glyphLine, held: held, lines: lines)
    }

    /// Run-level clean-up: rescue out-of-order runs, give runs unmatched or matched by chance their
    /// neighbours' line, and let a lone glyph that disagrees with the rest of its run follow the run.
    private static func refine(glyphs g: [Glyph], glyphLine: [Int?], held: Set<Int>, lines: [SourceLine]) -> [Int?] {
        let rs = runs(g)
        var runLine: [Int?] = rs.map { r in
            var votes: [Int: Int] = [:]
            for k in r.glyphs { if let l = glyphLine[k] { votes[l, default: 0] += 1 } }
            return votes.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key
        }
        let profiles = Dictionary(lines.map { ($0.line, Profile($0.scalars)) }, uniquingKeysWith: { a, _ in a })

        // 1. Out-of-order text (footnotes, floats): move to the clearly best line.
        var rescued = Set<Int>()
        for (r, run) in rs.enumerated() {
            let t = run.glyphs.flatMap { g[$0].scalars }
            guard t.count >= 4 else { continue }
            // How well the lines the alignment gave this run explain it, together: a run that
            // spans several source lines (a paragraph's text line) matches none of them alone.
            let own = Set(run.glyphs.compactMap { glyphLine[$0] })
            let together = own.isEmpty ? 0 : similarity(t, Profile(lines.filter { own.contains($0.line) }.flatMap(\.scalars)))
            let cur = max(runLine[r].flatMap { profiles[$0] }.map { similarity(t, $0) } ?? 0, together)
            var best: (Int, Double)?
            for l in lines {
                let s = similarity(t, profiles[l.line]!)
                if s > (best?.1 ?? -1) { best = (l.line, s) }
            }
            if let best, best.1 >= 0.75, best.1 - cur >= 0.25 { runLine[r] = best.0; rescued.insert(r) }
        }

        // 2. Runs with no match, or one by chance: most of their glyphs matched on their own (a
        // number or a label TeX supplies, picking up letters here and there). They take the
        // nearest run with a line on the same text line, preferring the next one; a lone symbol
        // matched by itself only from the text right beside it, since it can well be a match. A run
        // that is all its line prints is one.
        let whole = Dictionary(lines.map { ($0.line, $0.scalars) }, uniquingKeysWith: { a, _ in a })
        let chance = rs.indices.map { r in
            !rescued.contains(r) && rs[r].glyphs.filter(held.contains).count * 2 < rs[r].glyphs.count
                && !(runLine[r].map { whole[$0] == rs[r].glyphs.flatMap { g[$0].scalars } } ?? false)
        }
        let filled: [Int?] = runLine.indices.map { r in
            if !chance[r], let l = runLine[r] { return l }
            // A bare number, as beside a running head, goes with its text line however far the rest is.
            let number = rs[r].glyphs.allSatisfy { g[$0].scalars.allSatisfy { (48...57).contains($0) } }
            let order = runLine.indices.filter { $0 != r && abs($0 - r) <= 12 }
                .sorted { (abs($0 - r), $0 < r ? 1 : 0) < (abs($1 - r), $1 < r ? 1 : 0) }
            for q in order {
                guard !chance[q], let l = runLine[q] else { continue }
                let a = rs[r].rect, b = rs[q].rect
                let h = max(a.height, b.height), gap = max(a.minX - b.maxX, b.minX - a.maxX)
                if abs(a.midY - b.midY) < h, runLine[r] == nil || number || rs[r].glyphs.count > 1 || gap < 2 * h { return l }
            }
            return runLine[r]
        }

        // 3. Per glyph.
        var out = [Int?](repeating: nil, count: g.count)
        for (r, run) in rs.enumerated() {
            // An unmatched glyph goes with the matched one before it (the first: after it), unless
            // that one matched by chance.
            var beside = run.glyphs.first { glyphLine[$0] != nil }.flatMap { held.contains($0) ? glyphLine[$0] : nil }
            for k in run.glyphs {
                guard !rescued.contains(r), !chance[r] else { out[k] = filled[r]; continue }
                guard let own = glyphLine[k] else { out[k] = beside ?? filled[r]; continue }
                beside = held.contains(k) ? own : nil
                let prevSame = k > run.glyphs.lowerBound && glyphLine[k - 1] == own
                let nextSame = k + 1 < run.glyphs.upperBound && glyphLine[k + 1] == own
                out[k] = (prevSame || nextSame || filled[r] == nil || filled[r] == own) ? own : filled[r]
            }
        }
        return out
    }

    struct Profile {
        var uni: [UInt32: Int] = [:], bi: [UInt64: Int] = [:]
        init(_ s: [UInt32]) {
            for u in s { uni[u, default: 0] += 1 }
            if s.count > 1 { for k in 0..<(s.count - 1) { bi[UInt64(s[k]) << 32 | UInt64(s[k + 1]), default: 0] += 1 } }
        }
    }

    /// How well a PDF fragment t is explained by a source line, in [0, 1]:
    /// 0.35 · (shared characters)/|t| + 0.65 · (shared bigrams)/(|t| − 1), multisets.
    static func similarity(_ t: [UInt32], _ line: Profile) -> Double {
        guard !t.isEmpty, !line.uni.isEmpty else { return 0 }
        let T = Profile(t)
        let u = Double(T.uni.reduce(0) { $0 + min($1.value, line.uni[$1.key] ?? 0) }) / Double(t.count)
        guard t.count > 1 else { return u }
        let b = Double(T.bi.reduce(0) { $0 + min($1.value, line.bi[$1.key] ?? 0) }) / Double(t.count - 1)
        return 0.35 * u + 0.65 * b
    }

    // MARK: Which source lines can appear on a page

    /// The line of the command that prints the title, if `range` has one.
    static func titleLine(_ text: String, in range: ClosedRange<Int>) -> Int? {
        text.components(separatedBy: "\n").enumerated().first { n, l in
            range.contains(n + 1) && l.contains("title")
                && stripComment(l).range(of: #"\\(maketitle\b|titlepage\b|begin\{titlepage\})"#, options: .regularExpression) != nil
        }.map { $0.offset + 1 }
    }

    /// The line TeX has read by the time it carries out a command at the end of `line`, looking for
    /// what follows it: the next one that isn't only a comment. SyncTeX credits the command to it.
    static func lineRead(after line: Int, in text: String) -> Int {
        let src = text.components(separatedBy: "\n")
        let next = src.indices.dropFirst(line).first { !src[$0].trimmingCharacters(in: .whitespaces).hasPrefix("%") }
        return next.map { $0 + 1 } ?? line
    }

    /// The commands whose arguments the title prints, in the usual classes.
    private static let titleParts = try! NSRegularExpression(pattern: #"\\(?:title|subtitle|author|date|address|curraddr|email|urladdr|"#
        + #"affiliation|altaffiliation|affil|institute|institution|thanks|dedicatory|dedication|keywords|subjclass|abstract|"#
        + #"collaboration|homepage|preprint|pacs|logo|titlehead|subject|publishers)\b\*?\s*(?:\[[^\]]*\]\s*)*\{"#)

    /// The commands that set what every page prints at its head.
    private static let runningHeads = try! NSRegularExpression(pattern: #"\\mark(?:both|right)\s*\{"#)

    /// The commands whose arguments the AMS classes print at the end of the document.
    private static let addresses = try! NSRegularExpression(pattern: #"\\(?:address|curraddr|email|urladdr)\b\s*(?:\[[^\]]*\]\s*)*\{"#)
    private static let amsClass = try! NSRegularExpression(pattern: #"\\documentclass\s*(?:\[[^\]]*\])?\s*\{ams(?:art|book|proc)\}"#)

    /// The lines (1-based) of `src`, the start of a text, that hold `commands` and their arguments.
    private static func declared(_ commands: NSRegularExpression, in src: ArraySlice<String>) -> IndexSet {
        let code = src.map(stripComment).joined(separator: "\n")
        let u = Array(code), index = LineIndex(code as NSString)
        var lines = IndexSet()
        for m in commands.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            guard let r = Range(m.range, in: code) else { continue }
            let brace = code.distance(from: code.startIndex, to: r.upperBound) - 1
            let length = String(u[brace..<min(skipGroup(u, brace), u.count)]).utf16.count
            lines.insert(integersIn: index.line(at: m.range.location)...index.line(at: NSMaxRange(m.range) + length - 2))
        }
        return lines
    }

    /// Rendered candidate lines `range` of `text`; for a page with the title on it, first what the
    /// lines before them declare (\title, \author, \date, …): in the preamble, those commands' lines
    /// alone, since the rest of it prints nothing. For any other, first the running heads' lines. For
    /// the last page, then the authors' addresses, where the class prints them there.
    static func sourceLines(_ text: String, range: ClosedRange<Int>, _ ctx: RenderContext, title: Bool) -> [SourceLine] {
        let src = text.components(separatedBy: "\n")
        let lo = max(1, range.lowerBound), hi = min(src.count, range.upperBound)
        guard lo <= hi else { return [] }
        var numbers = Array(lo...hi)
        if title, lo > 1 {
            let begin = src.firstIndex { stripComment($0).contains("\\begin{document}") } ?? 0      // 0-based
            numbers = declared(titleParts, in: src[..<min(begin, lo - 1)]) + (begin + 1 < lo ? Array((begin + 1)..<lo) : []) + numbers
        } else {
            numbers = declared(runningHeads, in: src[..<(lo - 1)]) + numbers
        }
        if src[(lo - 1)..<hi].contains(where: { stripComment($0).contains("\\end{document}") }),
           amsClass.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            numbers += declared(addresses, in: src[..<(lo - 1)])
        }
        return numbers.compactMap { n in
            let r = render(src[n - 1], ctx)
            return r.isEmpty ? nil : SourceLine(line: n, scalars: r)
        }
    }
}

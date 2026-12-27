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

    struct SourceLine {
        let line: Int, scalars: [UInt32]

        /// Line `line`, which reads `text`; nil if it prints nothing.
        init?(_ line: Int, _ text: String, _ ctx: RenderContext) {
            scalars = LayoutAlign.render(text, ctx)
            self.line = line
            if scalars.isEmpty { return nil }
        }
    }

    /// A macro's body and how many arguments it takes, the first with a value of its own if left out.
    struct Macro {
        var arguments = 0
        var first: String?
        var body: String
    }

    struct RenderContext {
        /// The document's own macros, the two of the bra-ket packages, and the headings that the
        /// commands which print a list set above it.
        var macros: [String: Macro] = WrittenList.headingNames.merging([
            "ket": Macro(arguments: 1, body: #"|#1\rangle"#), "bra": Macro(arguments: 1, body: #"\langle#1|"#),
            "tag": Macro(arguments: 1, body: "(#1)"),
        ]) { $1 }
        var theorems: [String: String] = LayoutAlign.defaultTheorems
        /// Environments whose braced arguments print: beamer's, and those the document defines.
        var titled: Set<String> = ["frame", "block", "alertblock", "exampleblock"]
        var references = References()
    }

    static let defaultTheorems: [String: String] = [
        "theorem": "Theorem", "lemma": "Lemma", "definition": "Definition", "corollary": "Corollary",
        "example": "Example", "examples": "Examples", "fact": "Fact", "proof": "Proof",
        "proposition": "Proposition", "conjecture": "Conjecture", "remark": "Remark", "abstract": "Abstract",
    ]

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
        "log": "log", "ln": "ln", "mod": "mod", "bmod": "mod", "pmod": "mod",
        "lim": "lim", "max": "max", "min": "min", "sup": "sup", "inf": "inf",
        "tr": "tr", "Tr": "Tr", "Re": "Re", "Im": "Im", "deg": "deg", "arg": "arg",
        "spadesuit": "♠", "heartsuit": "♡", "diamondsuit": "♢", "clubsuit": "♣",
        "LaTeX": "LaTeX", "TeX": "TeX", "S": "§", "P": "¶", "ss": "ß", "o": "ø", "O": "Ø", "ae": "æ", "AE": "Æ",
        "l": "ł", "L": "Ł",
        "tableofcontents": "Contents", "listoffigures": "ListofFigures", "listoftables": "ListofTables",
        "part": "Part", "chapter": "Chapter", "thepage": pageNumber,
    ]

    /// What stands for the page's number, on the page as in the source.
    static let pageNumber = "\u{240C}"
    static let numeral = Set("0123456789ivxlcdmIVXLCDM".unicodeScalars.map(\.value))

    /// What stands for a picture, on the page as in the source.
    static let picture = "\u{FFFC}"

    /// The options whose values print: a plot's, a box's or a listing's titles.
    private static let printingOptions: Set<String> = ["title", "subtitle", "xlabel", "ylabel", "zlabel", "legend entries", "caption"]

    /// Sizing commands for delimiters: the following `[` is a printed bracket, not an argument.
    static let delimiters: Set<String> = ["left", "right", "middle", "big", "Big", "bigg", "Bigg", "bigl", "bigr",
                                          "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr"]

    /// TikZ's path commands: of what follows, up to the `;`, only the text in braces prints.
    static let paths: Set<String> = ["node", "draw", "path", "fill", "filldraw", "shade", "shadedraw", "clip", "coordinate"]

    /// Commands whose first k braced arguments print nothing.
    static let swallow: [String: Int] = [
        "label": 1, "nocite": 1, "vspace": 1, "hspace": 1,
        "includegraphics": 1, "color": 1, "textcolor": 1, "colorbox": 1, "fcolorbox": 2, "setbeamercolor": 2,
        "setbeamertemplate": 1, "setbeamerfont": 2, "setlength": 2, "setcounter": 2, "addtocounter": 2,
        "rotatebox": 1, "scalebox": 1, "resizebox": 2, "biblink": 1, "hyperlink": 1, "hypertarget": 1, "href": 1,
        "nobibliography": 1, "bibliographystyle": 1, "usepackage": 1, "graphicspath": 1,
        "usetheme": 1, "usecolortheme": 1, "input": 1, "include": 1, "documentclass": 1, "newcommand": 2,
        "renewcommand": 2, "DeclareMathOperator": 2, "newtheorem": 2, "bibentry": 1, "pgfmathsetmacro": 2,
        "usetikzlibrary": 1, "tikzset": 1, "hypersetup": 1, "phantom": 1, "hphantom": 1, "vphantom": 1, "end": 1,
        "renewenvironment": 3, "newenvironment": 3, "multicolumn": 2, "cline": 1,
        "contentsline": 1, "numberline": 1, "bibitem": 1,
    ]

    /// The commands whose argument can hold a % that starts no comment.
    private static let literal: Set<String> = ["verb", "url", "href", "path", "lstinline"]

    /// The line up to its comment (an unescaped %), by a plain scan: it runs on every line of
    /// the file, where a pattern compiled per line took seconds.
    static func stripComment(_ line: String) -> String {
        guard line.utf8.contains(UInt8(TeXChar.percent)) else { return line }
        let u = Array(line.utf16)
        var i = 0
        while i < u.count {
            if u[i] == TeXChar.backslash {
                var end = i + 1
                while end < u.count, TeXChar.isLetter(u[end]) { end += 1 }
                let name = String(decoding: u[(i + 1)..<end], as: UTF16.self)
                i = max(end, i + 2)
                if literal.contains(name), end < u.count {
                    let close = u[end] == TeXChar.openBrace ? TeXChar.closeBrace : u[end]
                    i = u[(end + 1)...].firstIndex(of: close).map { $0 + 1 } ?? i
                }
                continue
            }
            if u[i] == TeXChar.percent { return String(decoding: u[..<i], as: UTF16.self) }
            i += 1
        }
        return line
    }

    /// Macros and theorem names declared in `text` (without its comments).
    static func context(for text: String) -> RenderContext {
        var ctx = RenderContext()
        func each(_ pattern: String, _ body: ([String]) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                body((1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
            }
        }
        let u = Array(text.utf16)
        /// The macros `pattern` finds, up to the `{` of their body: name, arguments, first's value.
        func macros(_ pattern: String) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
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
        each(#"\\(?:newtheorem\*?|newtcbtheorem)\s*(?:\[[^\]]*\])?\{([^}]*)\}(?:\[[^\]]*\])?\{([^}]*)\}"#) { ctx.theorems[$0[0]] = $0[1] }
        each(#"\\(?:(?:re)?newenvironment|newtcolorbox|NewDocumentEnvironment|NewTColorBox)\*?\s*(?:\[[^\]]*\])?\{([^}]*)\}"#) { ctx.titled.insert($0[0]) }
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
        return skipOverlay(s, j).map { skipOptional(s, $0) } ?? start
    }

    /// The index after the overlay specification `<…>` at `j`, if there is one.
    private static func skipOverlay(_ s: [Character], _ j: Int) -> Int? {
        guard j < s.count, s[j] == "<", let k = s[j...].firstIndex(of: ">"),
              s[(j + 1)..<k].allSatisfy({ $0.isNumber || "-+,|. abcdefghijklmnopqrstuvwxyz".contains($0) }) else { return nil }
        return k + 1
    }

    /// What prints of a command's options: the text in quotes (a TikZ label) and the values of the
    /// `printingOptions`.
    private static func printed(inOptions s: ArraySlice<Character>) -> [Character] {
        guard s.contains("\"") || s.contains("=") else { return [] }
        var out: [Character] = [], key: [Character] = [], i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == "\"", let close = s[(i + 1)...].firstIndex(of: "\"") {
                out += s[(i + 1)..<close]; i = close + 1
            } else if c == "=" {
                var end = i + 1, level = 0
                while end < s.endIndex, level > 0 || !",]".contains(s[end]) {
                    if s[end] == "{" { level += 1 } else if s[end] == "}" { level -= 1 }
                    end += 1
                }
                if printingOptions.contains(String(key).trimmingCharacters(in: .whitespaces)) { out += s[(i + 1)..<end] }
                i = end; key = []
            } else {
                if c == "," || c == "[" { key = [] } else { key.append(c) }
                i += 1
            }
        }
        return out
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
        /// Past the options at `k`, with what prints of them.
        func skip(_ k: Int) -> Int {
            let end = skipOptional(s, k)
            let shown = printed(inOptions: s[min(k, s.count)..<min(end, s.count)])
            if !shown.isEmpty { out += renderRaw(shown, ctx, depth: depth + 1) }
            return end
        }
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
                        k = skipOverlay(s, e) ?? e
                        if let shown = ctx.theorems[env] {
                            out += shown
                            // its title: \begin{theorem}<..>[Title]
                            if k < s.count, s[k] == "[", let close = s[k...].firstIndex(of: "]") {
                                out += renderRaw(Array(s[(k + 1)..<close]), ctx, depth: depth + 1); k = close + 1
                            }
                        } else {
                            k = skip(k)
                            // tabular column specs, minipage widths, …: not printed
                            while !ctx.titled.contains(env) {
                                var q = k
                                while q < s.count, s[q] == " " { q += 1 }
                                guard q < s.count, s[q] == "{" else { break }
                                k = skip(skipGroup(s, q))
                            }
                        }
                    }
                    i = k; continue
                }
                if ctx.macros[name] == nil, let shown = ctx.references.printed(by: name, s, k) {
                    out += renderRaw(Array(shown.text), ctx, depth: depth + 1)
                    i = shown.end; continue
                }
                if let n = swallow[name] {
                    if name == "includegraphics" { out += picture }
                    k = skip(k)
                    for _ in 0..<n {
                        while k < s.count, s[k] == " " { k += 1 }
                        if k < s.count, s[k] == "{" { k = skipGroup(s, k) }
                        else if k < s.count, s[k] == "\\" {     // \newcommand\foo{…}
                            k += 1
                            while k < s.count, s[k].isLetter { k += 1 }
                        }
                        k = skip(k)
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
                        if s[k] == "[" {
                            let e = skip(k)
                            if e > k { k = e; continue }
                        }
                        if "([".contains(s[k]) { level += 1 } else if ")]".contains(s[k]) { level -= 1 }
                        k += 1
                    }
                    i = min(k + 1, s.count); continue
                }
                if let m = ctx.macros[name], depth < 4 {
                    let (body, end) = expand(m, s, k)
                    out += renderRaw(body, ctx, depth: depth + 1); i = end
                } else if name == "item" {
                    // its option is the label it prints
                    i = skipOverlay(s, k) ?? k
                } else if let sym = symbols[name] {
                    out += sym; i = k
                } else if delimiters.contains(name) {
                    i = k
                } else {
                    // unknown commands (user macros with arguments, \item, \\) print nothing
                    // themselves; their optional argument usually does not print either
                    i = (name == "\\" || name.first!.isLetter) ? skip(k) : k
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

    /// What large brackets are put together from: no source says it.
    private static let bracketPieces: ClosedRange<UInt32> = 0x239B...0x23B3

    /// Canonical scalars: decomposed, without spaces, marks, pieces of large brackets and
    /// bullets; a few look-alikes unified.
    static func normalize(_ s: String) -> [UInt32] {
        var out: [UInt32] = []
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars {
            if u.properties.isWhitespace || dropped.contains(u.value) || bracketPieces.contains(u.value) { continue }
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
    struct Glyph {
        let scalars: [UInt32], rect: CGRect
        /// The quarter turns, to the left, its text is set at.
        var turns = 0
        /// Its box on the page turned so that its text is upright.
        var upright: CGRect { Glyph.upright(rect, turns) }

        static func upright(_ r: CGRect, _ turns: Int) -> CGRect {
            switch turns {
            case 1: CGRect(x: r.minY, y: -r.maxX, width: r.height, height: r.width)
            case 2: CGRect(x: -r.maxX, y: -r.maxY, width: r.width, height: r.height)
            case 3: CGRect(x: -r.maxY, y: r.minX, width: r.height, height: r.width)
            default: r
            }
        }

        var isPicture: Bool { scalars == [0xFFFC] }
        /// Hebrew, Arabic and their neighbours, presentation forms included.
        var isRightToLeft: Bool { scalars.first.map { (0x590...0x8FF).contains($0) || (0xFB1D...0xFDFF).contains($0) || (0xFE70...0xFEFE).contains($0) } ?? false }
    }

    /// Consecutive glyphs on one baseline with no word-sized gap; `rect` is upright.
    struct Run { var glyphs: Range<Int>; var rect: CGRect }

    static func runs(_ g: [Glyph]) -> [Run] {
        var out: [Run] = []
        for (k, x) in g.enumerated() where !x.rect.isEmpty || !x.scalars.isEmpty {
            let rect = x.upright
            if var last = out.last {
                let before = g[last.glyphs.upperBound - 1], p = before.upright
                let h = max(p.height, rect.height, 1)
                let sameLine = before.turns == x.turns && abs(p.midY - rect.midY) < 0.3 * h
                let gap = rect.minX - p.maxX
                // The letters of a ligature share its box.
                if sameLine, gap > -0.15 * h || rect == p, gap < 0.45 * h, last.glyphs.upperBound == k {
                    last.glyphs = last.glyphs.lowerBound..<(k + 1)
                    last.rect = last.rect.union(rect)
                    out[out.count - 1] = last
                    continue
                }
            }
            out.append(Run(glyphs: k..<(k + 1), rect: rect))
        }
        return out
    }

    /// The words of a run: its glyphs between gaps as wide as a space.
    static func words(_ run: Run, _ g: [Glyph]) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = run.glyphs.lowerBound
        for k in run.glyphs.dropFirst() where g[k].upright.minX - g[k - 1].upright.maxX > 0.15 * g[k].upright.height {
            out.append(start..<k)
            start = k
        }
        out.append(start..<run.glyphs.upperBound)
        // Without the marks around them.
        func isMark(_ k: Int) -> Bool { !g[k].scalars.contains { UnicodeScalar($0)?.properties.isAlphabetic == true || (48...57).contains($0) } }
        return out.compactMap { w in
            guard let a = w.first(where: { !isMark($0) }), let b = w.last(where: { !isMark($0) }) else { return nil }
            return a..<b + 1
        }
    }

    // MARK: Alignment

    private static func lowercase(_ u: UInt32) -> UInt32 {
        UnicodeScalar(u)?.properties.lowercaseMapping.unicodeScalars.first?.value ?? u
    }

    /// Per glyph: the source line it came from, or nil (theme text, page numbers).
    /// `others` are lines out of their order whose text these glyphs may show all the same.
    static func align(glyphs g: [Glyph], lines: [SourceLine], others: [SourceLine]) -> [Int?]? {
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
        guard !P.isEmpty else { return Array(repeating: nil, count: g.count) }
        guard let found = commonSubsequence(P, S, anyCase: pOwner.map(capitals.contains)) else { return nil }
        let m = P.count, match = found.map { $0.map { sLine[$0] } }
        // Glyphs matched together with a neighbour, as neighbours in the source too.
        var held = Set<Int>()
        for k in found.indices {
            guard let j = found[k] else { continue }
            if g[pOwner[k]].isPicture { held.insert(pOwner[k]) }
            if k > 0, found[k - 1] == j - 1 { held.insert(pOwner[k]); held.insert(pOwner[k - 1]) }
        }

        // Per glyph: majority of its scalars' lines.
        var glyphLine = [Int?](repeating: nil, count: g.count)
        var k = 0
        while k < m {
            let owner = pOwner[k], start = k
            while k < m, pOwner[k] == owner { k += 1 }
            glyphLine[owner] = majority(match[start..<k].compactMap { $0 })
        }
        return refine(glyphs: g, glyphLine: glyphLine, held: held, lines: lines, capitals: capitals, others: others)
    }

    /// The longest common subsequence of P and S, with its bonus for neighbours (see above): for
    /// each of P the index in S it matched. Where `anyCase` says so, a capital matches a small letter.
    /// Nil if they are too long.
    private static func commonSubsequence(_ P: [UInt32], _ S: [UInt32], anyCase: [Bool]) -> [Int?]? {
        let m = P.count, n = S.count, small = anyCase.contains(true) ? S.map(lowercase) : S
        var match = [Int?](repeating: nil, count: m)
        guard m > 0, n > 0 else { return match }
        guard m * n <= 80_000_000 else { return nil }      // ~80 MB of back-pointers; never seen in practice

        // Rolling score rows; 2 bits of back-pointer per cell:
        //   bit 0-1 for D: 0 = from M(i,j), 1 = from D(i−1,j), 2 = from D(i,j−1)
        //   bit 2   for M: 1 = extends M(i−1,j−1)
        let NEG = Int32.min / 4
        var Dprev = [Int32](repeating: 0, count: n + 1), Dcur = Dprev
        var Mprev = [Int32](repeating: NEG, count: n + 1), Mcur = Mprev
        var back = [UInt8](repeating: 0, count: (m + 1) * (n + 1))
        for i in 1...m {
            let p = P[i - 1], source = anyCase[i - 1] ? small : S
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
        var i = m, j = n, inM = false
        while i > 0, j > 0 {
            let b = back[i * (n + 1) + j]
            if inM {
                match[i - 1] = j - 1
                inM = b & 4 != 0
                i -= 1; j -= 1
            } else {
                switch b & 3 {
                case 0: inM = true
                case 1: i -= 1
                default: j -= 1
                }
            }
        }
        return match
    }

    /// The line that occurs most often, the first of several.
    static func majority(_ lines: [Int]) -> Int? {
        Dictionary(lines.map { ($0, 1) }, uniquingKeysWith: +).max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key
    }

    /// Run-level clean-up: rescue out-of-order runs, give runs unmatched or matched by chance their
    /// neighbours' line, and let a lone glyph that disagrees with the rest of its run follow the run.
    private static func refine(glyphs g: [Glyph], glyphLine: [Int?], held: Set<Int>, lines: [SourceLine],
                               capitals: Set<Int>, others: [SourceLine]) -> [Int?] {
        let rs = runs(g)
        var runLine = [Int?](repeating: nil, count: rs.count)
        // 1. Out-of-order text (footnotes, floats, what every page repeats): move to the clearly best
        // place, one line or two that follow each other.
        let candidates = lines + others
        let windows = candidates.map { [$0] } + zip(lines, lines.dropFirst()).map { [$0, $1] }
        let texts = windows.map { $0.flatMap(\.scalars) }, smallTexts = capitals.isEmpty ? [] : texts.map { $0.map(lowercase) }
        let profiles = texts.map(Profile.init), smallProfiles = smallTexts.map(Profile.init)
        let printed = Dictionary(lines.map { ($0.line, $0.scalars) }, uniquingKeysWith: { a, _ in a })
        var glyphLine = glyphLine, held = held, rescued = Set<Int>(), found = Set<Int>()
        /// For a run moved to two lines: the second, and the glyph it starts at.
        var second: [Int: (line: Int, start: Int)] = [:]
        for (r, run) in rs.enumerated() {
            let inCapitals = capitals.contains(run.glyphs.lowerBound), profiles = inCapitals ? smallProfiles : profiles
            func read(_ s: [UInt32]) -> [UInt32] { inCapitals ? s.map(lowercase) : s }
            let t = read(run.glyphs.flatMap { g[$0].scalars }), source = inCapitals ? smallTexts : texts
            // A word comes from one line: of those its letters matched the likeliest that has all of
            // it, else the only one that has.
            for word in words(run, g) where word.count >= 4 {
                let w = read(word.flatMap { g[$0].scalars }), matched = word.compactMap { glyphLine[$0] }
                func having(_ among: Range<Int>, _ wanted: (Int) -> Bool) -> Set<Int> {
                    let pair = UInt64(w[0]) << 32 | UInt64(w[1])
                    return Set(among.filter { wanted(candidates[$0].line) && profiles[$0].bi[pair] != nil && source[$0].firstRange(of: w) != nil }
                        .map { candidates[$0].line })
                }
                let whole = having(lines.indices, Set(matched).contains)
                var line = majority(matched.filter(whole.contains))
                // A long one with all but its start or its end there has something in it that prints otherwise.
                if line == nil, w.count >= 8, let likely = majority(matched), let source = printed[likely],
                   [w.dropFirst(w.count / 4), w.dropLast(w.count / 4)].contains(where: { source.firstRange(of: $0) != nil }) { continue }
                if line == nil {
                    let anywhere = having(candidates.indices) { _ in true }
                    if anywhere.count == 1 { line = anywhere.first; found.insert(r) }
                }
                guard let line, matched != Array(repeating: line, count: word.count) else { continue }
                for k in word { glyphLine[k] = line; held.insert(k) }
            }
            runLine[r] = majority(run.glyphs.compactMap { glyphLine[$0] })
            guard t.count >= 4 else { continue }
            let T = Profile(t)
            // How well the lines the alignment gave this run explain it, those that follow each other
            // together: a run that spans several source lines (a paragraph's text line) matches none
            // of them alone.
            let own = Set(run.glyphs.compactMap { glyphLine[$0] })
            let stretches = IndexSet(lines.indices.filter { own.contains(lines[$0].line) }).rangeView
                .map { (lines: $0.map { lines[$0].line }, score: similarity(T, Profile($0.flatMap { source[$0] }))) }
            let cur = stretches.map(\.score).max() ?? 0
            if cur >= 0.75 {
                // What its letters matched elsewhere was by chance.
                let kept = stretches.first { $0.score == cur }!.lines
                for k in run.glyphs where glyphLine[k].map({ !kept.contains($0) }) ?? false { glyphLine[k] = nil }
                continue
            }
            // Two lines have to read clearly better than the best one alone, and of lines that read
            // the same it is the one nearest to the text before.
            let before = r > 0 ? runLine[r - 1] : nil
            func away(_ w: Int) -> Int { before.map { abs(windows[w][0].line - $0) } ?? 0 }
            var best = (window: 0, score: -1.0)
            for (w, profile) in profiles.enumerated() {
                let s = similarity(T, profile), more = windows[w].count > windows[best.window].count ? 0.1 : 0
                if s > best.score + more || s == best.score && away(w) < away(best.window) { best = (w, s) }
            }
            if best.score >= 0.75, best.score - cur >= 0.25 {
                let window = windows[best.window]
                rescued.insert(r)
                runLine[r] = window[0].line
                // Of two lines, the second starts at the first letter that matches it.
                guard window.count == 2, let found = commonSubsequence(t, source[best.window], anyCase: t.map { _ in false }),
                      let start = found.firstIndex(where: { $0 ?? 0 >= window[0].scalars.count }) else { continue }
                var read = 0
                second[r] = (window[1].line, run.glyphs.first { read += g[$0].scalars.count; return read > start } ?? run.glyphs.upperBound)
            }
        }

        // 2. Runs with no match, or one by chance: most of their glyphs matched on their own (a
        // number or a label TeX supplies, picking up letters here and there). They take the
        // nearest run with a line on the same text line, preferring the next one; a lone symbol
        // matched by itself only from the text right beside it, since it can well be a match. A run
        // that is all its line prints is one.
        /// Whether run `r` is a label ("Figure 1.", "2.4.") beside text of another line, and its own
        /// line neither makes it (as \begin{theorem} does) nor says it just before that text.
        func isLabel(_ r: Int) -> Bool {
            guard r + 1 < rs.count, let own = runLine[r], let next = runLine[r + 1], own != next else { return false }
            let a = rs[r].rect, b = rs[r + 1].rect, h = max(a.height, b.height), t = rs[r].glyphs.flatMap { g[$0].scalars }
            guard abs(a.midY - b.midY) < h, b.minX > a.maxX, b.minX - a.maxX < 2 * h,
                  String(String.UnicodeScalarView(t.compactMap(UnicodeScalar.init))).range(of: #"^\p{L}*\d+(\.\d+)*[.:]$"#, options: .regularExpression) != nil else { return false }
            return !(printed[own].map { t.starts(with: $0) || own < next && $0.reversed().starts(with: t.reversed()) } ?? false)
        }
        let chance = rs.indices.map { r in
            isLabel(r) || !rescued.contains(r) && !found.contains(r)
                && rs[r].glyphs.filter(held.contains).count * 2 < rs[r].glyphs.filter { !g[$0].scalars.isEmpty }.count
                && !(runLine[r].map { printed[$0] == rs[r].glyphs.flatMap { g[$0].scalars } } ?? false)
        }
        let filled: [Int?] = runLine.indices.map { r in
            if !chance[r], let l = runLine[r] { return l }
            let order = runLine.indices.filter { $0 != r && abs($0 - r) <= 12 }
                .sorted { (abs($0 - r), $0 < r ? 1 : 0) < (abs($1 - r), $1 < r ? 1 : 0) }
            for q in order {
                guard !chance[q], let l = runLine[q] else { continue }
                let a = rs[r].rect, b = rs[q].rect
                let h = max(a.height, b.height), gap = max(a.minX - b.maxX, b.minX - a.maxX)
                if abs(a.midY - b.midY) < h, runLine[r] == nil || rs[r].glyphs.count > 1 || gap < 2 * h { return l }
            }
            // Letters matched by chance with nothing beside them say less than SyncTeX does.
            return rs[r].glyphs.count > 3 ? nil : runLine[r]
        }

        // 3. Per glyph.
        var out = [Int?](repeating: nil, count: g.count)
        for (r, run) in rs.enumerated() {
            // An unmatched glyph goes with the matched one before it (the first: after it), unless
            // that one matched by chance.
            var beside = run.glyphs.first { glyphLine[$0] != nil }.flatMap { held.contains($0) ? glyphLine[$0] : nil }
            for k in run.glyphs {
                if !chance[r], let second = second[r], k >= second.start { out[k] = second.line; continue }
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

    /// How often each character and each pair of neighbours occurs in a text.
    struct Profile {
        var uni: [UInt32: Int] = [:], bi: [UInt64: Int] = [:]
        let count: Int
        init(_ s: [UInt32]) {
            count = s.count
            for u in s { uni[u, default: 0] += 1 }
            for (a, b) in zip(s, s.dropFirst()) { bi[UInt64(a) << 32 | UInt64(b), default: 0] += 1 }
        }
    }

    /// How well a PDF fragment t is explained by a source line, in [0, 1]:
    /// 0.35 · (shared characters)/|t| + 0.65 · (shared pairs)/(|t| − 1), multisets.
    static func similarity(_ t: Profile, _ line: Profile) -> Double {
        guard t.count > 0, line.count > 0 else { return 0 }
        let u = Double(t.uni.reduce(0) { $0 + min($1.value, line.uni[$1.key] ?? 0) }) / Double(t.count)
        guard t.count > 1 else { return u }
        let b = Double(t.bi.reduce(0) { $0 + min($1.value, line.bi[$1.key] ?? 0) }) / Double(t.count - 1)
        return 0.35 * u + 0.65 * b
    }

    // MARK: Which source lines can appear on a page

    /// The line of the command that prints the title.
    static func titleLine(_ lines: [String]) -> Int? {
        lines.firstIndex {
            $0.contains("title") && $0.range(of: #"\\(maketitle\b|titlepage\b|begin\{titlepage\})"#, options: .regularExpression) != nil
        }.map { $0 + 1 }
    }

    /// The line TeX has read by the time it carries out a command at the end of `line`, looking for
    /// what follows it: the next one with anything on it but a comment. SyncTeX credits the command to it.
    static func lineRead(after line: Int, in lines: [String]) -> Int {
        lines.indices.dropFirst(line).first { !lines[$0].allSatisfy(\.isWhitespace) }.map { $0 + 1 } ?? line
    }

    /// A pattern for the commands `names` (alternatives), or for `other`.
    static func command(_ names: String, or other: String? = nil) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"\\(?:"# + names + #")(?![A-Za-z@])"# + (other.map { "|" + $0 } ?? ""))
    }

    /// The commands whose arguments the title prints, in the usual classes.
    private static let titleNames = "title|subtitle|author|date|address|curraddr|email|urladdr|affiliation|altaffiliation|affil|"
        + "institute|institution|thanks|dedicatory|dedication|keywords|subjclass|abstract|collaboration|homepage|preprint|pacs|logo|"
        + "titlehead|subject|publishers"
    private static let titleParts = command(titleNames)

    /// The commands whose arguments pages print at their head or foot or a class prints elsewhere:
    /// what the title says, the headings, and what is set for every page.
    private static let repeating = command(titleNames + "|part|chapter|(?:sub){0,2}section|markboth|markright|[lcr](?:head|foot)|fancy(?:head|foot|hf)|[io](?:head|foot)")

    private static let addresses = command("address|curraddr|email|urladdr")
    private static let amsClass = try! NSRegularExpression(pattern: #"\\documentclass\s*(?:\[[^\]]*\])?\s*\{ams(?:art|book|proc)\}"#)

    /// The lines of the authors' addresses, if the class prints them where the document ends and
    /// that is among `numbers`.
    static func closingLines(_ manuscript: Manuscript, _ numbers: IndexSet) -> [SourceLine] {
        guard let end = manuscript.environments.first(where: { $0.name == "document" })?.end, numbers.contains(end),
              manuscript.lines.prefix(50).contains(where: { amsClass.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }) else { return [] }
        return IndexSet(manuscript.commands(addresses).flatMap(\.lines)).subtracting(numbers)
            .compactMap { SourceLine($0, manuscript.lines[$0 - 1], manuscript.context) }
    }

    private static let numbering = command("thepage")

    /// The lines of `manuscript` that can print on any page, their short forms in brackets included.
    static func repeatedLines(_ manuscript: Manuscript) -> [SourceLine] {
        IndexSet(manuscript.commands(repeating).flatMap(\.lines) + manuscript.lines(with: numbering)).compactMap { n in
            let line = manuscript.lines[n - 1].replacingOccurrences(of: "[", with: "{").replacingOccurrences(of: "]", with: "}")
            return SourceLine(n, line, manuscript.context)
        }
    }

    /// The candidate lines `numbers` of `manuscript`, rendered; for a page with the title on it, by
    /// the command on line `title`, first what the lines before that declare (\title, \author, \date,
    /// …): in the preamble, those commands' lines alone, since the rest of it prints nothing.
    static func sourceLines(_ manuscript: Manuscript, _ numbers: IndexSet, title: Int?) -> [SourceLine] {
        var numbers = numbers
        if let title {
            let begin = (manuscript.lines.firstIndex { $0.contains("\\begin{document}") } ?? 0) + 1
            numbers.formUnion(IndexSet(manuscript.commands(titleParts).flatMap(\.lines)).filteredIndexSet { $0 < title })
            if begin < title { numbers.insert(integersIn: begin...title) }
        }
        return numbers.compactMap { SourceLine($0, manuscript.lines[$0 - 1], manuscript.context) }
    }
}

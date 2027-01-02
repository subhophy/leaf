import Foundation

/// Characters outside Unicode's first plane, such as 𝔸 and emoji. Overleaf's editor can't hold them
/// (see `OverleafDoc.edits`), so Leaf can write them so that TeX reads the same: a mathematical letter as its
/// command, any other character by its number in TeX's own notation, which TeX takes for the character itself.
enum RareCharacters {
    /// The first of them in `text`.
    static func first(in text: String) -> String? { text.unicodeScalars.first { $0.value > 0xFFFF }.map(String.init) }

    /// Whether `data` is a LaTeX file with such a character: Overleaf would take it, but not open it in its editor.
    static func areIn(_ data: Data, of path: String) -> Bool {
        TeXFile.extensions.contains((path as NSString).pathExtension.lowercased()) && String(data: data, encoding: .utf8).flatMap(first) != nil
    }

    /// `text` with each of them written in ASCII, and the first one so written; nil if it has none, or one that stands
    /// where TeX prints what it finds (`\verb`). `isUnicode`: TeX reads characters (XeLaTeX, LuaLaTeX), not their bytes.
    static func written(_ text: String, isUnicode: Bool) -> (text: String, example: (character: String, written: String))? {
        let source = text as NSString, verbatim = inlineVerbatim(source)
        var pieces: [(range: NSRange, new: String)] = []
        /// Write those of `list`, a group's inside or the whole text, that TeX reads; false if one can't be written.
        func write(_ list: [TeXAtom], isName: Bool) -> Bool {
            var isArgument = false, takesName = false, afterGroup = false       // the next atom: what the last command makes of it
            for (k, a) in list.enumerated() {
                if afterGroup, !a.isGroup { takesName = false }
                afterGroup = a.isGroup
                switch a.kind {
                case .opaque:
                    if first(in: source.substring(with: a.range)) != nil { return false }
                case .group(let inside):
                    if !write(inside, isName: isName || takesName) { return false }
                case .command(let name):
                    isArgument = TeXAtom.endsInControlWord("\\" + name) && !name.contains(":")
                    takesName = names.contains(name) || name.hasSuffix("ref") || name.contains("cite")
                case .char(let c) where UTF16.isTrailSurrogate(c): break             // went with the one before it
                case .char(let c) where UTF16.isLeadSurrogate(c):
                    let range = NSRange(location: a.range.location, length: 2), c = source.substring(with: range).unicodeScalars.first!
                    guard !verbatim.contains(where: { NSLocationInRange(range.location, $0) }) else { return false }
                    var new: String
                    if !isName, let command = command(c) { new = a.math ? command : "\\ensuremath{\(command)}" }
                    else if isUnicode { new = String(format: "^^^^^^%06x", c.value) }
                    else { new = String(c).utf8.map { String(format: "^^%02x", $0) }.joined() }
                    // Braces where it may be all that a command, ^ or _ takes; a space where a letter would join its name.
                    if isArgument, a.math || !a.spaced { new = "{\(new)}" }
                    else if TeXAtom.endsInControlWord(new), k + 2 < list.count, case .char(let n) = list[k + 2].kind, !list[k + 2].spaced, TeXChar.isLetter(n) { new += " " }
                    pieces.append((range, new))
                case .char(let c): isArgument = a.math && (c == 94 || c == 95)
                }
            }
            return true
        }
        guard write(TeXAtom.read(text), isName: false) else { return nil }
        // The others stand in comments, which TeX doesn't read.
        let read = Set(pieces.map(\.range.location))
        var at = 0
        for c in text.unicodeScalars {
            let range = NSRange(location: at, length: UTF16.width(c))
            if range.length == 2, !read.contains(at) { pieces.append((range, command(c) ?? "U+" + String(c.value, radix: 16, uppercase: true))) }
            at += range.length
        }
        guard let example = pieces.first else { return nil }
        let new = NSMutableString(string: text)
        for p in pieces.sorted(by: { $0.range.location > $1.range.location }) { new.replaceCharacters(in: p.range, with: p.new) }
        return (new as String, (source.substring(with: example.range), example.new))
    }

    /// Commands that take a name, not text (as do all the \…ref and \…cite…).
    private static let names: Set<String> = ["label", "bibitem", "input", "include", "includegraphics", "graphicspath", "includepdf", "hyperlink", "hypertarget",
                                             "usepackage", "bibliography", "addbibresource", "lstinputlisting", "verbatiminput", "newunicodechar"]

    /// `\verb` and its like, and web addresses, here or in a .bib file.
    private static func inlineVerbatim(_ text: NSString) -> [NSRange] {
        let verb = try! NSRegularExpression(pattern: #"\\(?:[vV]erb|url|path|href|lstinline|mintinline(?:\[[^\]]*\])?\{[^}]*\})\*?(?:\[[^\]]*\])?(?:\{[^}\n]*\}|([^A-Za-z\s*{\[])[^\n]*?\1)"#
            + #"|\b(?:url|doi|eprint|file)\s*=\s*(?:\{[^}]*\}|"[^"]*")"#, options: .caseInsensitive)
        return verb.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range)
    }

    // MARK: Mathematical letters

    /// The command that typesets a mathematical letter, digit or sign in math, by its Unicode name,
    /// such as MATHEMATICAL BOLD ITALIC SMALL ALPHA. nil if LaTeX's usual fonts don't have it.
    static func command(_ c: Unicode.Scalar) -> String? {
        guard let name = c.properties.name, name.hasPrefix("MATHEMATICAL ") else { return nil }
        let words = name.split(separator: " ").dropFirst().map(String.init)
        let font = words.prefix { fonts.contains($0) }, sign = words.dropFirst(font.count).joined(separator: " ").lowercased()
        let isCapital = sign.hasPrefix("capital "), isSmall = sign.hasPrefix("small ")
        let rest = sign.split(separator: " ", maxSplits: isCapital || isSmall ? 1 : 0).last.map(String.init) ?? ""
        enum Sign { case letter, digit, greek, capitalGreek, other }
        let kind: Sign, base: String
        if sign.hasPrefix("digit "), let n = c.properties.numericValue { (kind, base) = (.digit, "\(Int(n))") }
        else if let other = others[rest] { (kind, base) = (.other, other) }
        else if rest.count == 1 { (kind, base) = (.letter, isCapital ? rest.uppercased() : rest) }
        else if let latin = isCapital ? latinCapitals[rest] : rest == "omicron" ? "o" : nil { (kind, base) = (.letter, latin) }
        else if isCapital, rest.hasSuffix(" symbol") || greek.contains(rest) {          // (only Θ has a second capital)
            (kind, base) = (.capitalGreek, "\\" + (rest == "lamda" ? "lambda" : rest).replacingOccurrences(of: " symbol", with: "").capitalized)
        } else if greek.contains(rest) { (kind, base) = (.greek, "\\" + (variants[rest] ?? rest)) }
        else { return nil }

        switch (font.joined(separator: " "), kind) {
        case ("ITALIC", .capitalGreek): return "\\mathit{\(base)}"
        case ("ITALIC", _): return base
        case ("BOLD", .letter), ("BOLD", .digit), ("BOLD", .capitalGreek): return "\\mathbf{\(base)}"
        case ("BOLD ITALIC", .capitalGreek): return "\\boldsymbol{\\mathit{\(base)}}"
        case ("BOLD", _), ("BOLD ITALIC", _): return "\\boldsymbol{\(base)}"
        // The calligraphic font has capitals only.
        case ("SCRIPT", .letter) where isCapital: return "\\mathcal{\(base)}"
        case ("BOLD SCRIPT", .letter) where isCapital: return "\\boldsymbol{\\mathcal{\(base)}}"
        case ("FRAKTUR", .letter): return "\\mathfrak{\(base)}"
        case ("BOLD FRAKTUR", .letter): return "\\boldsymbol{\\mathfrak{\(base)}}"
        // So has the double-struck one, but for a k; the 1 is in a font of its own.
        case ("DOUBLE-STRUCK", .letter) where isCapital: return "\\mathbb{\(base)}"
        case ("DOUBLE-STRUCK", .letter) where base == "k": return "\\Bbbk"
        case ("DOUBLE-STRUCK", .digit) where base == "1": return "\\mathds{1}"
        case ("SANS-SERIF", .letter), ("SANS-SERIF", .digit): return "\\mathsf{\(base)}"
        case ("SANS-SERIF BOLD", .letter), ("SANS-SERIF BOLD", .digit): return "\\boldsymbol{\\mathsf{\(base)}}"
        case ("MONOSPACE", .letter), ("MONOSPACE", .digit): return "\\mathtt{\(base)}"
        default: return nil
        }
    }

    private static let fonts: Set<String> = ["BOLD", "ITALIC", "SCRIPT", "FRAKTUR", "DOUBLE-STRUCK", "SANS-SERIF", "MONOSPACE"]
    private static let others = ["nabla": "\\nabla", "partial differential": "\\partial", "dotless i": "\\imath", "dotless j": "\\jmath"]
    /// Greek capitals that LaTeX has no command for, as they look like Latin ones.
    private static let latinCapitals = ["alpha": "A", "beta": "B", "epsilon": "E", "zeta": "Z", "eta": "H", "iota": "I", "kappa": "K", "mu": "M", "nu": "N",
                                        "omicron": "O", "rho": "P", "tau": "T", "chi": "X"]
    private static let greek: Set<String> = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lamda", "mu", "nu", "xi", "pi", "rho",
                                             "sigma", "final sigma", "tau", "upsilon", "phi", "chi", "psi", "omega", "epsilon symbol", "theta symbol", "kappa symbol",
                                             "phi symbol", "rho symbol", "pi symbol"]
    /// Small ones whose command isn't their Unicode name. Unicode's plain epsilon and phi are LaTeX's variants.
    private static let variants = ["lamda": "lambda", "epsilon": "varepsilon", "epsilon symbol": "epsilon", "phi": "varphi", "phi symbol": "phi", "final sigma": "varsigma",
                                   "theta symbol": "vartheta", "kappa symbol": "varkappa", "rho symbol": "varrho", "pi symbol": "varpi"]
}

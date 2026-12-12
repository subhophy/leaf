import Foundation

/// LaTeX read as TeX reads it, one level up from characters: control sequences, characters and
/// braced groups (whose children are atoms again). Spaces TeX ignores (in math, after a control
/// word) are no atoms but mark the next atom `spaced`; spaces it keeps (in text) are one atom.
/// Two atoms are equal when TeX would read them alike, wherever they stand.
struct TeXAtom: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case command(String)
        case char(UInt16)
        case group([TeXAtom])
        /// Text TeX doesn't read as LaTeX here (a verbatim environment): equal to nothing.
        case opaque
    }

    var kind: Kind
    /// Where it is in the source; a group's includes its braces.
    var range: NSRange
    /// Ignored white space came before it.
    var spaced = false
    /// It stands in math.
    var math = false
    /// A group the text ends inside, before its `}`.
    var isOpen = false

    static func == (a: TeXAtom, b: TeXAtom) -> Bool {
        if case .opaque = a.kind { return false }
        return a.kind == b.kind
    }

    var isGroup: Bool { if case .group = kind { return true } else { return false } }
    var children: [TeXAtom] { if case .group(let c) = kind { return c } else { return [] } }
    var command: String? { if case .command(let n) = kind { return n } else { return nil } }
    /// A group's inside, without its braces.
    var inner: NSRange { isGroup ? NSRange(location: range.location + 1, length: max(range.length - 2, 0)) : range }

    // MARK: Reading

    /// The atoms of `text`, comments left out.
    static func read(_ text: String) -> [TeXAtom] {
        var reader = Reader(Array(TeXChar.uncommented(text).utf16))
        return reader.list(until: nil)
    }

    /// Environments whose insides are typeset as math, and those not read as LaTeX at all.
    static let mathEnvironments: Set<String> = ["equation", "align", "gather", "multline", "flalign", "alignat",
                                                "eqnarray", "displaymath", "math", "dmath"]
    static let verbatimEnvironments: Set<String> = ["verbatim", "Verbatim", "lstlisting", "minted", "comment"]
    /// Commands whose argument is text, even in math.
    static let textCommands: Set<String> = ["text", "textrm", "textit", "textbf", "textsf", "texttt", "textup",
                                            "emph", "mbox", "hbox", "intertext"]
    /// Commands that define a command: their name and body are no ordinary text.
    static let definers: Set<String> = ["def", "edef", "gdef", "xdef", "newcommand", "renewcommand", "providecommand",
                                        "DeclareRobustCommand", "NewDocumentCommand", "RenewDocumentCommand",
                                        "ProvideDocumentCommand", "DeclareDocumentCommand", "DeclareMathOperator",
                                        "DeclarePairedDelimiter", "newenvironment", "renewenvironment", "let"]

    private struct Reader {
        let u: [UInt16]
        var i = 0
        var math = false
        /// Whether the last list read ended at its `}` (not at the end of the text).
        var closed = false
        init(_ u: [UInt16]) { self.u = u }

        static func isSpace(_ c: UInt16) -> Bool { c == TeXChar.space || c == TeXChar.tab || c == TeXChar.newline || c == 13 }

        /// Atoms up to the matching `}` (or the end), which is consumed.
        mutating func list(until close: UInt16?) -> [TeXAtom] {
            var out: [TeXAtom] = []
            var spaced = false
            while i < u.count {
                let c = u[i], start = i
                if Self.isSpace(c) {
                    var newlines = 0
                    while i < u.count, Self.isSpace(u[i]) { if u[i] == TeXChar.newline { newlines += 1 }; i += 1 }
                    let afterWord = out.last.map { Self.isWord($0) } ?? false
                    if newlines >= 2 {
                        out.append(TeXAtom(kind: .command("par"), range: NSRange(location: start, length: i - start), math: math))
                    } else if math || afterWord || out.isEmpty || i >= u.count || u[i] == close {
                        spaced = true
                    } else {
                        out.append(TeXAtom(kind: .char(TeXChar.space), range: NSRange(location: start, length: i - start)))
                    }
                    continue
                }
                if c == close { i += 1; closed = true; return out }
                var atom: TeXAtom
                switch c {
                case TeXChar.openBrace:
                    i += 1
                    let textArgument = out.last?.command.map { TeXAtom.textCommands.contains($0) } ?? false
                    let outer = math
                    if textArgument { math = false }
                    let children = list(until: TeXChar.closeBrace)
                    math = outer
                    atom = TeXAtom(kind: .group(children), range: NSRange(location: start, length: i - start))
                    atom.isOpen = !closed
                case TeXChar.backslash where i + 1 < u.count:
                    i += 1
                    if TeXChar.isLetter(u[i]) {
                        while i < u.count, TeXChar.isLetter(u[i]) { i += 1 }
                    } else {
                        i += 1
                    }
                    let name = String(decoding: u[(start + 1)..<i], as: UTF16.self)
                    atom = TeXAtom(kind: .command(name), range: NSRange(location: start, length: i - start))
                    switch name {
                    case "(", "[": math = true
                    case ")", "]": math = false
                    case "begin", "end": atom = environment(atom, opening: name == "begin")
                    default: break
                    }
                case TeXChar.dollar:
                    i += 1
                    if i < u.count, u[i] == TeXChar.dollar { i += 1 }        // $$ is one switch
                    atom = TeXAtom(kind: .char(TeXChar.dollar), range: NSRange(location: start, length: i - start))
                    math.toggle()
                default:
                    i += 1
                    atom = TeXAtom(kind: .char(c), range: NSRange(location: start, length: 1))
                }
                atom.spaced = spaced
                atom.math = atom.math || math
                spaced = false
                out.append(atom)
            }
            closed = false
            return out
        }

        /// `\begin{name}` or `\end{name}` as one atom, switching math on or off; a verbatim
        /// environment's whole body is one opaque atom.
        private mutating func environment(_ command: TeXAtom, opening: Bool) -> TeXAtom {
            var j = i
            while j < u.count, Self.isSpace(u[j]) { j += 1 }
            guard j < u.count, u[j] == TeXChar.openBrace,
                  let close = u[j...].firstIndex(of: TeXChar.closeBrace) else { return command }
            let name = String(decoding: u[(j + 1)..<close], as: UTF16.self)
            let base = name.hasSuffix("*") ? String(name.dropLast()) : name
            i = close + 1
            let range = NSRange(location: command.range.location, length: i - command.range.location)
            if TeXAtom.mathEnvironments.contains(base) { math = opening }
            if opening, TeXAtom.verbatimEnvironments.contains(base) {
                let end = Array("\\end{\(name)}".utf16)
                var k = i
                while k + end.count <= u.count, !u[k..<(k + end.count)].elementsEqual(end) { k += 1 }
                i = min(k + end.count, u.count)
                return TeXAtom(kind: .opaque, range: NSRange(location: range.location, length: i - range.location))
            }
            let word = (opening ? "begin:" : "end:") + name
            return TeXAtom(kind: .command(word), range: range)
        }

        /// A control word (a name of letters), after which TeX skips spaces.
        static func isWord(_ a: TeXAtom) -> Bool {
            guard let n = a.command, let f = n.utf16.first else { return false }
            return TeXChar.isLetter(f) && !n.contains(":")
        }
    }

    // MARK: Writing

    /// The atoms as LaTeX: one space where white space stood, and one wherever a control word
    /// would otherwise run into a letter.
    static func text(_ atoms: [TeXAtom], in source: NSString) -> String {
        var out = ""
        for a in atoms { append(a.spaced ? " " : "", to: &out); append(text(a, in: source), to: &out) }
        return out
    }

    static func text(_ a: TeXAtom, in source: NSString) -> String {
        switch a.kind {
        case .group(let c): return "{" + text(c, in: source) + "}"
        case .char(TeXChar.space): return " "
        default: return source.substring(with: a.range)
        }
    }

    /// `piece` added to `out`, with a space between where a control word would swallow a letter.
    static func append(_ piece: String, to out: inout String) {
        if let f = piece.utf16.first, TeXChar.isLetter(f), endsInControlWord(out) { out += " " }
        out += piece
    }

    static func endsInControlWord(_ s: String) -> Bool {
        let u = Array(s.utf16)
        var k = u.count
        while k > 0, TeXChar.isLetter(u[k - 1]) { k -= 1 }
        return k < u.count && k > 0 && u[k - 1] == TeXChar.backslash && (k < 2 || u[k - 2] != TeXChar.backslash)
    }

    /// How many atoms there are, counting those inside groups.
    static func size(_ atoms: [TeXAtom]) -> Int { atoms.reduce(0) { $0 + 1 + size($1.children) } }

    // MARK: Places

    /// Every list of atoms side by side (the top level and each group's inside), skipping the
    /// names and bodies of definitions.
    static func lists(_ atoms: [TeXAtom]) -> [[TeXAtom]] {
        var out: [[TeXAtom]] = []
        func walk(_ list: [TeXAtom]) {
            var kept: [TeXAtom] = [], k = 0
            while k < list.count {
                let a = list[k]
                if let n = a.command, definers.contains(n) {
                    // Up to the end of the body: the first group that isn't just the new name.
                    var j = k + 1
                    while j < list.count {
                        let c = list[j].children
                        if list[j].isGroup && !(c.count == 1 && c[0].command != nil) { break }
                        j += 1
                    }
                    kept.append(TeXAtom(kind: .opaque, range: a.range))   // keeps neighbours apart
                    k = j + 1
                    continue
                }
                if a.isGroup { walk(a.children) }
                kept.append(a)
                k += 1
            }
            out.append(kept)
        }
        walk(atoms)
        return out
    }

    /// The run of atoms that `range` covers exactly, at the deepest level that holds it whole;
    /// nil if it cuts through one.
    static func run(_ atoms: [TeXAtom], covering range: NSRange) -> [TeXAtom]? {
        if let g = atoms.first(where: { $0.isGroup && NSLocationInRange(range.location, $0.inner)
                                       && NSMaxRange(range) <= NSMaxRange($0.inner) }) {
            return run(g.children, covering: range)
        }
        let inside = atoms.filter { NSIntersectionRange($0.range, range).length > 0 }
        guard let first = inside.first, let last = inside.last, first.range.location == range.location,
              NSMaxRange(last.range) == NSMaxRange(range) else { return nil }
        var run = inside
        run[0].spaced = false
        return run
    }
}

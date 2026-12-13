import Foundation

/// Promote to Macro: the logic, with no UI. A selection of LaTeX becomes a command; the parts
/// that differ among the copies chosen to share it become its arguments. That pattern is the
/// copies' least general generalisation (Plotkin 1970): the most specific LaTeX that each copy is
/// an instance of, unique up to naming the arguments. Two places share an argument exactly when
/// they hold the same text in every copy.
enum Promote {

    /// Whether a file is a LaTeX source, where macros are found and defined.
    static func isSource(_ path: String) -> Bool {
        ["tex", "sty", "cls"].contains((path as NSString).pathExtension.lowercased())
    }

    /// A text the project holds: a file's path in it and its contents.
    struct Source: Sendable {
        let file: String
        let text: String
        var ns: NSString { text as NSString }
    }

    /// A place a piece of LaTeX stands: its source and the atoms there.
    struct Place: Sendable {
        let source: Source
        let atoms: [TeXAtom]
        var range: NSRange {
            guard let a = atoms.first, let b = atoms.last else { return NSRange(location: 0, length: 0) }
            return NSRange(location: a.range.location, length: NSMaxRange(b.range) - a.range.location)
        }
    }

    /// Another place in the project like the selection, and how many arguments it adds to it.
    struct Copy: Identifiable, Sendable {
        let id: Int
        let place: Place
        let line: Int
        let extra: Int
        var snippet: String {
            let s = place.source.ns.substring(with: place.range).split(whereSeparator: \.isNewline).joined(separator: " ")
            return s.count > 60 ? String(s.prefix(59)) + "…" : s
        }
    }

    // MARK: The pattern

    /// The selection with some parts made arguments, and where each part stands in every copy
    /// (the selection is copy 0).
    struct Pattern {
        indirect enum Piece {
            case literal(TeXAtom, [NSRange])
            case group(TeXAtom, [Piece], [NSRange])
            case slot(Slot)
        }
        struct Slot {
            var spaced: Bool
            /// What each copy puts in the argument, and the stretch of it the argument takes.
            var runs: [NSRange], extents: [NSRange]
            /// It takes one whole group in every copy: the body keeps the braces, `{#1}`.
            var wholeGroup: Bool
        }

        var pieces: [Piece]
        var places: [Place]

        init(_ selection: Place) {
            func piece(_ a: TeXAtom) -> Piece { a.isGroup ? .group(a, a.children.map(piece), [a.range]) : .literal(a, [a.range]) }
            pieces = selection.atoms.map(piece)
            places = [selection]
        }

        /// The pattern of these copies and `place`, or nil if `place` can't be one (it would need
        /// an empty argument, or more than nine).
        func adding(_ place: Place) -> Pattern? {
            guard let p = Self.align(pieces, place.atoms) else { return nil }
            var next = self
            next.pieces = p
            next.places.append(place)
            return next.arguments.count <= 9 ? next : nil
        }

        /// What the part starting at `start` in the selection holds in every copy, whitespace
        /// aside: parts alike in all of them share an argument.
        func key(at start: Int) -> String? {
            var found: String?
            func walk(_ list: [Piece]) {
                for p in list where found == nil {
                    switch p {
                    case .literal(_, let rs): if rs[0].location == start { found = key(rs) }
                    case .group(_, let kids, let rs): if rs[0].location == start { found = key(rs.map(Self.inside)) } else { walk(kids) }
                    case .slot(let s): if s.extents[0].location == start { found = key(s) }
                    }
                }
            }
            walk(pieces)
            return found
        }

        private static func inside(_ r: NSRange) -> NSRange { NSRange(location: r.location + 1, length: max(r.length - 2, 0)) }

        /// The selection's parts at `starts` (where they begin in the selection) made arguments
        /// too, with every part that holds the same in every copy.
        func forcing(_ starts: Set<Int>) -> Pattern {
            let keys = Set(starts.compactMap { key(at: $0) })
            func walk(_ list: [Piece]) -> [Piece] {
                list.map { p in
                    switch p {
                    case .literal(let a, let rs) where keys.contains(key(rs)):
                        return .slot(Slot(spaced: a.spaced, runs: rs, extents: rs, wholeGroup: false))
                    case .group(let a, _, let rs) where keys.contains(key(rs.map(Self.inside))):
                        let inner = rs.map { NSRange(location: $0.location + 1, length: max($0.length - 2, 0)) }
                        return .slot(Slot(spaced: a.spaced, runs: inner, extents: rs, wholeGroup: true))
                    case .group(let a, let kids, let rs): return .group(a, walk(kids), rs)
                    default: return p
                    }
                }
            }
            var next = self
            next.pieces = walk(pieces)
            return next
        }

        // MARK: Arguments

        /// Each argument's text in every copy, whitespace aside, in the order they first appear.
        var arguments: [String] {
            var keys: [String] = []
            visitSlots { s in let k = key(s); if !keys.contains(k) { keys.append(k) } }
            return keys
        }

        private func key(_ s: Slot) -> String { key(s.runs) }

        private func key(_ runs: [NSRange]) -> String {
            zip(places, runs).map { place, r in
                place.source.ns.substring(with: r).filter { !$0.isWhitespace }
            }.joined(separator: "\u{1}")
        }

        private func visitSlots(_ body: (Slot) -> Void) { Self.visit(pieces, body) }

        private static func visit(_ list: [Piece], _ body: (Slot) -> Void) {
            for p in list {
                switch p {
                case .slot(let s): body(s)
                case .group(_, let kids, _): visit(kids, body)
                case .literal: break
                }
            }
        }

        /// The definition's body: the selection, with `#1`, `#2`, … for the arguments.
        var body: String {
            let keys = arguments, source = places[0].source.ns
            func text(_ list: [Piece]) -> String {
                var out = ""
                for p in list {
                    switch p {
                    case .literal(let a, _):
                        TeXAtom.append(a.spaced ? " " : "", to: &out)
                        TeXAtom.append(TeXAtom.text(a, in: source), to: &out)
                    case .group(let a, let kids, _):
                        TeXAtom.append(a.spaced ? " " : "", to: &out)
                        out += "{" + text(kids) + "}"
                    case .slot(let s):
                        if s.spaced { out += " " }
                        let n = "#\((keys.firstIndex(of: key(s)) ?? 0) + 1)"
                        out += s.wholeGroup ? "{\(n)}" : n
                    }
                }
                return out
            }
            return text(pieces)
        }

        /// What copy `i` becomes: `\name{…}{…}`, each argument as that copy wrote it.
        func call(_ name: String, copy i: Int) -> String {
            var firsts: [String: NSRange] = [:]
            visitSlots { s in let k = key(s); if firsts[k] == nil { firsts[k] = s.runs[i] } }
            let ns = places[i].source.ns
            let args = arguments.map { "{" + ns.substring(with: firsts[$0]!).trimmingCharacters(in: .whitespacesAndNewlines) + "}" }
            guard args.isEmpty else { return "\\" + name + args.joined() }
            // A control word takes the letters after it into its name and the spaces after it away.
            let end = NSMaxRange(places[i].range)
            let next = end < ns.length ? ns.character(at: end) : 0
            if TeXChar.isLetter(next) { return "\\" + name + " " }
            if next == TeXChar.space || next == TeXChar.newline, !(places[i].atoms.last?.math ?? true) { return "\\" + name + "{}" }
            return "\\" + name
        }

        /// The selection's parts as the card shows them, each with where it starts in the
        /// selection and whether it is an argument (with its number).
        enum Token { case text(String, start: Int?), argument(Int, start: Int?, forced: Bool) }
        func tokens(forced: Set<Int>) -> [Token] {
            let keys = arguments, source = places[0].source.ns
            let forcedKeys = Set(forced.compactMap { key(at: $0) })
            var out: [Token] = []
            func walk(_ list: [Piece]) {
                for p in list {
                    switch p {
                    case .literal(let a, let rs):
                        out.append(.text((a.spaced ? " " : "") + TeXAtom.text(a, in: source), start: rs[0].location))
                    case .group(let a, let kids, let rs):
                        out.append(.text((a.spaced ? " " : "") + "{", start: rs[0].location))
                        walk(kids)
                        out.append(.text("}", start: nil))
                    case .slot(let s):
                        let n = (keys.firstIndex(of: key(s)) ?? 0) + 1
                        let start = s.extents[0].location
                        if s.spaced { out.append(.text(" ", start: nil)) }
                        out.append(.argument(n, start: start, forced: forcedKeys.contains(key(s))))
                    }
                }
            }
            walk(pieces)
            return out
        }

        // MARK: Alignment

        private static func extent(_ p: Piece) -> [NSRange] {
            switch p {
            case .literal(_, let rs), .group(_, _, let rs): return rs
            case .slot(let s): return s.extents
            }
        }

        private static func spaced(_ p: Piece) -> Bool {
            switch p {
            case .literal(let a, _), .group(let a, _, _): return a.spaced
            case .slot(let s): return s.spaced
            }
        }

        private static func isGroup(_ p: Piece) -> Bool {
            switch p {
            case .group: return true
            case .slot(let s): return s.wholeGroup
            case .literal: return false
            }
        }

        private static func union(_ a: NSRange, _ b: NSRange) -> NSRange {
            NSRange(location: a.location, length: NSMaxRange(b) - a.location)
        }

        /// Whether a stretch could be an argument: every \\left in it has its \\right, every
        /// \\begin its \\end (as every { has its }).
        private static func balanced<S: Sequence>(_ atoms: S) -> Bool where S.Element == TeXAtom {
            var delimiters = 0, environments = 0
            for a in atoms {
                guard let c = a.command else { continue }
                if c == "left" { delimiters += 1 } else if c == "right" { delimiters -= 1 }
                if c.hasPrefix("begin:") { environments += 1 } else if c.hasPrefix("end:") { environments -= 1 }
                if delimiters < 0 || environments < 0 { return false }
            }
            return delimiters == 0 && environments == 0
        }

        private static func literals(_ pieces: ArraySlice<Piece>) -> [TeXAtom] {
            pieces.compactMap { if case .literal(let a, _) = $0 { return a } else { return nil } }
        }

        /// The argument that takes `pieces` in the copies so far and `atoms` in the new one.
        private static func slot(_ pieces: ArraySlice<Piece>, _ atoms: ArraySlice<TeXAtom>) -> Slot {
            let first = extent(pieces.first!), last = extent(pieces.last!)
            let extents = zip(first, last).map { union($0, $1) }
            let mine = union(atoms.first!.range, atoms.last!.range)
            if pieces.count == 1, atoms.count == 1, isGroup(pieces.first!), atoms.first!.isGroup {
                let inner = { (r: NSRange) in NSRange(location: r.location + 1, length: max(r.length - 2, 0)) }
                return Slot(spaced: spaced(pieces.first!), runs: (extents + [mine]).map(inner),
                            extents: extents + [mine], wholeGroup: true)
            }
            return Slot(spaced: spaced(pieces.first!), runs: extents + [mine], extents: extents + [mine], wholeGroup: false)
        }

        /// `pieces` lined up with `atoms` (a longest common subsequence, groups matching groups and
        /// then lined up inside), each stretch between the matches made one argument.
        static func align(_ pieces: [Piece], _ atoms: [TeXAtom]) -> [Piece]? {
            let n = pieces.count, m = atoms.count
            func matches(_ p: Piece, _ a: TeXAtom) -> Bool {
                switch p {
                case .literal(let x, _): return x == a
                case .group: return a.isGroup
                case .slot: return false
                }
            }
            var lcs = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = matches(pieces[i], atoms[j]) ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
            var out: [Piece] = []
            var i = 0, j = 0, gapP = 0, gapA = 0
            func closeGap() -> Bool {
                let p = pieces[gapP..<i], a = atoms[gapA..<j]
                if p.isEmpty != a.isEmpty { return false }
                if !p.isEmpty {
                    guard balanced(a), balanced(literals(p)) else { return false }
                    out.append(.slot(slot(p, a)))
                }
                return true
            }
            while i < n && j < m {
                if matches(pieces[i], atoms[j]) && lcs[i][j] == lcs[i + 1][j + 1] + 1 {
                    guard closeGap() else { return nil }
                    switch pieces[i] {
                    case .literal(let x, let rs): out.append(.literal(x, rs + [atoms[j].range]))
                    case .group(let x, let kids, let rs):
                        if let inside = align(kids, atoms[j].children) {
                            out.append(.group(x, inside, rs + [atoms[j].range]))
                        } else {
                            out.append(.slot(slot(pieces[i...i], atoms[j...j])))
                        }
                    case .slot: break
                    }
                    i += 1; j += 1; gapP = i; gapA = j
                } else if lcs[i + 1][j] >= lcs[i][j + 1] {
                    i += 1
                } else {
                    j += 1
                }
            }
            i = n; j = m
            return closeGap() ? out : nil
        }

        /// How many of the selection's parts stay as they are.
        var kept: Int {
            func count(_ list: [Piece]) -> Int {
                list.reduce(0) { n, p in
                    switch p {
                    case .literal: return n + 1
                    case .group(_, let kids, _): return n + 1 + count(kids)
                    case .slot: return n
                    }
                }
            }
            return count(pieces)
        }
    }

    // MARK: Finding copies

    /// Where a copy may start or end: the same atom, or any group for a group.
    private static func alike(_ a: TeXAtom, _ b: TeXAtom) -> Bool { a == b || (a.isGroup && b.isGroup) }

    /// The places in `sources` like `selection` (not overlapping it): the same LaTeX, or the same
    /// with up to three parts that differ, where what stays the same is at least half of both.
    /// Exact copies first.
    static func copies(of selection: Place, in sources: [Source]) -> [Copy] {
        let sel = selection.atoms, n = sel.count
        guard let first = sel.first, let last = sel.last else { return [] }
        let fresh = Pattern(selection)
        let lengths = n > 120 ? n...n : max(1, n - n / 2)...(2 * n + 2)
        var found: [Copy] = []
        for source in sources where source.file.hasSuffix(".tex") {
            let lines = LineIndex(source.ns)
            let mine = source.file == selection.source.file ? selection.range : nil
            for list in TeXAtom.lists(TeXAtom.read(source.text)) {
                var i = 0
                while i < list.count {
                    defer { i += 1 }
                    guard Self.alike(list[i], first) else { continue }
                    var best: (end: Int, extra: Int)?
                    for length in lengths where i + length <= list.count {
                        let end = i + length - 1
                        guard Self.alike(list[end], last) else { continue }
                        let atoms = Array(list[i...end])
                        let place = Place(source: source, atoms: atoms)
                        if let mine, NSIntersectionRange(mine, place.range).length > 0 { continue }
                        guard !atoms.contains(where: { if case .opaque = $0.kind { return true } else { return false } }),
                              let p = fresh.adding(place), p.kept * 2 >= max(fresh.kept, TeXAtom.size(atoms)) else { continue }
                        let extra = p.arguments.count
                        if extra <= 3, best.map({ extra < $0.extra }) ?? true { best = (end, extra) }
                    }
                    if let best {
                        let place = Place(source: source, atoms: Array(list[i...best.end]))
                        found.append(Copy(id: found.count, place: place, line: lines.line(at: place.range.location),
                                          extra: best.extra))
                        i = best.end
                    }
                }
            }
        }
        return found.sorted { ($0.extra, $0.place.source.file, $0.line) < ($1.extra, $1.place.source.file, $1.line) }
            .enumerated().map { Copy(id: $0.offset, place: $0.element.place, line: $0.element.line, extra: $0.element.extra) }
    }

    // MARK: Definitions

    /// A command the project defines itself.
    struct Definition: Sendable {
        let name: String, file: String, arity: Int
        /// Its body as written, and the same with no white space, to compare.
        let body: String
        var key: String { body.filter { !$0.isWhitespace } }
    }

    /// The commands `source` defines with \newcommand and friends, \def and \DeclareMathOperator.
    static func definitions(in source: Source) -> [Definition] {
        let ns = source.ns
        var out: [Definition] = []
        func scan(_ list: [TeXAtom]) {
            for (k, a) in list.enumerated() {
                if a.isGroup { scan(a.children) }
                guard let definer = a.command, TeXAtom.definers.contains(definer) else { continue }
                var j = k + 1
                func char(_ c: Character) -> Bool { j < list.count && list[j].kind == .char(c.utf16.first!) }
                let starred = char("*")
                if starred { j += 1 }
                // The name: \foo or {\foo}.
                guard j < list.count else { continue }
                let name: String?
                if let n = list[j].command { name = n } else if list[j].children.count == 1 { name = list[j].children[0].command } else { name = nil }
                guard let name, TeXChar.isLetter(name.utf16.first ?? 0) else { continue }
                j += 1
                var arity = 0
                // [n] and an optional argument's default; \def's #1#2….
                while j < list.count, !list[j].isGroup {
                    if case .char(let c) = list[j].kind, (49...57).contains(c) { arity = max(arity, Int(c) - 48) }
                    j += 1
                }
                guard j < list.count else { continue }
                var body = ns.substring(with: list[j].inner)
                if definer == "DeclareMathOperator" { body = "\\operatorname" + (starred ? "*" : "") + "{" + body + "}" }
                guard ["newcommand", "renewcommand", "providecommand", "DeclareRobustCommand", "def", "gdef",
                       "DeclareMathOperator"].contains(definer) else { continue }
                out.append(Definition(name: name, file: source.file, arity: arity, body: body))
            }
        }
        scan(TeXAtom.read(source.text))
        return out
    }

    // MARK: Where a definition goes

    /// The files read before `\begin{document}`: the main file and the local files its preamble
    /// \input's or \usepackage's.
    static func preambleFiles(main: Source, in sources: [Source]) -> [String] {
        let have = Set(sources.map(\.file))
        let dir = (main.file as NSString).deletingLastPathComponent
        func local(_ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }
        var files = [main.file]
        let atoms = TeXAtom.read(main.text)
        for (k, a) in atoms.enumerated() {
            if a.command == "begin:document" { break }
            guard let c = a.command, k + 1 < atoms.count, atoms[k + 1].isGroup else { continue }
            let names = main.ns.substring(with: atoms[k + 1].inner).split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            for name in names {
                let candidates: [String]
                switch c {
                case "input": candidates = [local(name), local(name + ".tex")]
                case "usepackage", "RequirePackage": candidates = [local(name + ".sty")]
                default: candidates = []
                }
                if let f = candidates.first(where: { have.contains($0) && $0 != main.file }), !files.contains(f) { files.append(f) }
            }
        }
        return files
    }

    /// Where a new definition goes in `source`: after its last definition (in the main file, its
    /// last one before \begin{document}), else after its packages, else after its class; at the
    /// start of the next line. With the text to insert there.
    static func insertion(of definition: String, in source: Source, isMain: Bool) -> (at: Int, text: String) {
        let ns = source.ns, atoms = TeXAtom.read(source.text)
        var lastDefinition: Int?, lastPackage: Int?, documentClass: Int?
        for (k, a) in atoms.enumerated() {
            if isMain, a.command == "begin:document" { break }
            guard let c = a.command else { continue }
            // The end of the first group after it that isn't just a name.
            var j = k + 1
            while j < atoms.count, !(atoms[j].isGroup && !(atoms[j].children.count == 1 && atoms[j].children[0].command != nil)) { j += 1 }
            let end = j < atoms.count ? NSMaxRange(atoms[j].range) : NSMaxRange(a.range)
            if TeXAtom.definers.contains(c) { lastDefinition = end }
            else if c == "usepackage" || c == "RequirePackage" { lastPackage = k + 1 < atoms.count ? NSMaxRange(atoms[k + 1].range) : end }
            else if c == "documentclass" { documentClass = k + 1 < atoms.count ? NSMaxRange(atoms[k + 1].range) : end }
        }
        guard let after = lastDefinition ?? lastPackage ?? documentClass ?? (isMain ? nil : ns.length) else {
            return (0, definition + "\n")
        }
        let line = ns.lineRange(for: NSRange(location: min(after, ns.length), length: 0))
        let at = NSMaxRange(line)
        let endsLine = at > 0 && ns.character(at: at - 1) == TeXChar.newline
        return (at, (endsLine || at == 0 ? "" : "\n") + definition + "\n")
    }

    // MARK: Names

    /// Why `name` can't be the new command's name, or nil if it can.
    static func problem(with name: String, names: ProjectNames, definitions: [Definition]) -> String? {
        if name.isEmpty { return "" }
        if !name.utf16.allSatisfy({ TeXChar.isLetter($0) && $0 != 64 }) { return "Use letters only" }
        // The kernel's \@ifdefinable refuses these (ltdefns.dtx).
        if name.hasPrefix("end") { return "LaTeX doesn't allow names starting with “end”" }
        if name == "relax" { return "LaTeX doesn't allow this name" }
        if let d = definitions.first(where: { $0.name == name }) { return "Already defined in \(d.file)" }
        guard let about = names.all(.command)[name] else { return nil }
        switch about.text {
        case "": return "Already defined"
        case "TeX": return "A TeX primitive"
        case "LaTeX": return "Already a LaTeX command"
        case let origin where names.files.contains(origin): return "Already defined in \(origin)"
        case let origin: return "Already defined by the \(origin) package"
        }
    }

    /// Font commands that make one letter a symbol, with the prefix a name for it gets when the
    /// project has no habit of its own (\mathcal{H} → \cH).
    static let letterFonts = ["mathcal": "c", "mathbb": "bb", "mathfrak": "frak", "mathscr": "s", "mathsf": "sf",
                              "mathbf": "b", "boldsymbol": "bs", "bm": "bs"]

    /// `\\mathcal{H}` or `\\mathcal H`: a font command and one letter.
    static let letterInFont = #/\\([A-Za-z]+)\{?([A-Za-z])\}?/#

    /// A name for `body`, if it has an obvious one: an operator's own letters, or a letter in a
    /// font named the way the project already names such letters.
    static func suggestedName(for body: String, definitions: [Definition]) -> String {
        let plain = body.filter { !$0.isWhitespace }
        if let m = plain.wholeMatch(of: #/\\operatorname\*?\{([A-Za-z]+)\}/#) { return String(m.1) }
        guard let m = plain.wholeMatch(of: Self.letterInFont), let fallback = letterFonts[String(m.1)] else { return "" }
        let font = String(m.1), letter = String(m.2)
        // The project's habit: how its own names for such letters wrap the letter.
        var habits: [String: Int] = [:]
        for d in definitions where d.arity == 0 {
            guard let h = d.key.wholeMatch(of: Self.letterInFont), String(h.1) == font,
                  let r = d.name.range(of: String(h.2), options: .backwards) else { continue }
            habits[String(d.name[..<r.lowerBound]) + "\u{1}" + String(d.name[r.upperBound...]), default: 0] += 1
        }
        guard let habit = habits.max(by: { $0.value < $1.value })?.key else { return fallback + letter }
        let parts = habit.components(separatedBy: "\u{1}")
        return parts[0] + letter + parts[1]
    }
}

// MARK: - Typing a macro's expansion

extension Promote {
    /// A project macro's body as a pattern to recognise while it is typed: `\left\langle #1 …`.
    struct Expansion: Sendable {
        indirect enum Item: Sendable {
            case atom(TeXAtom)
            case slot(Int)
            case group([Item])
        }
        let name: String, arity: Int, body: String, file: String
        let items: [Item]

        /// Nil for a body that doesn't start with a command (there would be nothing to recognise).
        init?(_ d: Definition) {
            func items(_ atoms: [TeXAtom]) -> [Item] {
                var out: [Item] = [], k = 0
                while k < atoms.count {
                    let a = atoms[k]
                    if a.kind == .char(35), k + 1 < atoms.count, case .char(let c) = atoms[k + 1].kind, (49...57).contains(c) {
                        out.append(.slot(Int(c) - 48)); k += 2; continue
                    }
                    out.append(a.isGroup ? .group(items(a.children)) : .atom(a))
                    k += 1
                }
                return out
            }
            let parsed = items(Self.unspaced(TeXAtom.read(d.body)))
            guard case .atom(let first) = parsed.first, first.command != nil else { return nil }
            name = d.name; arity = d.arity; body = d.body; file = d.file; self.items = parsed
        }

        /// The atoms without the spaces between them: a line read on its own can't tell math
        /// (where they don't count) from text, so they are left out of the match.
        static func unspaced(_ atoms: [TeXAtom]) -> [TeXAtom] {
            atoms.compactMap { a in
                if a.kind == .char(TeXChar.space) { return nil }
                guard a.isGroup else { return a }
                var g = a
                g.kind = .group(unspaced(a.children))
                return g
            }
        }

        var first: String { if case .atom(let a) = items.first { return a.command ?? "" } else { return "" } }

        /// The arguments typed, how many of the body's parts were matched, and whether all of it was
        /// typed and the command being typed comes after it.
        typealias Found = (arguments: [Int: String], matched: Int, after: Bool)

        /// If `typed` (ending in the command name being typed, perhaps inside groups still open)
        /// is the start of this body: the arguments it already gives, and how many of the body's
        /// parts it matched.
        func match(_ typed: ArraySlice<TeXAtom>, in source: NSString) -> Found? {
            Self.prefixes(items[...], typed, [:], 0, source, top: true).max { $0.matched < $1.matched }
        }

        /// `args` with argument `k` set to `atoms`, unless it already holds something else.
        private static func bind(_ k: Int, _ atoms: ArraySlice<TeXAtom>, _ args: [Int: String], _ source: NSString) -> [Int: String]? {
            let text = TeXAtom.text(Array(atoms), in: source)
            if let had = args[k], had.filter({ !$0.isWhitespace }) != text.filter({ !$0.isWhitespace }) { return nil }
            var next = args
            next[k] = text
            return next
        }

        /// The ways all of `atoms` (the last still being typed) match the start of `items`.
        private static func prefixes(_ items: ArraySlice<Item>, _ atoms: ArraySlice<TeXAtom>, _ args: [Int: String],
                                     _ n: Int, _ source: NSString, top: Bool = false) -> [Found] {
            guard let a = atoms.first else { return [(args, n, false)] }
            guard let item = items.first else { return top && atoms.count == 1 && a.command != nil ? [(args, n, true)] : [] }
            let last = atoms.count == 1
            switch item {
            case .atom(let x):
                // The command being typed may be only the start of the body's.
                if last, let typing = a.command, let full = x.command { return full.hasPrefix(typing) ? [(args, n + 1, false)] : [] }
                return x == a ? prefixes(items.dropFirst(), atoms.dropFirst(), args, n + 1, source, top: top) : []
            case .group(let kids):
                guard a.isGroup else { return [] }
                if last && a.isOpen { return prefixes(kids[...], a.children[...], args, n + 1, source) }
                return wholes(kids[...], a.children[...], args, n + 1, source)
                    .flatMap { prefixes(items.dropFirst(), atoms.dropFirst(), $0.arguments, $0.matched, source, top: top) }
            case .slot(let k):
                // An argument takes whole atoms, never the one still being typed.
                return (1..<atoms.count).flatMap { take -> [Found] in
                    guard let next = bind(k, atoms.prefix(take), args, source) else { return [] }
                    return prefixes(items.dropFirst(), atoms.dropFirst(take), next, n, source, top: top)
                }
            }
        }

        /// The ways `atoms` (all of them complete) match all of `items`.
        private static func wholes(_ items: ArraySlice<Item>, _ atoms: ArraySlice<TeXAtom>, _ args: [Int: String],
                                   _ n: Int, _ source: NSString) -> [Found] {
            guard let item = items.first else { return atoms.isEmpty ? [(args, n, false)] : [] }
            guard let b = atoms.first else { return [] }
            switch item {
            case .atom(let x):
                return x == b ? wholes(items.dropFirst(), atoms.dropFirst(), args, n + 1, source) : []
            case .group(let kids):
                guard b.isGroup else { return [] }
                return wholes(kids[...], b.children[...], args, n + 1, source)
                    .flatMap { wholes(items.dropFirst(), atoms.dropFirst(), $0.arguments, $0.matched, source) }
            case .slot(let k):
                return (1...atoms.count).flatMap { take -> [Found] in
                    guard let next = bind(k, atoms.prefix(take), args, source) else { return [] }
                    return wholes(items.dropFirst(), atoms.dropFirst(take), next, n, source)
                }
            }
        }
    }

    /// The macros whose expansion the line is being typed as, up to `caret` (just after the
    /// letters of a command name): for each, the text to put in place of what was typed, the
    /// range it replaces, and where the caret goes in it (the first argument still empty).
    static func expansions(_ all: [String: [Expansion]], at caret: Int, in text: NSString, nameEnd: Int)
        -> [(expansion: Expansion, insert: String, range: NSRange, caret: Int, matched: Int)] {
        let line = text.lineRange(for: NSRange(location: caret, length: 0))
        let typed = text.substring(with: NSRange(location: line.location, length: caret - line.location))
        // The lists from the line's top to the innermost group still open at the caret, which
        // ends in the command being typed.
        var lists = [Expansion.unspaced(TeXAtom.read(typed))]
        while let open = lists.last?.last, open.isOpen { lists.append(open.children) }
        guard lists.last?.last?.command != nil else { return [] }
        let source = typed as NSString
        var out: [(expansion: Expansion, insert: String, range: NSRange, caret: Int, matched: Int)] = []
        for list in lists {
            for (s, a) in list.enumerated() where s + 1 < list.count {
                guard let name = a.command, let candidates = all[name] else { continue }
                for e in candidates {
                    guard let m = e.match(list[s...], in: source), m.matched >= 2 else { continue }
                    var insert = "\\" + e.name, at: Int?
                    for k in stride(from: 1, through: e.arity, by: 1) {
                        let arg = m.arguments[k]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if arg.isEmpty, at == nil { at = (insert as NSString).length + 1 }
                        insert += "{" + arg + "}"
                    }
                    let start = line.location + a.range.location
                    if m.after, let typing = list.last {
                        // All of it typed, then another command: the macro takes the place of what
                        // came before that command, and the caret stays in it.
                        let end = line.location + typing.range.location
                        out.append((e, insert, NSRange(location: start, length: end - start),
                                    (insert as NSString).length + caret - end, m.matched))
                    } else {
                        out.append((e, insert, NSRange(location: start, length: nameEnd - start), at ?? (insert as NSString).length, m.matched))
                    }
                }
            }
        }
        // The longest match first; one row per macro.
        var seen = Set<String>()
        return out.sorted { $0.matched > $1.matched }.filter { seen.insert($0.expansion.name).inserted }
    }
}

import Foundation

/// Edits that may clear a box issue, for `Trial` to prove: each changes the one thing that
/// sticks out, or the paragraph around it, or (last) how the whole document is set.
enum BoxFixes {
    /// By kind of remedy, the most specific first: a card shows the first of each kind that works.
    /// `lines` is the issue's file, or enough of it around the issue's line, `number`.
    /// `main` is the project's main file, for fixes that belong in its preamble.
    static func candidates(for issue: CompileIssue, lines: [String], number: Int, main: (file: String, text: String)) -> [[IssueFix]] {
        guard let box = issue.box else { return [] }
        let preamble = { (line: String, label: String) in
            Preamble.adding(line, to: main.text).map { [IssueFix(file: main.file, number: $0.number, line: $0.line, action: "Add", label: label)] } ?? []
        }
        if box.page != nil { return [box.over ? [] : preamble("\\raggedbottom", "\\raggedbottom")] }
        let microtype = preamble("\\usepackage{microtype}", "microtype")
        let address = issue.token?.contains("://") == true ? preamble("\\usepackage{xurl}", "xurl") : []
        // A bibliography's text is BibTeX's, not the file's.
        guard !issue.file.hasSuffix(".bib"), let s = BoxScene(issue, lines: lines, number: number) else { return [address, microtype].filter { !$0.isEmpty } }
        let edits: [[Edit]]
        switch s.subject {
        case .emptyLine: edits = [emptyLine(s)]
        case .sideBySide: edits = [gaps(s)]
        case .picture: edits = [gaps(s), centring(s), [size(s)]]
        case .table: edits = [centring(s), columnSpace(s), smaller(s), [scaled(s)]]
        case .display: edits = [breaks(s)]
        case .piece(let p): edits = [link(p, s), breaks(in: p, s), displayed(p, s), box.over ? loosened(s) : []]
        case .narrow: edits = [ragged(s)]
        case .page: edits = []
        case .text: edits = box.over ? [loosened(s)] : []
        }
        var kinds = edits.map { $0.compactMap { fix($0, s, number: number) } }
        switch s.subject {
        case .piece, .narrow, .text: kinds += [address, microtype]
        default: break
        }
        return kinds.filter { !$0.isEmpty }
    }

    /// Replacements in the scene's text, made together.
    private struct Edit {
        var changes: [(range: NSRange, new: String)]
        let action, label: String
        init(_ action: String, _ label: String, _ changes: [(NSRange, String)]) { (self.action, self.label, self.changes) = (action, label, changes) }
    }

    private static func at(_ i: Int) -> NSRange { NSRange(location: i, length: 0) }

    /// The lines an edit changes, rewritten, numbered as in the file (where the scene's own is `number`).
    private static func fix(_ edit: Edit, _ s: BoxScene, number: Int) -> IssueFix? {
        guard let from = edit.changes.map(\.range.location).min(), let to = edit.changes.map({ NSMaxRange($0.range) }).max() else { return nil }
        let first = s.index.line(at: from), last = s.index.line(at: to)
        let whole = NSUnionRange(s.index.range(ofLine: first)!, s.index.range(ofLine: last)!)
        let new = NSMutableString(string: s.text.substring(with: whole))
        for c in edit.changes.enumerated().sorted(by: { ($0.element.range.location, $0.offset) > ($1.element.range.location, $1.offset) }).map(\.element) {
            new.replaceCharacters(in: NSRange(location: c.range.location - whole.location, length: c.range.length), with: c.new)
        }
        return IssueFix(number: first + number - s.number, count: last - first + 1, line: new as String, action: edit.action, label: edit.label)
    }

    /// The blanks a line starts with.
    private static func indent(at i: Int, _ s: BoxScene) -> String {
        String(s.text.substring(with: s.index.range(ofLine: s.index.line(at: i))!).prefix { $0 == " " || $0 == "\t" })
    }

    // MARK: Lines of text

    /// The `\\` at a paragraph's end goes; the space it asked for (`\\[1cm]`) stays.
    private static func emptyLine(_ s: BoxScene) -> [Edit] {
        let found = s.text.substring(with: s.range) as NSString, open = found.range(of: "[")
        guard open.location != NSNotFound else { return [Edit("Remove", found.trimmingCharacters(in: .whitespaces), [(s.range, "")])] }
        let space = found.substring(from: open.location + 1).dropLast()
        return [Edit("Replace with", "\\vspace{\(space)}", [(s.range, "\n\n\\vspace{\(space)}")])]
    }

    /// An address typed as `\texttt` becomes a `\url`, which breaks at its slashes and dots.
    private static func link(_ p: BoxScene.Piece, _ s: BoxScene) -> [Edit] {
        let source = s.text.substring(with: p.range)
        guard source.hasPrefix("\\texttt"), source.contains("://") else { return [] }
        return [Edit("Make it a", "\\url", [(NSRange(location: p.range.location, length: 7), "\\url")])]
    }

    /// A place to break where TeX has none: after a comma of a formula, at the punctuation of
    /// code, in a word after its hyphen, or in a word TeX won't hyphenate since it begins a cell.
    /// For a piece that sticks out, the last place that brings it inside the line, then its neighbours.
    private static func breaks(in p: BoxScene.Piece, _ s: BoxScene) -> [Edit] {
        let source = s.text.substring(with: p.range) as NSString
        var points: [(at: Int, after: Double)] = []          // in `source`; roughly how many characters follow
        let atoms = TeXAtom.read(source as String)
        switch p.kind {
        case .math:
            let inside = atoms.dropFirst().dropLast()
            var depth = 0
            for (k, a) in inside.enumerated() {
                if a.command == "left" { depth += 1 } else if a.command == "right" { depth -= 1 }
                if a.kind == .char(TeXChar.comma), depth == 0 { points.append((NSMaxRange(a.range), TeXAtom.width(Array(inside.dropFirst(k + 1))))) }
            }
        case .code:
            guard source.hasPrefix("\\texttt"), let group = atoms.last(where: \.isGroup) else { return [] }
            for a in group.children where NSMaxRange(a.range) < NSMaxRange(group.inner) {
                let c = source.substring(with: a.range)
                if ["/", ".", "-", ":", ",", "(", "=", "\\_"].contains(c) { points.append((NSMaxRange(a.range), Double(NSMaxRange(group.inner) - NSMaxRange(a.range)))) }
            }
        case .word:
            let hyphen = UInt16(45), n = source.length
            // TeX hyphenates what follows the last hyphen once a space, however narrow, comes before it.
            let last = source.range(of: "-", options: .backwards).location
            if last != NSNotFound, last > 0, last + 1 < n, source.character(at: last - 1) != hyphen { points.append((last + 1, Double(n - last - 1))) }
            if points.isEmpty {
                let before = s.text.substring(to: p.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                guard before.hasSuffix("&") || before.hasSuffix("\\\\") || before.hasSuffix("}") || before.hasSuffix("]") else { return [] }
                return [Edit("Let TeX hyphenate", source as String, [(at(p.range.location), "\\hspace{0pt}")])]
            }
        }
        func edit(_ points: [Int], _ label: String) -> Edit {
            let allow = p.kind == .word ? "\\hspace{0pt}" : "\\allowbreak"
            return Edit(p.kind == .word ? "Let TeX hyphenate after" : "Allow a break after", label, points.map { i in
                let letter = source.substring(from: i).first?.isLetter == true
                return (at(p.range.location + i), allow + (letter && p.kind != .word ? " " : ""))
            })
        }
        let tried: [(at: Int, after: Double)]
        if s.box.over {
            let need = s.box.amount / 5                      // a character is about 5 pt wide
            let enough = points.filter { $0.after >= need }, short = points.filter { $0.after < need }
            tried = Array(enough.reversed().prefix(3) + short.prefix(1))
        } else {
            let step = max(1, points.count / 4)
            tried = stride(from: step - 1, to: points.count, by: step).prefix(4).map { points[$0] }
        }
        let single = tried.map { point in
            edit([point.at], (point.at > 9 ? "…" : "") + source.substring(with: NSRange(location: max(0, point.at - 9), length: min(9, point.at))))
        }
        // A piece longer than a line needs more than one.
        return single + (points.count > 1 ? [edit(points.map(\.at), p.kind == .math ? "every comma" : "all its punctuation")] : [])
    }

    /// A formula in the text, on a line of its own, with the punctuation after it.
    private static func displayed(_ p: BoxScene.Piece, _ s: BoxScene) -> [Edit] {
        let source = s.text.substring(with: p.range)
        guard p.kind == .math, source.hasPrefix("$") else { return [] }
        var from = p.range.location, to = NSMaxRange(p.range), mark = ""
        if to < s.text.length, let c = s.text.substring(with: NSRange(location: to, length: 1)).first, ".,;:".contains(c) { mark = String(c); to += 1 }
        while to < s.text.length, [TeXChar.space, TeXChar.tab].contains(s.text.character(at: to)) { to += 1 }
        while from > 0, [TeXChar.space, TeXChar.tab, 126].contains(s.text.character(at: from - 1)) { from -= 1 }
        let start = from == 0 || s.text.character(at: from - 1) == TeXChar.newline, end = to == s.text.length || s.text.character(at: to) == TeXChar.newline
        return [Edit("Give it its own line", "\\[ … \\]", [(NSRange(location: from, length: to - from),
            (start ? "" : "\n") + "\\[ " + source.dropFirst().dropLast().trimmingCharacters(in: .whitespaces) + mark + " \\]" + (end ? "" : "\n"))])]
    }

    /// The paragraph with wider spaces between its words allowed.
    private static func loosened(_ s: BoxScene) -> [Edit] {
        var end = NSMaxRange(s.place)
        while end > s.place.location, TeXChar.isBlank(s.text.character(at: end - 1)) { end -= 1 }
        let begins = s.text.substring(from: s.place.location).drop { $0.isWhitespace }
        guard s.environment(BoxScene.tables) == nil, !["\\item", "\\caption", "\\section", "\\subsection", "\\begin", "\\footnote"].contains(where: begins.hasPrefix) else { return [] }
        return [Edit("Loosen its paragraph", "sloppypar", [(at(s.place.location), "\\begin{sloppypar}\n"), (at(end), "\n\\end{sloppypar}")])]
    }

    /// Text in a narrow column or minipage, set without filling its lines.
    private static func ragged(_ s: BoxScene) -> [Edit] {
        guard let e = s.environment(BoxScene.tables.union(["minipage"])) else { return [] }
        let after = NSMaxRange(e.begin)
        guard e.name != "minipage" else {
            let row = s.index.range(ofLine: s.index.line(at: after))!, rest = s.text.substring(with: NSRange(location: after, length: NSMaxRange(row) - after)) as NSString
            let options = rest.range(of: #"^\s*(?:\[[^\]]*\]\s*)*\{[^{}]*\}"#, options: .regularExpression)
            return options.location == NSNotFound ? [] : [Edit("Add", "\\raggedright", [(at(after + NSMaxRange(options)), "\\raggedright ")])]
        }
        // Each fixed-width column of the table's, then all of them.
        guard let columns = columns(of: e, s) else { return [] }
        let fixed = columns.children.indices.filter { k in
            k + 1 < columns.children.count && columns.children[k + 1].isGroup && ["p", "m", "b"].contains(s.text.substring(with: columns.children[k].range))
        }.map { columns.children[$0] }
        let new = ">{\\raggedright\\arraybackslash}"
        let single = fixed.enumerated().map { k, c in Edit(fixed.count == 1 ? "Align the column left with" : "Align text column \(k + 1) left with", "\\raggedright", [(at(c.range.location), new)]) }
        let all = single + (fixed.count > 1 ? [Edit("Align all text columns left with", "\\raggedright", fixed.map { (at($0.range.location), new) })] : [])
        // Without the array package, `>` means nothing: its one cell, in a group of its own.
        let cells = s.rows(of: e).flatMap { $0.split { $0.kind == .char(38) } }            // &
        guard let cell = cells.first(where: { $0.contains { NSIntersectionRange($0.range, s.range).length > 0 } }),
              case let words = cell.filter({ $0.range != columns.range && $0.kind != .char(TeXChar.space) }), let from = words.first, let to = words.last else { return all }
        return all + [Edit("Align the cell left with", "\\raggedright", [(at(from.range.location), "{\\raggedright "), (at(NSMaxRange(to.range)), "\\par}")])]
    }

    /// The group that lists a table's columns: `{lcr}`, after its options and any width.
    private static func columns(of e: BoxScene.Environment, _ s: BoxScene) -> TeXAtom? {
        func after(_ list: [TeXAtom]) -> [TeXAtom]? {
            if let k = list.firstIndex(where: { $0.range == e.begin }) { return Array(list[(k + 1)...]) }
            return list.lazy.compactMap { after($0.children) }.first
        }
        let groups = (after(s.atoms) ?? []).lazy.filter(\.isGroup)
        return ["tabular*", "tabularx", "tabulary"].contains(e.name) ? groups.dropFirst().first : groups.first
    }

    // MARK: Pictures and tables

    private static let float: Set<String> = ["figure", "table", "wrapfigure", "wraptable"]

    /// Pictures side by side: a line end between them is a space, unless a `%` hides it.
    private static func gaps(_ s: BoxScene) -> [Edit] {
        let found = BoxScene.neighbours.matches(in: s.text as String, range: s.place).map { $0.range(at: 1) }
        guard !found.isEmpty else { return [] }
        return [Edit("Join them with", "%", found.map { ($0, "%") })]
    }

    /// In a float, only the paragraph's indent may push it out.
    private static func centring(_ s: BoxScene) -> [Edit] {
        guard s.box.horizontal, s.box.amount < 25, let e = s.environment(float), !s.text.substring(with: e.range).contains("\\centering") else { return [] }
        let row = s.index.range(ofLine: s.index.line(at: e.begin.location))!
        return [Edit("Add", "\\centering", [(at(NSMaxRange(row)), "\n" + indent(at: s.range.location, s) + "\\centering")])]
    }

    /// The picture as wide as its column, or as tall as a page with room for its caption.
    private static func size(_ s: BoxScene) -> Edit {
        let source = s.text.substring(with: s.range) as NSString
        let m = BoxScene.picture.firstMatch(in: source as String, range: NSRange(location: 0, length: source.length))
        let options = m.map { $0.range(at: 1) } ?? at(NSNotFound), given = options.location != NSNotFound
        let kept = !given ? [] : source.substring(with: options).dropFirst().dropLast().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { o in !["width", "height", "totalheight", "scale", "keepaspectratio"].contains(o.prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces)) }
        let new = s.box.horizontal ? ["width=\\linewidth"] : ["width=\\linewidth", "height=0.85\\textheight", "keepaspectratio"]
        let name = source.hasPrefix("\\includegraphics*") ? 17 : 16
        let place = given ? NSRange(location: s.range.location + options.location, length: options.length) : at(s.range.location + name)
        return Edit("Set", s.box.horizontal ? new[0] : new[1], [(place, "[" + (new + kept).joined(separator: ",") + "]")])
    }

    /// What goes before a table's `\begin`, on a line of its own, for it alone: in the float or
    /// other environment that holds it.
    private static func before(_ s: BoxScene, _ action: String, _ command: String, label: String? = nil) -> [Edit] {
        guard let k = s.environments.firstIndex(where: { $0.begin == s.range }), k + 1 < s.environments.count,
              s.environments[k + 1].name != "document" else { return [] }
        return [Edit(action, label ?? command, [(at(s.range.location), command + "\n" + indent(at: s.range.location, s))])]
    }

    /// The space between columns, 6 pt on each side of each, less what the table sticks out by.
    private static func columnSpace(_ s: BoxScene) -> [Edit] {
        guard let e = s.environments.first(where: { $0.begin == s.range }), let columns = columns(of: e, s) else { return [] }
        var count = 0
        for a in columns.children { if case .char(let c) = a.kind, "lcrpmbXS".utf16.contains(c) { count += 1 } }
        guard count > 0 else { return [] }
        let space = ((6 - s.box.amount / Double(2 * count)) * 10 - 0.5).rounded(.down) / 10
        return space < 2 ? [] : before(s, "Bring columns closer:", "\\setlength{\\tabcolsep}{\(space)pt}", label: "\(space) pt apart")
    }

    private static func smaller(_ s: BoxScene) -> [Edit] {
        ["\\small", "\\footnotesize"].flatMap { before(s, "Set the table in", $0) }
    }

    private static func scaled(_ s: BoxScene) -> Edit {
        let e = s.environments.first { $0.begin == s.range }!
        return Edit("Scale it down with", "\\resizebox", [(at(e.begin.location), "\\resizebox{\\linewidth}{!}{%\n" + indent(at: e.begin.location, s)),
                                                       (at(NSMaxRange(e.end)), "}")])
    }

    // MARK: Displays

    private static let relations = Set(["=", "<", ">"]), signs = Set(["+", "-", "\\pm", "\\mp"])
    private static let relationNames: Set<String> = ["le", "leq", "ge", "geq", "ll", "gg", "ne", "neq", "approx", "simeq", "sim", "equiv", "cong", "propto", "to",
        "rightarrow", "Rightarrow", "longrightarrow", "Longrightarrow", "mapsto", "implies", "iff", "coloneqq", "in", "subset", "subseteq", "leqslant", "geqslant",
        "lesssim", "gtrsim"]
    private static let products: Set<String> = ["times", "otimes", "oplus", "cdot", "wedge"]

    /// The equation on two lines (or three), as amsmath's guide has it: broken before a relation,
    /// else a plus or minus, never inside brackets, and lined up at the first relation.
    private static func breaks(_ s: BoxScene) -> [Edit] {
        guard var e = s.environment(BoxScene.displays) else { return [] }
        var alone = false                       // whether it is a single row, which needs a `split`
        if let inner = s.environments.first(where: { ["split", "aligned", "gathered"].contains($0.name) && NSLocationInRange($0.begin.location, e.inside) }) { e = inner }
        else { alone = ["equation", "[", "$$", "displaymath"].contains(e.name.replacingOccurrences(of: "*", with: "")) }
        let rows = s.rows(of: e)
        guard var row = rows.first(where: { NSLocationInRange(s.range.location, NSUnionRange($0[0].range, $0.last!.range)) })
                ?? rows.max(by: { TeXAtom.width($0) < TeXAtom.width($1) }) else { return [] }
        // Not the label, which may come first or last, nor a comma at the end.
        if let k = row.firstIndex(where: { $0.command == "label" }), k + 1 < row.count { row.removeSubrange(k...(k + 1)) }
        guard let first = row.first, row.count > 2 else { return [] }

        // The operators at the row's own level, with how good a break is before each: at a
        // relation, a sign, a product.
        var depth = 0, points: [(k: Int, rank: Int)] = [], ampersands: [Int] = [], previous: TeXAtom?
        for (k, a) in row.enumerated() {
            defer { previous = a }
            let shown = s.text.substring(with: a.range)
            if a.command == "left" || ["(", "["].contains(shown) && previous?.command != "left" { depth += 1; continue }
            if a.command == "right" || [")", "]"].contains(shown) && previous?.command != "right" { depth -= 1; continue }
            if a.command?.hasPrefix("begin:") == true { depth += 1 } else if a.command?.hasPrefix("end:") == true { depth -= 1 }
            guard depth == 0 else { continue }
            if shown == "&" { ampersands.append(k); continue }
            let relation = relations.contains(shown) || a.command.map(relationNames.contains) == true
            let rank = relation ? 0 : signs.contains(shown) ? 1 : a.command.map(products.contains) == true ? 2 : 3
            // Not an operator that begins the row, or follows another: a minus sign, the `=` of `:=`.
            guard rank < 3, k > 0, let p = previous, s.text.substring(with: p.range) != "&", p.command != "left",
                  !points.contains(where: { $0.k == k - 1 }), !":^_".contains(s.text.substring(with: p.range)) else { continue }
            points.append((k, rank))
        }
        guard ampersands.count < 2 else { return [] }                       // columns of equations
        let mark = ampersands.first ?? points.first { $0.rank == 0 }?.k      // where the lines line up
        let total = TeXAtom.width(row)
        func part(_ k: Int) -> Double { TeXAtom.width(Array(row[..<k])) / max(total, 1) }
        let usable = points.filter { p in mark.map { p.k > $0 } ?? true }
        // Best first: a better operator, then the evenest halves (the second is indented).
        let ranked = usable.sorted { ($0.rank, abs(part($0.k) - 0.55)) < ($1.rank, abs(part($1.k) - 0.55)) }
        var choices = ranked.prefix(6).map { [$0] }
        // Too long for two lines: near its thirds.
        if let a = usable.min(by: { abs(part($0.k) - 0.36) < abs(part($1.k) - 0.36) }), let b = usable.min(by: { abs(part($0.k) - 0.7) < abs(part($1.k) - 0.7) }), a.k < b.k {
            choices.append([a, b])
        }

        let lead = indent(at: first.range.location, s) + (alone ? "  " : ""), stacked = ["gather", "gathered", "multline"].contains(e.name.replacingOccurrences(of: "*", with: ""))
        let numbered = ["align", "gather", "eqnarray", "alignat", "flalign"].contains(e.name)
        return choices.map { chosen in
            var changes: [(NSRange, String)] = []
            if alone {
                let from = first.range.location, own = s.text.substring(with: s.index.range(ofLine: s.index.line(at: from))!).prefix { $0.isWhitespace }.utf16.count
                let starts = s.index.start(ofLineAt: from) + own == from
                changes.append((at(from), (starts ? "" : "\n") + "\\begin{split}\n" + lead))
            }
            if ampersands.isEmpty, !stacked { changes.append((at(mark.map { row[$0].range.location } ?? first.range.location), "&")) }
            for p in chosen {
                // The blank before the operator becomes the line's end.
                var from = row[p.k].range.location
                let to = from
                while from > 0, TeXChar.isBlank(s.text.character(at: from - 1)) { from -= 1 }
                let align = stacked ? "" : p.rank == 0 && mark != nil ? "&" : "&\\quad "
                changes.append((NSRange(location: from, length: to - from), (numbered ? " \\notag" : "") + " \\\\\n" + lead + align))
            }
            if alone { changes.append((at(NSMaxRange(row.last!.range)), "\n" + String(lead.dropLast(2)) + "\\end{split}")) }
            let k = chosen[0].k, next = NSRange(location: row[k].range.location, length: NSMaxRange(row[min(k + 4, row.count - 1)].range) - row[k].range.location)
            let words = s.text.substring(with: next).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return Edit(chosen.count == 1 ? "Break before" : "Break in three, before", (words.count > 22 ? String(words.prefix(22)) : words) + "…", changes)
        }
    }
}

/// Lines added to a document's preamble.
enum Preamble {
    private static let loading = try! NSRegularExpression(pattern: #"\\(?:usepackage|documentclass|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*\}"#)

    /// `line` after the last package `text` loads (or `first`, before its class): the number of
    /// the line there, and both lines as they should read. Nil if `text` has it already, or has no preamble.
    static func adding(_ line: String, to text: String, first: Bool = false) -> (number: Int, line: String)? {
        let plain = TeXChar.uncommented(text) as NSString
        let preamble = NSRange(location: 0, length: min(plain.range(of: "\\begin{document}").location, plain.length))
        let loads = loading.matches(in: plain as String, range: preamble)
        guard plain.range(of: line, range: preamble).location == NSNotFound, let at = first ? loads.first : loads.last else { return nil }
        let lines = LineIndex(text as NSString), number = lines.line(at: first ? at.range.location : NSMaxRange(at.range) - 1)
        let old = (text as NSString).substring(with: lines.range(ofLine: number)!)
        return (number, first ? line + "\n" + old : old + "\n" + line)
    }
}

import Foundation

/// What is wrong with a project's references: what BibTeX or Biber says of them, put plainly and
/// at its place, and what neither says, found by holding each entry against what it prints.
struct Bibliography {
    /// The files the last typeset read entries from, and the project's others.
    let files: [BibFile], unread: [BibFile]
    let printed: BibPrinted
    /// The program's own log.
    let blg: String
    /// The fields the style reads; nil if its file isn't known.
    let reads: Set<String>?
    /// Whether the document's text has all of ASCII (see `BibChecks`).
    private let hasASCII: Bool
    private let sources: ProjectSources
    /// Each entry by its key, in lower case, as BibTeX compares them: the first with that key.
    private let entries: [String: (file: Int, entry: Int)]
    /// The words of the titles that the Mac's dictionary has only with a capital.
    private let properNames: Set<String>

    /// Read what the last typeset left in `build`, its path without extension. Nil without a bibliography.
    /// `file`: the text of a file by the name TeX finds it by.
    init?(build: URL, sources: ProjectSources, file: (String) async -> String?) async {
        // latexmk puts these aside when TeX stumbles over them.
        let read = { (ext: String) in ["", "-SAVE-ERROR"].lazy.compactMap { String(texOutput: build.appendingPathExtension(ext + $0)) }.first }
        guard let blg = read("blg"), let bbl = read("bbl"), let aux = read("aux"), aux.contains("\\bibdata{") || BibPrinted.isBiblatex(aux: aux) else { return nil }
        self.blg = blg
        self.sources = sources
        printed = BibPrinted(bbl, aux: aux)
        let named: [String]
        if printed.isBiblatex {
            named = Self.groups(#"<bcf:datasource[^>]*>([^<]+)<"#, in: read("bcf") ?? "").map { $0[0] }
            reads = nil
        } else {
            named = Self.groups(#"\\bibdata\{([^}]*)\}"#, in: aux).flatMap { $0[0].split(separator: ",") }.map { $0.hasSuffix(".bib") ? String($0) : $0 + ".bib" }
            let bst = Self.groups(#"\\bibstyle\{([^}]*)\}"#, in: aux).last?[0]
            var text: String?
            if let bst { text = await file(bst + ".bst") }
            reads = text.flatMap(Self.fields)
        }
        // Another encoding, chosen by the document or its class, or by a TeX that reads Unicode.
        let encodes = #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*T1[^\]]*\]\s*\{fontenc\}|(?:\[[^\]]*\])?\s*\{fontspec\})"#
        var isEncoded = read("log")?.hasPrefix("This is pdfTeX") == false || !sources.places(of: encodes, extensions: ["tex", "sty", "cls"]).isEmpty
        if !isEncoded, let p = sources.places(of: #"\\documentclass\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}"#, in: sources.main).first, let line = sources.lines(p.file)?[p.line - 1] {
            isEncoded = await file((line as NSString).substring(with: p.span) + ".cls")?.range(of: encodes, options: .regularExpression) != nil
        }
        hasASCII = isEncoded
        let used = Set(named.map { ($0 as NSString).standardizingPath })
        let all = sources.paths(["bib"]).map { path in BibFile(path: path, text: (sources.lines(path) ?? []).joined(separator: "\n")) }
        // A path as the document writes it, or the file of that name where BibTeX found it.
        let isUsed = { (f: BibFile) in used.contains(f.path) || !all.contains { used.contains($0.path) } && used.contains { ($0 as NSString).lastPathComponent == (f.path as NSString).lastPathComponent } }
        files = all.filter(isUsed)
        unread = all.filter { !isUsed($0) }
        var entries: [String: (file: Int, entry: Int)] = [:]
        for (f, file) in files.enumerated() { for (e, entry) in file.entries.enumerated() where entries[entry.key.lowercased()] == nil { entries[entry.key.lowercased()] = (f, e) } }
        self.entries = entries
        var words = Set<String>()
        if !printed.isBiblatex {
            for file in files { for e in file.entries { for name in ["title", "booktitle"] { for w in (file.value(e, name) ?? "").split(whereSeparator: { !$0.isLetter }) where w.count > 3 && w.first!.isUppercase && w.dropFirst().allSatisfy(\.isLowercase) { words.insert(String(w)) } } } }
        }
        properNames = words.isEmpty ? [] : await Spelling.names(among: words)
    }

    /// The names a `.bst` file lists in its `ENTRY`.
    private static func fields(ofStyle bst: String) -> Set<String>? {
        groups(#"ENTRY\s*\{([^}]*)\}"#, in: bst.replacingOccurrences(of: #"(?m)%.*$"#, with: "", options: .regularExpression)).first.map {
            Set($0[0].split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
        }
    }

    private static func groups(_ pattern: String, in s: String) -> [[String]] {
        let ns = s as NSString
        return try! NSRegularExpression(pattern: pattern).matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }
    private static func match(_ pattern: String, _ s: String) -> [String]? { groups(pattern, in: s).first }

    private func find(_ key: String) -> (BibFile, BibFile.Entry)? { entries[key.lowercased()].map { (files[$0.file], files[$0.file].entries[$0.entry]) } }

    // MARK: All of them

    /// `tex`, TeX's own issues, with the bibliography's: TeX's that these explain are left out.
    func issues(with tex: [CompileIssue]) -> [CompileIssue] {
        shared.stops = tex.contains { $0.severity == .error }
        var found: [CompileIssue] = [], ids = Set<String>()
        /// Entries that have a problem, and the missing fields it explains.
        var explained: [String: Set<String>] = [:]
        let messages = messages()
        func add(_ p: BibProblem, _ file: BibFile, _ key: String) {
            var p = p
            // Whatever else it is, what a style fails at keeps the whole list out of the document.
            if p.rank > .breaks, messages.contains(where: { m in m.failure.map { $0 == p.explains || $0 == "names" && p.kind == .names } == true && m.key?.lowercased() == key.lowercased() }) {
                p.message += ". BibTeX fails at it, so no references are printed"
                p.rank = .breaks
            }
            let i = issue(p, in: file, key)
            explained[key.lowercased(), default: []].formUnion(p.explains.map { [$0] } ?? [])
            if ids.insert(i.id).inserted { found.append(i) }
        }
        // Slips first: an entry cut short by one has no more to say.
        var cut = Set<String>()
        for file in files {
            for e in file.entries {
                if !printed.isBiblatex, e.slip == nil, let first = e.comments.first {
                    cut.insert(e.key.lowercased())
                    add(BibProblem(range: first, message: "“%” starts no comment inside an entry: BibTeX skips the rest of this one", fixes: [file.lifting(e.comments, of: e)].filter { !$0.isEmpty }, rank: .breaks), file, e.key)
                }
                guard let s = e.slip else { continue }
                cut.insert(e.key.lowercased())
                add(BibProblem(range: s.range, message: s.message, fixes: [[file.fix([(s.range, s.insert)], s.action, s.label)]], rank: .breaks), file, e.key)
            }
        }
        for key in printed.keys where !cut.contains(key.lowercased()) {
            guard let (file, entry) = find(key), let checks = checks(file, entry, key) else { continue }
            for p in checks.problems() { add(p, file, key) }
        }
        for (file, key, p) in twice() where !cut.contains(key.lowercased()) { add(p, file, key) }
        let incomplete = Set(messages.compactMap { $0.field == nil ? nil : $0.key?.lowercased() })
        for m in messages {
            if let key = m.key?.lowercased() {
                if cut.contains(key) || m.isKnockOn && (explained[key] != nil || incomplete.contains(key)) { continue }
                // Without a journal there are no pages either.
                if let field = m.field, let known = explained[key], known.contains(field) || field == "pages" && known.contains("journal") { continue }
                // One of several is enough, and a book may have an editor for its author.
                if let field = m.field, let (file, entry) = find(key), case let names = field.components(separatedBy: " and "), names.count > 1 || field == "author" && entry.type.hasSuffix("book"),
                   (field == "author" ? ["editor"] : names).contains(where: { file.value(entry, $0) != nil }) { continue }
                // Nothing to do about it, and nothing lost.
                if let field = m.field, let (file, entry) = find(key), let p = checks(file, entry, key)?.missing(field), p.rank == .untidy, p.fixes.isEmpty { continue }
                if let (file, entry) = find(key) {
                    add(m.field.flatMap { f in checks(file, entry, key)?.missing(f) } ?? BibProblem(range: m.range ?? entry.keyRange, message: m.text, fixes: m.fixes, rank: m.isError ? .breaks : .misprints), file, key)
                    continue
                }
            }
            if m.isKnockOn && !explained.isEmpty || m.isSyntax && !cut.isEmpty { continue }
            if let file = m.file, let range = m.range { add(BibProblem(range: range, message: m.text, fixes: m.fixes, rank: m.isError ? .breaks : .misprints), file, ""); continue }
            var i = CompileIssue(severity: m.isError ? .error : .warning, file: "", line: 0, message: m.text)
            i.reference = ReferenceIssue(rank: m.isError ? .breaks : .misprints, kind: .entry)
            if ids.insert(i.id).inserted { found.append(i) }
        }
        // What biblatex says of a run that an error here cut short, and TeX of the formula it opened.
        let unfinished = #"^Command \\\S+ invalid in math mode|^Empty bibliography|^biblatex: Please \(re\)run|^hyperref: Rerun|^name\{cite\."#
        let breaks = found.contains { $0.severity == .error }
        var out: [CompileIssue] = []
        for var i in tex {
            // TeX's stumbles over the characters of an entry, in the file BibTeX wrote. What it doesn't know is no knock-on.
            let isUnknown = i.file.hasSuffix(".bib") && Self.match(#"^(Undefined control sequence|.*Unicode character)"#, i.said ?? i.message) != nil
            if breaks, !isUnknown, i.severity == .error, i.file.hasSuffix(".bib") || i.file.hasSuffix(".bbl") || Self.match(#"(\\(?:field|verb|name|list|entry|endcsname)\b)"#, i.message) != nil { continue }
            // biblatex prints the entries where the document says, and TeX stops there.
            if breaks, printed.isBiblatex, i.severity == .error, !isUnknown, let line = sources.lines(i.file)?.dropFirst(max(0, i.line - 1)).first, line.contains("\\printbibliography") || line.contains("\\end{document}") { continue }
            if shared.stops, i.message == "biblatex: Please rerun LaTeX" { continue }
            if breaks, i.message.range(of: unfinished, options: .regularExpression) != nil { continue }
            // Biber's warnings, which stand at their entries.
            if i.message.hasPrefix("biblatex: Biber reported the following issues"), !found.isEmpty { continue }
            if let key = Self.match(#"[Cc]itation\s+[“'`]([^”']+)[”']\s+(?:on page \S+ )?undefined"#, i.message)?[0] {
                // An error kept TeX from its last pass, or the entry comes after a slip.
                if printed.entries[key] != nil || !cut.isEmpty && find(key) != nil { continue }
                i.message = "Citation “\(key)” undefined"
                i = undefined(key, i)
                i.reference = ReferenceIssue(key: key, rank: .breaks, kind: .entry)
            } else if i.file.hasSuffix(".bib"), i.severity == .error || missing(i) != nil {
                let main = sources.lines(sources.main)?.joined(separator: "\n") ?? ""
                i.fixes += character(i) + Warnings.candidates(for: i, lines: sources.lines(i.file) ?? [], number: i.line, main: (sources.main, main))
                i.reference = ReferenceIssue(rank: .breaks, kind: .formulas)
                if missing(i) != nil { i.fixes = character(i) }
                if let c = Self.match(#"Unicode character (\S) \(U\+"#, i.said ?? i.message)?[0].first, i.fixes.isEmpty, BibText.isVietnamese(c) {
                    i.message = "“\(c)” isn't in this document's fonts: Vietnamese needs LuaLaTeX, or an encoding of its own (T5)"
                }
            }
            out.append(i)
        }
        return out + found
    }

    /// Whether the style shortens first names: some name it prints has lost one.
    private var abbreviates: Bool {
        printed.keys.prefix(200).contains { key in
            guard let (file, e) = find(key), let v = file.value(e, "author"), let first = BibNames.split(v).first else { return false }
            let given = first.contains(",") ? first.drop { $0 != "," }.dropFirst().trimmingCharacters(in: .whitespaces) : first.components(separatedBy: " ").first!
            let word = given.prefix { $0.isLetter }
            return word.count > 2 && word.allSatisfy(\.isASCII) && first.contains(" ") && !(BibPrinted.flat(printed.entries[key]!) as String).contains(word)
        }
    }

    /// Whether the style puts the titles of articles in small letters: more of them lost a capital than kept all.
    private var lowers: Bool {
        var lost = 0, kept = 0
        for key in printed.keys.prefix(200) {
            guard let (file, e) = find(key), e.type == "article", let title = file.value(e, "title"), !title.contains("{") else { continue }
            let flat = BibPrinted.flat(title) as String, text = BibPrinted.flat(printed.entries[key]!) as String
            guard flat.dropFirst().contains(where: \.isUppercase), text.lowercased().contains(flat.lowercased()) else { continue }
            if text.contains(flat) { kept += 1 } else { lost += 1 }
        }
        return lost > kept
    }

    /// In a list sorted by name, the entries whose first author starts with a letter that BibTeX sorts by its bytes.
    private var misplaced: Set<String> {
        let names = printed.keys.compactMap { key -> (key: String, name: String, isPlain: Bool)? in
            guard let (file, e) = find(key), let first = (file.value(e, "author") ?? file.value(e, "editor")).flatMap({ BibNames.split($0).first }), case let last = BibNames.parts(first).last,
                  let sorted = BibNames.Person.keys(last).min(by: { $0.count < $1.count }) else { return nil }
            return (key, sorted, last.first(where: { $0 != "{" })?.isASCII != false)
        }
        let plain = names.filter(\.isPlain).map(\.name), pairs = zip(plain, plain.dropFirst())
        guard plain.count > 1, pairs.filter({ $0 > $1 }).count * 5 <= plain.count else { return [] }
        return Set(names.indices.filter { k in
            !names[k].isPlain && (names[..<k].last(where: \.isPlain).map { $0.name > names[k].name } ?? false || names[(k + 1)...].first(where: \.isPlain).map { $0.name < names[k].name } ?? false)
        }.map { names[$0].key })
    }

    /// Whether the articles of the document print the last page too, as a rule.
    private var givesRanges: Bool {
        let all = printed.keys.prefix(200).compactMap { key -> Bool? in
            guard let (file, e) = find(key), e.type == "article", let pages = file.value(e, "pages"), pages.contains(where: \.isNumber) else { return nil }
            return pages.range(of: #"\d\s*[-–]+\s*\w*\d"#, options: .regularExpression) != nil && (BibPrinted.flat(printed.entries[key]!) as String).contains(BibPrinted.flat(pages) as String)
        }
        return all.count > 3 && all.filter { $0 }.count * 2 > all.count
    }

    /// Worked out when the first entry is checked.
    private final class Shared { var names: ProperNames?, habits = BibHabits(), misplaced: Set<String> = [], abbreviates = false, lowers = false, ranges = false, saysIn = false, stops = false }
    private let shared = Shared()

    private func checks(_ file: BibFile, _ entry: BibFile.Entry, _ key: String) -> BibChecks? {
        guard let text = printed.entries[key] ?? printed.entries[entry.key] else { return nil }
        if shared.names == nil {
            shared.names = ProperNames(prose: sources.paths(["tex"]).compactMap { sources.lines($0)?.joined(separator: "\n") },
                                       authors: files.flatMap { f in f.entries.compactMap { f.value($0, "author") } }, dictionary: properNames)
            shared.abbreviates = printed.isBiblatex ? !sources.places(of: #"(giveninits|firstinits|style\s*=\s*(?:phys|nature|science|chem-|ieee|apa|vancouver|ama)|articletitle)"#).isEmpty : abbreviates
            shared.lowers = !printed.isBiblatex && lowers
            let cited = printed.keys.compactMap(find)
            shared.habits = BibHabits(cited)
            shared.ranges = givesRanges
            shared.saysIn = printed.isBiblatex && sources.places(of: #"(\\renewbibmacro\*?\{in:\}|articlein\s*=\s*false|style\s*=\s*(?:phys|nature|science|chem-|ieee|apa|vancouver|ama))"#).isEmpty
            shared.misplaced = printed.isBiblatex ? [] : misplaced
        }
        return BibChecks(file: file, entry: entry, printed: text, flat: BibPrinted.flat(text), isBiblatex: printed.isBiblatex, reads: reads, abbreviates: shared.abbreviates, lowers: shared.lowers, givesRanges: shared.ranges, saysIn: shared.saysIn, hasASCII: hasASCII, stops: shared.stops,
                         isCut: printed.cut.contains(key), isMisplaced: shared.misplaced.contains(key), names: shared.names!, habits: shared.habits)
    }

    private func issue(_ p: BibProblem, in file: BibFile, _ key: String) -> CompileIssue {
        let n = file.lines.line(at: p.range.location), line = file.lines.range(ofLine: n)!
        let span = NSRange(location: p.range.location - line.location, length: min(p.range.length, NSMaxRange(line) - p.range.location))
        // The issue's own file: its fixes move with it as the text is edited.
        return CompileIssue(severity: p.rank == .breaks ? .error : .warning, file: file.path, line: n, message: p.message, span: span.length > 0 ? span : nil,
                            token: span.length > 0 ? file.text.substring(with: NSRange(location: p.range.location, length: span.length)) : nil, fixes: p.fixes, reference: ReferenceIssue(key: key, rank: p.rank, kind: p.kind, isGuess: p.isGuess))
    }

    // MARK: One work, two entries

    /// Printed entries that are one paper: the same DOI, arXiv number, or title and first author.
    private func twice() -> [(BibFile, String, BibProblem)] {
        var seen: [String: String] = [:], out: [(BibFile, String, BibProblem)] = []
        for key in printed.keys {
            guard let (file, e) = find(key) else { continue }
            let plain = { (s: String) in String((BibPrinted.flat(s) as String).lowercased().filter { $0.isLetter || $0.isNumber }) }
            let doi = file.value(e, "doi")?.lowercased().replacingOccurrences(of: #"^\s*(https?://(dx\.)?doi\.org/|doi:\s*)"#, with: "", options: .regularExpression)
            let eprint = file.value(e, "eprint")?.lowercased().replacingOccurrences(of: #"^.*(arxiv:|/abs/)|v\d+$"#, with: "", options: .regularExpression)
            var marks = [doi.map { "doi " + $0 }, eprint.map { "eprint " + $0 }]
            if let title = file.value(e, "title").map(plain), title.count > 12, let author = file.value(e, "author"), let first = BibNames.split(author).first {
                let last = plain(first.contains(",") ? String(first.prefix { $0 != "," }) : first.components(separatedBy: " ").last!)
                // Papers with a DOI each are two, whatever their titles.
                marks.append("title \(last) \(title)" + (["article", "misc", "unpublished"].contains(e.type) ? "" : e.type))
            }
            let other = marks.compactMap { $0 }.lazy.compactMap { seen[$0] }.first { other in
                guard let doi, let (f, o) = find(other), let theirs = f.value(o, "doi") else { return true }
                return theirs.lowercased().hasSuffix(doi)
            }
            for m in marks.compactMap({ $0 }) where seen[m] == nil { seen[m] = key }
            guard let other, let (_, first) = find(other) else { continue }
            // The fuller entry stays, and the citations of the other become its own.
            let (keep, drop) = e.fields.count > first.fields.count ? (key, other) : (other, key)
            out.append((file, key, BibProblem(range: e.keyRange, message: "“\(other)” is the same work, so it is printed twice", fixes: [citing(keep, for: drop)])))
        }
        return out
    }

    /// The edit that cites `keep` wherever `drop` is, if one file has all of its citations.
    private func citing(_ keep: String, for drop: String) -> [IssueFix] {
        let cite = #"\\(?:[A-Za-z]*cite[A-Za-z]*)\*?(?:\[[^\]]*\]){0,2}\{([^}]*)\}"#
        var out: [IssueFix] = []
        for path in sources.paths(["tex"]) {
            let old = (sources.lines(path) ?? []).joined(separator: "\n"), new = NSMutableString(string: old), plain = TeXChar.uncommented(old)
            for m in try! NSRegularExpression(pattern: cite).matches(in: plain, range: NSRange(location: 0, length: new.length)).reversed() {
                let keys = new.substring(with: m.range(at: 1)).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard keys.contains(drop) else { continue }
                var seen = Set<String>()
                new.replaceCharacters(in: m.range(at: 1), with: keys.map { $0 == drop ? keep : $0 }.filter { seen.insert($0).inserted }.joined(separator: ","))
            }
            if var fix = IssueFix.rewriting(path, from: old, to: new as String, action: "Cite only", label: keep) {
                fix.was = (sources.lines(path) ?? [])[(fix.number - 1)..<(fix.number - 1 + fix.count)].joined(separator: "\n")
                out.append(fix)
            }
        }
        return out.count == 1 ? out : []
    }

    // MARK: What TeX says

    /// A citation without an entry: one in a file the document doesn't read, or one that lost its `@`.
    private func undefined(_ key: String, _ issue: CompileIssue) -> CompileIssue {
        var issue = issue
        if issue.span == nil, let line = sources.lines(issue.file)?.dropFirst(max(0, issue.line - 1)).first, case let r = (line as NSString).range(of: key), r.location != NSNotFound { (issue.span, issue.token) = (r, key) }
        if let file = unread.first(where: { $0.entries.contains { $0.key == key } }) {
            issue.message = "“\(key)” is in \(file.path), which the document doesn't read"
            let name = (file.path as NSString).deletingPathExtension
            if printed.isBiblatex, let p = sources.places(of: #"(\\addbibresource(?:\[[^\]]*\])?\{[^}]*\})"#).first, let line = sources.lines(p.file)?[p.line - 1] {
                issue.fixes = [[IssueFix(file: p.file, number: p.line, line: line + "\n\\addbibresource{\(file.path)}", action: "Add", label: "\\addbibresource{\(file.path)}", was: line)]]
            } else if let p = sources.places(of: #"\\bibliography\s*\{([^}]*)\}"#).first, let line = sources.lines(p.file)?[p.line - 1] {
                let new = (line as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(p.span), length: 0), with: "," + name)
                issue.fixes = [[IssueFix(file: p.file, number: p.line, line: new, action: "Read it too:", label: name, was: line)]]
            }
            return issue
        }
        let types = BibFields.types.union(BibFields.typeAliases.keys).joined(separator: "|")
        let bare = #"^\s*("# + types + #")\s*\{\s*"# + NSRegularExpression.escapedPattern(for: key) + #"\s*,"#
        if let p = sources.places(of: "(?i)" + bare, extensions: ["bib"]).first, let line = sources.lines(p.file)?[p.line - 1] {
            issue.message = "The entry “\(key)” has no @ before its type, so it isn't read"
            let new = (line as NSString).replacingCharacters(in: NSRange(location: p.span.location, length: 0), with: "@")
            issue.fixes = [[IssueFix(file: p.file, number: p.line, line: new, action: "Write", label: "@" + (line as NSString).substring(with: p.span), was: line)]]
        }
        return issue
    }

    /// A character that the font lacks, which XeLaTeX and LuaLaTeX leave out with a word in the log.
    private func missing(_ issue: CompileIssue) -> Character? { Self.match(#"^“(\S)” is missing from the PDF"#, issue.said ?? issue.message)?[0].first }

    /// A character of an entry that TeX's fonts lack, written as LaTeX.
    private func character(_ issue: CompileIssue) -> [[IssueFix]] {
        guard let c = Self.match(#"Unicode character (\S) \(U\+"#, issue.said ?? issue.message)?[0].first ?? missing(issue), let file = files.first(where: { $0.path == issue.file }),
              let entry = file.entries.first(where: { file.lines.line(at: $0.range.location) <= issue.line && file.lines.line(at: NSMaxRange($0.range)) >= issue.line }) else { return [] }
        guard let tex = Formulas.written(c) ?? BibText.accent(c) ?? (hasASCII ? BibText.stacked(c) : nil) else { return [] }
        let edits = entry.fields.filter { !BibFields.verbatim.contains($0.name) }.compactMap { f -> (range: NSRange, new: String)? in
            let v = file.value(f), coded = Formulas(v).tex
            guard v.contains(c) else { return nil }
            // A symbol goes with the formula it is part of.
            let new = coded.contains(c) ? v.replacingOccurrences(of: String(c), with: tex) : coded
            return (f.value, printed.isBiblatex ? new : Formulas.shielded(new))
        }
        return edits.isEmpty ? [] : [[file.fix(edits, "Write it as", tex)]]
    }

    // MARK: What BibTeX and Biber say

    private struct Message {
        var text: String
        var isError = false
        var key: String?, field: String?
        /// Follows from another problem of the entry.
        var isKnockOn = false
        /// The field the style failed at. So BibTeX fails, and latexmk stops with it.
        var failure: String?
        /// The program lost its way in a file, which its slips say better.
        var isSyntax = false
        var file: BibFile?, range: NSRange?
        var fixes: [[IssueFix]] = []
    }

    /// Nothing to act on: what a citation's own warning says, a style's notes to itself.
    private static let noise = #"^I didn't find a database entry|^jnrlst|^Overwriting field|^I found no \\citation|^you've used|^\(There w|^to sort, need|^The entry .* has characters which cannot|isn't (a brace-balanced string|valid ASCII) for entry"#

    private func messages() -> [Message] {
        let lines = blg.components(separatedBy: "\n")
        var out: [Message] = []
        for (k, line) in lines.enumerated() {
            if let m = Self.match(#"^\[\d+\] \S+> (ERROR|WARN) - (.+)$"#, line) {
                if let m = biber(m[1], isError: m[0] == "ERROR") { out.append(m) }
            } else if line.hasPrefix("Warning--") {
                let at = k + 1 < lines.count ? Self.match(#"^--line (\d+) of file (.+)$"#, lines[k + 1]) : nil
                if let m = warning(String(line.dropFirst(9)), at: at.flatMap({ place($0[1], Int($0[0]) ?? 0) })) { out.append(m) }
            } else if let m = Self.match(#"^(.*)---(?:line (\d+) of|while reading) file (.+)$"#, line) {
                // A style's own errors say what they are the line before, or two.
                var text = m[0]
                if text == "while executing", k > 0 { text = (lines[k - 1].hasPrefix("---") && k > 1 ? lines[k - 2] : "") + lines[k - 1] }
                var message = Message(text: Self.quoted(text), isError: true)
                if let key = Self.match(#"for entry (\S+)$"#, text)?[0] {
                    message.key = key
                    message.isKnockOn = true
                    if m[0] == "while executing" { message.failure = text.contains(" name ") || text.hasPrefix("Name ") ? "names" : Self.match(#"`(\w+)' is a missing field"#, text)?[0] }
                    message.text = text.contains("ommas in name") ? "A name here has too many commas" : text.contains("comma at the end") ? "A name here ends with a comma" : "The style stumbles at this entry: see that it is printed in full"
                    message.isError = text.contains(" name ") || text.hasPrefix("Name ")
                } else if text == "Repeated entry", let (file, range) = place(m[2], Int(m[1]) ?? 0) { message = repeated(file, near: range) }
                else if let name = Self.match(#"^I couldn't open (?:database|style) file (.+)$"#, text)?[0] { message = unopened(name) }
                else if let (file, range) = place(m[2], Int(m[1]) ?? 0) { (message.file, message.range, message.isSyntax) = (file, range, true) }
                out.append(message)
            }
        }
        return out.filter { $0.text.range(of: Self.noise, options: .regularExpression) == nil }
    }

    private static func quoted(_ s: String) -> String { s.replacingOccurrences(of: #""([^"]*)"|`([^']*)'"#, with: "“$1$2”", options: .regularExpression) }

    /// A line of one of the project's files.
    private func place(_ path: String, _ line: Int) -> (BibFile, NSRange)? {
        let name = (path as NSString).lastPathComponent
        guard let file = files.first(where: { $0.path == path }) ?? files.first(where: { ($0.path as NSString).lastPathComponent == name }), let r = file.lines.range(ofLine: line) else { return nil }
        return (file, r)
    }

    private func warning(_ s: String, at place: (BibFile, NSRange)?) -> Message? {
        var out = Message(text: Self.quoted(s), file: place?.0, range: place?.1)
        // Quantum's style says more between the two.
        if let m = Self.match(#"^(?:empty|missing|[Nn]o) ([^.]+)(?: in|\. .*) (\S+)$"#, s) {
            // REVTeX asks for an issue number, which its journals go without.
            guard m[0] != "number" else { return nil }
            (out.text, out.key, out.field) = ("This reference has no \(m[0])", m[1], m[0] == "journal name" ? "journal" : m[0])        // amsplain's words
        } else if let name = Self.match(#"^string name "(.+)" is undefined$"#, s)?[0] {
            return undefinedString(name)
        } else if let type = Self.match(#"^entry type for "(.+)" isn't"#, s)?[0], let (file, e) = find(type) {
            let near = BibFields.typeAliases[e.type] ?? BibFields.types.map { ($0, ProjectNames.distance($0, e.type)) }.filter { $0.1 <= 2 }.min { $0.1 < $1.1 }?.0
            out = Message(text: "This style has no @\(e.type), so it prints only part of the entry", key: e.key, file: file, range: e.typeRange, fixes: near.map { [[file.fix([(e.typeRange, $0)], "Make it", "@" + $0)]] } ?? [])
        } else if let m = Self.match(#"^I'm ignoring (\S+)'s extra "(.+)" field$"#, s), let (file, e) = find(m[0]) {
            let same = e.fields.filter { $0.name == m[1].lowercased() }
            guard same.count > 1 else { return out }
            out = Message(text: "This entry has a second “\(m[1])”, which is ignored", key: e.key, file: file, range: same[1].nameRange, fixes: [[file.removing(same[1], "the second")]])
        } else if let key = Self.match(#" in (\S+)$"#, s)?[0], find(key) != nil {
            (out.text, out.key, out.isKnockOn) = (Self.quoted(String(s.dropLast(key.count + 4))).prefix(1).uppercased() + Self.quoted(String(s.dropLast(key.count + 4))).dropFirst(), key, true)
        }
        return out
    }

    private func biber(_ s: String, isError: Bool) -> Message? {
        if let m = Self.match(#"^BibTeX subsystem: (?:\S+, line (\d+), )?(?:syntax error: |warning: )?(.+)$"#, s) {
            if let name = Self.match(#"^undefined macro "(.+)""#, m[1])?[0] { return undefinedString(name) }
            // Biber names a copy of its own; with one file, the line is that file's.
            let at = files.count == 1 ? place(files[0].path, Int(m[0]) ?? 0) : nil
            let isNames = m[1].contains("comma(s)")
            return Message(text: isNames ? "A name ends with a comma" : Self.quoted(m[1]).prefix(1).uppercased() + Self.quoted(m[1]).dropFirst(), isError: isError, isKnockOn: isNames, isSyntax: isError, file: at?.0, range: at?.1)
        }
        if let m = Self.match(#"^Duplicate entry key: '(.+?)' in file '(.+?)'"#, s), let file = files.first(where: { ($0.path as NSString).lastPathComponent == (m[1] as NSString).lastPathComponent }),
           let second = file.entries.last(where: { $0.key == m[0] }) { return repeated(file, near: second.range) }
        if let name = Self.match(#"^Cannot find '(.+?)'"#, s)?[0] { return unopened(name) }
        if let m = Self.match(#"^legacy month field '(.+?)' in entry '(.+?)'"#, s), let (file, e) = find(m[1]), let f = e["month"] {
            let short = String(m[0].lowercased().prefix(3))
            let isMonth = "jan feb mar apr may jun jul aug sep oct nov dec".contains(short)
            return Message(text: "biblatex wants the month as a name without braces", key: e.key, file: file, range: f.value, fixes: isMonth ? [[file.fix([(f.source, short)], "Write", short)]] : [])
        }
        // The checks say these with a fix.
        if Self.match(#"^\S+ entry '.+?' \(.*\): Invalid format '.*' of date field|^ISBN '"#, s) != nil, case let key = Self.groups(#"'([^']+)'"#, in: s).lazy.map({ $0[0] }).first(where: { find($0) != nil }), let key, let (file, e) = find(key) {
            let field = s.hasPrefix("ISBN") ? "isbn" : "date"
            if checks(file, e, key)?.dates().contains(where: { p in e[field].map { NSIntersectionRange($0.value, p.range).length > 0 || $0.nameRange == p.range } ?? false }) == true { return nil }
        }
        let s = s.replacingOccurrences(of: " - run biber with .*$", with: "", options: .regularExpression)
        var out = Message(text: s.replacingOccurrences(of: #"'([^']+)'"#, with: "“$1”", options: .regularExpression), isError: isError)
        out.key = Self.groups(#"'([^']+)'"#, in: s).lazy.map { $0[0] }.first { find($0) != nil }
        return out
    }

    private func repeated(_ file: BibFile, near range: NSRange) -> Message {
        guard let e = file.entries.first(where: { NSIntersectionRange($0.range, range).length > 0 && find($0.key).map { $0.1.range } != $0.range || $0.range == range }) else {
            return Message(text: "Two entries have the same key, and only the first is used", isError: true, file: file, range: range)
        }
        let lines = file.text.lineRange(for: e.range)
        let alone = file.text.substring(with: lines).trimmingCharacters(in: .whitespacesAndNewlines) == file.text.substring(with: e.range).trimmingCharacters(in: .whitespacesAndNewlines)
        let taken = Set(file.entries.map { $0.key.lowercased() }), free = "bcdefgh".map { "\(e.key)\($0)" }.first { !taken.contains($0.lowercased()) }
        let plain = { (f: BibFile, e: BibFile.Entry) in e.fields.map { $0.name + (BibPrinted.flat(f.value($0)) as String) }.sorted() }
        let isCopy = find(e.key).map { plain($0.0, $0.1) == plain(file, e) } ?? false
        var fixes: [[IssueFix]] = []
        if !isCopy, let free { fixes.append([file.fix([(e.keyRange, free)], "Call this one", free)]) }
        if alone { fixes.append([file.fix([(NSRange(location: e.range.location, length: e.range.length), "")], "Remove", isCopy ? "this copy" : "this one")]) }
        return Message(text: "“\(e.key)” is the key of an earlier entry too, and only that one is used", isError: true, file: file, range: e.keyRange, fixes: fixes)
    }

    private static let journals = ["prl": "Phys. Rev. Lett.", "pr": "Phys. Rev.", "pra": "Phys. Rev. A", "prb": "Phys. Rev. B", "prc": "Phys. Rev. C", "prd": "Phys. Rev. D", "pre": "Phys. Rev. E", "prx": "Phys. Rev. X",
                                   "rmp": "Rev. Mod. Phys.", "apj": "Astrophys. J.", "apjl": "Astrophys. J. Lett.", "mnras": "Mon. Not. R. Astron. Soc.", "aap": "Astron. Astrophys.", "nat": "Nature", "jhep": "J. High Energy Phys.",
                                   "cmp": "Commun. Math. Phys.", "jmp": "J. Math. Phys.", "njp": "New J. Phys.", "january": "January", "february": "February", "march": "March", "april": "April", "june": "June", "july": "July",
                                   "august": "August", "september": "September", "october": "October", "november": "November", "december": "December"]

    private func undefinedString(_ name: String) -> Message {
        for file in files {
            for e in file.entries {
                guard let f = e.fields.first(where: { $0.isBare && file.value($0).lowercased() == name.lowercased() }) else { continue }
                var fixes: [[IssueFix]] = []
                if let near = file.strings.map({ ($0, ProjectNames.distance($0, name.lowercased())) }).filter({ $0.1 <= 1 }).min(by: { $0.1 < $1.1 })?.0 { fixes.append([file.fix([(f.value, near)], "Write", near)]) }
                if let journal = Self.journals[name.lowercased()] { fixes.append([file.fix([(f.value, "{\(journal)}")], "Write", "{\(journal)}")]) }
                fixes.append([file.fix([(f.value, "{\(file.value(f))}")], "Print it as text:", "{\(file.value(f))}")])
                return Message(text: "“\(name)” stands without braces and isn't an @string, so nothing is printed for it", key: e.key, file: file, range: f.value, fixes: fixes)
            }
        }
        return Message(text: "“\(name)” isn't an @string")
    }

    /// A `.bib` or `.bst` file that isn't there.
    private func unopened(_ name: String) -> Message { Message(text: "There is no file “\(name)” for the bibliography", isError: true) }
}

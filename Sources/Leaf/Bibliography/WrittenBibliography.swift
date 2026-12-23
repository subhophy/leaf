import Foundation

/// The bibliography written out in the document: a `thebibliography` with a `\bibitem` for each
/// reference, in place of the command that reads the `.bib` file. The `.bib` file stays as it is.
///
/// With BibTeX the pages stay the same, which is checked on a copy before anything changes. biblatex
/// has no `\bibitem`s, so its references are set anew by BibTeX and natbib, in the closest style.
struct WrittenBibliography {
    /// The new text of each file that changes, by its path, and the text it was worked out from.
    let files: [String: String], old: [String: String]
    let references: Int
    /// Whether every page reads as before.
    let isExact: Bool

    struct Failure: Error { let reason: String }

    /// `pages`: the text of each page of a PDF.
    static func make(root: URL, main: String, engine: TeXEngine, pages: @Sendable (URL) -> [String]?) async throws -> WrittenBibliography {
        let fm = FileManager.default, copy = fm.temporaryDirectory.appendingPathComponent("leaf-written-" + UUID().uuidString)
        defer { try? fm.removeItem(at: copy) }
        guard (try? fm.copyItem(at: root, to: copy)) != nil else { throw Failure(reason: "The project couldn't be copied to try it.") }
        let file = copy.appendingPathComponent(main), build = Compiler.pdf(for: file, in: copy).deletingPathExtension()
        let read = { (ext: String) in String(textFile: build.appendingPathExtension(ext)) ?? "" }

        /// Typeset the copy with `edits`; nil if TeX or BibTeX finds an error in it.
        func typeset(_ edits: [String: String]) async throws -> (pages: [String], issues: [CompileIssue]) {
            if !edits.isEmpty { Compiler.forgetReferences(main: file, root: copy) }
            for (path, text) in edits { try text.write(textFile: copy.appendingPathComponent(path)) }
            let out = await Compiler.compile(main: file, root: copy, engine: engine)
            try Task.checkCancellation()
            if let e = out.issues.first(where: { $0.severity == .error }) { throw Failure(reason: "Typesetting stopped at an error: \(e.message)" + (e.line > 0 ? " (\(e.file), line \(e.line)).": ".")) }
            guard let pdf = out.pdf ?? Optional(Compiler.pdf(for: file, in: copy)), let text = pages(pdf) else { throw Failure(reason: "There is no PDF to compare with.") }
            return (text.map { $0.filter { !$0.isWhitespace } }, out.issues)
        }

        let sources = ProjectSources(root: copy, main: main)
        let old = Dictionary(uniqueKeysWithValues: sources.paths(["tex"]).map { ($0, sources.lines($0)?.joined(separator: "\n") ?? "") })
        let before = try await typeset([:]), printed = BibPrinted(read("bbl"), aux: read("aux"))
        guard !printed.keys.isEmpty else { throw Failure(reason: "Nothing is cited from a .bib file.") }
        if printed.isBiblatex {
            let plan = try Biblatex(sources: sources, printed: printed)
            _ = try await typeset(plan.withBibTeX)
            let files = plan.written(tidy(read("bbl"), labels: true, links: plan.links))
            let after = try await typeset(files)
            if let lost = after.issues.first(where: { $0.message.hasPrefix("Citation ") }) { throw Failure(reason: "\(lost.message) once written out.") }
            guard files.values.reduce(0, { $0 + BibPrinted.items(in: $1 as NSString).count }) >= printed.keys.count else { throw Failure(reason: "Some references were lost on the way.") }
            return WrittenBibliography(files: files, old: old, references: printed.keys.count, isExact: false)
        }

        let places = sources.places(of: #"(\\bibliography\s*\{[^}]*\})"#, upTo: .max)
        guard let place = places.first, places.count == 1, let lines = sources.lines(place.file) else { throw Failure(reason: "Leaf can write out one \\bibliography, and this document has \(places.count).") }
        let bbl = read("bbl"), links = loads("hyperref", sources)
        let labelled = BibPrinted.items(in: bbl as NSString).contains { $0.label != nil }
        // The plainest that leaves the pages as they are.
        for text in (labelled ? [tidy(bbl, labels: false, links: links)] : []) + [tidy(bbl, labels: true, links: links), bbl] {
            var new = lines
            new[place.line - 1] = replacing(place.span, in: lines[place.line - 1], with: text)
            let edits = [place.file: new.joined(separator: "\n")]
            if let after = try? await typeset(edits), after.pages == before.pages { return WrittenBibliography(files: edits, old: old, references: printed.keys.count, isExact: true) }
            try Task.checkCancellation()
        }
        throw Failure(reason: "Written out, the references would not look the same.")
    }

    private static func loads(_ package: String, _ sources: ProjectSources) -> Bool {
        !sources.places(of: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{(?:[^}]*,)?\s*"# + package + #"\s*(?:,[^}]*)?\}"#, extensions: ["tex", "sty", "cls"]).isEmpty
    }

    /// `line` with the references in place of the command at `span`, which stays above them as a comment.
    private static func replacing(_ span: NSRange, in line: String, with text: String) -> String {
        let ns = line as NSString, before = ns.substring(to: span.location), after = ns.substring(from: NSMaxRange(span))
        return (before.allSatisfy(\.isWhitespace) ? "" : before + "\n") + "% " + ns.substring(with: span) + "\n" + text.trimmingCharacters(in: .newlines)
            + (after.allSatisfy(\.isWhitespace) ? "" : "\n" + after)
    }

    // MARK: Tidying

    /// What stands for a command of BibTeX's styles in plain LaTeX: how many arguments it takes, and
    /// which of them it prints.
    private static let wrappers: [String: (count: Int, prints: Int?)] = [
        "bibinfo": (2, 1), "bibfield": (2, 1), "href@noop": (2, 1), "bibnamefont": (1, 0), "bibfnamefont": (1, 0), "citenamefont": (1, 0), "natexlab": (1, 0),
        "BibitemOpen": (0, nil), "selectlanguage": (1, nil), "BIBentryALTinterwordspacing": (0, nil), "BIBentrySTDinterwordspacing": (0, nil), "relax": (0, nil),
    ]
    private static let declaration = #"\\(em|bf|it|sc|tt|rm|sl|sf|(bf|md)series|(it|sl|sc|up)shape|(rm|sf|tt)family|small|footnotesize)(?![A-Za-z])"#

    /// The `.bbl` as one would write it by hand: each `\bibitem` with its text, without the marks that
    /// styles leave for journals. `links`: keep `\href`.
    static func tidy(_ bbl: String, labels: Bool, links: Bool) -> String {
        let ns = bbl as NSString, items = BibPrinted.items(in: ns)
        guard let first = items.first, case let begin = ns.range(of: #"\\begin\{thebibliography\}\{[^}]*\}"#, options: .regularExpression), begin.location != NSNotFound else { return bbl }
        let end = ns.range(of: "\\end{thebibliography}", options: .backwards).location
        var body = ""
        for (k, item) in items.enumerated() {
            let to = k + 1 < items.count ? items[k + 1].start : end
            let text = plain(ns.substring(with: NSRange(location: item.body, length: to - item.body)), links: links)
            var label = labels ? item.label.map { plain($0, links: false) } : nil
            if let l = label, l.contains("]") { label = "{\(l)}" }
            body += "\n\\bibitem" + (label.map { "[\($0)]" } ?? "") + "{\(item.key)}\n" + text + "\n"
        }
        // What the style defines for itself, where the references still use it.
        let preamble = ns.substring(with: NSRange(location: NSMaxRange(begin), length: first.start - NSMaxRange(begin)))
        let defined = Set(names(#"\\(?:provide|re|)?(?:new)?command\*?\s*\{?\s*\\([A-Za-z@]+)|\\def\s*\\([A-Za-z@]+)"#, in: preamble)).subtracting(links ? ["url", "href"] : [])
        let isUsed = !defined.isDisjoint(with: names(#"\\([A-Za-z@]+)"#, in: body))
        return ns.substring(with: begin) + "\n" + (isUsed ? preamble.trimmingCharacters(in: .newlines) + "\n" : "") + body + "\n\\end{thebibliography}"
    }

    private static func names(_ pattern: String, in s: String) -> [String] {
        let ns = s as NSString
        return try! NSRegularExpression(pattern: pattern).matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            (1..<m.numberOfRanges).map { m.range(at: $0) }.first { $0.location != NSNotFound }.map(ns.substring)
        }
    }

    private static func plain(_ tex: String, links: Bool) -> String {
        let text = tex.replacingOccurrences(of: #"(?<!\\)%[^\n]*\n[ \t]*"#, with: "", options: .regularExpression), source = text as NSString
        func write(_ list: [TeXAtom]) -> String {
            var out = "", i = 0
            /// Whether the next group is an argument of what came before it.
            var takes = false
            /// The next `n` groups; nil if they aren't there.
            func arguments(_ n: Int) -> [TeXAtom]? {
                var found: [TeXAtom] = [], j = i + 1
                while found.count < n, j < list.count {
                    if list[j].isGroup { found.append(list[j]) } else if list[j].kind != .char(TeXChar.space) { return nil }
                    j += 1
                }
                guard found.count == n else { return nil }
                if n > 0 { i = j - 1 }
                return found
            }
            while i < list.count {
                let a = list[i], isMath = a.math
                defer { i += 1 }
                if a.spaced, isMath || !out.hasSuffix(" ") && TeXAtom.endsInControlWord(out) && !a.isGroup { out += " " }
                switch a.kind {
                case .group(let children):
                    let inner = write(children)
                    if takes || isMath || inner.range(of: declaration, options: .regularExpression) != nil || TeXAtom.endsInControlWord(inner) { out += "{" + inner + "}" }
                    else { TeXAtom.append(inner, to: &out) }
                    continue
                case .command(let name):
                    takes = false
                    if let w = wrappers[name], let args = arguments(w.count) {
                        if let k = w.prints { TeXAtom.append(write(args[k].children), to: &out) }
                    } else if name == "BibitemShut", let args = arguments(1) {
                        while out.hasSuffix(" ") { out.removeLast() }
                        if write(args[0].children) == "NoStop" { out += "." }
                    } else if name == "enquote", let args = arguments(1) {
                        out += "``" + write(args[0].children) + "''"
                    } else if name == "href" || name == "Eprint", let args = arguments(2) {
                        let shown = write(args[1].children)
                        if links { out += "\\href{" + source.substring(with: args[0].inner) + "}{" + shown + "}" } else { TeXAtom.append(shown, to: &out) }
                    } else if name == "url" || name == "path" || name == "doi", let args = arguments(1) {
                        out += "\\" + name + "{" + source.substring(with: args[0].inner) + "}"
                    } else if name.allSatisfy(\.isWhitespace) {
                        out += out.hasSuffix(".") ? "\\ " : out.hasSuffix(" ") ? "" : " "
                    } else if name == "newblock" {
                        while out.hasSuffix(" ") { out.removeLast() }
                        out += "\n\\newblock"
                    } else if name != "par" {
                        TeXAtom.append(TeXAtom.text(a, in: source), to: &out)
                        takes = true
                    }
                    continue
                case .char(TeXChar.space):
                    if !out.hasSuffix(" "), !out.isEmpty { out += " " }
                    continue
                case .char(let c):
                    TeXAtom.append(String(decoding: [c], as: UTF16.self), to: &out)
                    takes = c == 94 || c == 95                              // ^ _
                    continue
                case .opaque: out += source.substring(with: a.range)
                }
                takes = false
            }
            return out
        }
        return write(TeXAtom.read(text)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: biblatex

    /// A biblatex document as one for BibTeX and natbib: the same citations, and the closest style.
    private struct Biblatex {
        /// With natbib and the entries in a file BibTeX can read, in place of biblatex's.
        private(set) var withBibTeX: [String: String] = [:]
        private var sourceTexts: [String: String] = [:]
        let links: Bool
        private let heading: String
        private static let entries = "leaf-bibliography", mark = "%<leaf-bibliography>"

        init(sources: ProjectSources, printed: BibPrinted) throws {
            links = loads("hyperref", sources)
            let main = (sources.lines(sources.main) ?? []).joined(separator: "\n"), preamble = Preamble(main)
            guard let load = preamble.loads(of: "biblatex").last else { throw Failure(reason: "Leaf can only convert a document whose main file loads biblatex itself.") }
            let option = { (n: String) in load.options.first { $0.replacingOccurrences(of: " ", with: "").hasPrefix(n + "=") }.map { String($0.split(separator: "=", maxSplits: 1)[1]).trimmingCharacters(in: CharacterSet(charactersIn: " {}")) } }
            let style = option("citestyle") ?? option("style") ?? "numeric", byAuthor = style.hasPrefix("author") || ["apa", "mla", "chicago-authordate"].contains(style)
            let inOrder = option("sorting") == "none" || ["phys", "nature", "science", "ieee", "chem-acs"].contains { style.hasPrefix($0) }
            let natbib = Preamble.command(["natbib"], byAuthor ? ["round"] : ["numbers"] + (style.contains("comp") ? ["sort&compress"] : []))
            let printing = sources.places(of: #"(\\printbibliography\s*(?:\[[^\]]*\])?)"#, upTo: .max)
            guard printing.count == 1 else { throw Failure(reason: "Leaf can write out one \\printbibliography, and this document has \(printing.count).") }
            let shown = (sources.lines(printing[0].file)![printing[0].line - 1] as NSString).substring(with: printing[0].span)
            let title = names(#"title\s*=\s*(\{[^}]*\}|[^,\]]*)"#, in: shown).first?.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
            heading = title.map { "\\renewcommand{\\\(preamble.loads.contains { $0.isClass && !$0.names.filter { $0.contains("book") || $0.contains("report") }.isEmpty } ? "bibname" : "refname")}{\($0)}\n" } ?? ""

            for path in sources.paths(["tex"]) {
                let old = (sources.lines(path) ?? []).joined(separator: "\n")
                var new = path == sources.main ? preamble.replacing(load, with: natbib) : old
                new = Self.converted(new, byAuthor: byAuthor)
                if path == printing[0].file { new = new.replacingOccurrences(of: shown, with: Self.mark) }
                if new != old { sourceTexts[path] = new }
            }
            withBibTeX = sourceTexts.mapValues { $0.replacingOccurrences(of: Self.mark, with: "\\bibliographystyle{\(inOrder ? "unsrtnat" : "plainnat")}\n\\bibliography{\(Self.entries)}") }
            withBibTeX[Self.entries + ".bib"] = sources.paths(["bib"]).map { Self.forBibTeX(BibFile(path: $0, text: (sources.lines($0) ?? []).joined(separator: "\n"))) }.joined(separator: "\n")
        }

        /// The document with the references themselves.
        func written(_ references: String) -> [String: String] {
            sourceTexts.mapValues { $0.replacingOccurrences(of: Self.mark, with: "% \\printbibliography\n" + heading + references) }
        }

        /// biblatex's own commands, which set how it prints and mean nothing to natbib.
        private static let settings: Set<String> = ["addbibresource", "ExecuteBibliographyOptions", "DeclareFieldFormat", "DeclareNameAlias", "DeclareSourcemap", "DeclareLanguageMapping", "DeclareDelimFormat",
                                                    "AtEveryBibitem", "AtEveryCitekey", "AtBeginBibliography", "renewbibmacro", "newbibmacro", "DefineBibliographyStrings", "DefineBibliographyExtras"]

        /// `text` with its citations as natbib's, and biblatex's settings taken out.
        private static func converted(_ text: String, byAuthor: Bool) -> String {
            let cite = byAuthor ? "citealp" : "cite", inBrackets = byAuthor ? "citep" : "cite"
            let commands = ["cite": cite, "parencite": inBrackets, "autocite": inBrackets, "textcite": "citet", "Parencite": byAuthor ? "Citep" : "cite", "Autocite": byAuthor ? "Citep" : "cite", "Textcite": "Citet"]
            let source = text as NSString, new = NSMutableString(string: text)
            var edits: [(range: NSRange, new: String)] = []
            func walk(_ list: [TeXAtom]) {
                for (k, a) in list.enumerated() {
                    if a.isGroup { walk(a.children) }
                    guard let name = a.command else { continue }
                    if let to = commands[name], to != name { edits.append((a.range, "\\" + to)) }
                    if settings.contains(name) {
                        // With its arguments, up to the end of the line.
                        var end = NSMaxRange(a.range), inOption = false
                        for b in list[(k + 1)...] {
                            if b.kind == .char(TeXChar.openBracket) { inOption = true } else if b.kind == .char(TeXChar.closeBracket) { inOption = false }
                            else if !inOption, !b.isGroup, b.kind != .char(TeXChar.star) { break }
                            end = NSMaxRange(b.range)
                        }
                        let line = source.lineRange(for: NSRange(location: a.range.location, length: end - a.range.location))
                        let rest = source.substring(with: NSRange(location: end, length: NSMaxRange(line) - end)), before = source.substring(with: NSRange(location: line.location, length: a.range.location - line.location))
                        edits.append(((before + rest).allSatisfy(\.isWhitespace) ? line : NSRange(location: a.range.location, length: end - a.range.location), ""))
                    }
                }
            }
            walk(TeXAtom.read(text))
            for e in edits.sorted(by: { $0.range.location > $1.range.location }) { new.replaceCharacters(in: e.range, with: e.new) }
            return new as String
        }

        /// The entries with the names BibTeX's styles give to fields and types.
        private static func forBibTeX(_ file: BibFile) -> String {
            let new = NSMutableString(string: file.text as String)
            var edits: [(range: NSRange, new: String)] = []
            for e in file.entries {
                if let type = BibFields.typeAliases[e.type] { edits.append((e.typeRange, type)) }
                for f in e.fields {
                    guard let to = BibFields.aliases[f.name], e[to] == nil else { continue }
                    edits.append((f.nameRange, to))
                    if f.name == "date" { edits.append((f.value, String(file.value(f).prefix(4)))) }
                }
            }
            for e in edits.sorted(by: { $0.range.location > $1.range.location }) { new.replaceCharacters(in: e.range, with: e.new) }
            return new as String
        }
    }
}

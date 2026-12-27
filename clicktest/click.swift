import Foundation
import PDFKit
// click <folder> [-v | -keep]: Cmd-clicks (by the app's own steps, see SyncTeX.place) every word and number of
// <folder>/.leaf/build/main.pdf that stands once in the folder's sources, plus every "ditto", which must go with the word before it on
// its text line if the source has them on one line, the numbers of references, each page's number, and the heading of each list. Prints each miss, a summary, and clicks.tsv:
// page, word, x, y (from the page's top left), expected file, expected line, what it gave.
// The sources may have been edited since the PDF was made, if -keep has kept them with it before (as a typeset in Leaf does):
// a click must go to the line its word is on now, and that line lead back to the one that was typeset.
setvbuf(stdout, nil, _IOLBF, 0)
let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), pdf = root.appendingPathComponent(".leaf/build/main.pdf")
if CommandLine.arguments.contains("-keep") { Manuscript.keep(Manuscript.sources(root: root, main: "main.tex"), for: pdf); exit(0) }
// What TeX supplies itself, whether or not a source says it too.
let supplied: Set<String> = ["theorem", "chapter", "section", "figure", "table", "listing", "contents", "index", "references"]
let word = try! NSRegularExpression(pattern: #"[\p{L}\p{M}]{3,}|\d{4}"#)
func words(_ s: String) -> [(String, NSRange)] {
    let ns = s as NSString
    return word.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { (ns.substring(with: $0.range).precomposedStringWithCompatibilityMapping.lowercased(), $0.range) }
}
/// What stands for a page's text when PDFKit's own has blanks inside words (letters set apart, a
/// listing's columns): the characters without them, and where each is.
func unspaced(_ s: String) -> (String, [Int]) {
    let ns = s as NSString, at = (0..<ns.length).filter { !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: $0)) ?? " ") }
    return (at.map { ns.substring(with: NSRange(location: $0, length: 1)) }.joined(), at)
}
let madeUp = "^((br|dr|fl|gr|kl|pl|st|tr|ff|[bdfgklmnprstvz])[aeiou]){3}[nrskmt]$"
typealias Place = Manuscript.Place
/// The ranges of the text lines of `s`.
func lines(of s: String) -> [NSRange] {
    var out: [NSRange] = []
    (s as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (s as NSString).length), options: .byLines) { _, r, _, _ in out.append(r) }
    return out
}
let done = DispatchSemaphore(value: 0)
Task.detached {
    // Where each word stands in the sources: comments don't count, a .bib entry's words count for the line it starts on.
    var texts: [String: String] = [:], places: [String: [Place]] = [:]
    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)!
    while let u = e.nextObject() as? URL {
        guard ["tex", "bib"].contains(u.pathExtension), let t = String(textFile: u), let path = u.resolvingSymlinksInPath().path(inside: root) else { continue }
        texts[path] = t
        var entry = 1
        // In verbatim text % is no comment; the documents' only comments with words of their own say so.
        for (n, l) in t.components(separatedBy: "\n").enumerated() {
            if l.hasPrefix("@") { entry = n + 1 }
            let code = l.range(of: "% ").map { l[$0.upperBound...].contains("comment that does not") ? String(l[..<$0.lowerBound]) : l } ?? l
            // A command's name prints nothing, and what a definition holds prints where it is used.
            if code.range(of: #"^\\((re)?newcommand|NewDocumentCommand|DeclareMathOperator|newtheorem|theoremstyle)"#, options: .regularExpression) != nil { continue }
            let said = code.replacingOccurrences(of: #"\\[A-Za-z]+"#, with: " ", options: .regularExpression)
                + (code.range(of: #"\{img\w+\}"#, options: .regularExpression).map { r in
                    " " + ((try? String(contentsOf: root.appendingPathComponent(code[r].dropFirst().dropLast() + ".src"), encoding: .utf8)) ?? "") } ?? "")
            for w in Set(words(said).map(\.0)).subtracting(supplied) { places[w, default: []].append(Place(file: path, line: u.pathExtension == "bib" ? entry : n + 1)) }
        }
    }
    let doc = PDFDocument(url: pdf)!
    let manuscript = Manuscript(root: root, main: "main.tex", pdf: pdf)
    let records = await SyncTeX.pageRecords(pdf: pdf, manuscript: manuscript, root: root)
    var models: [Int: LayoutPage] = [:], slowest = 0.0
    var ok = 0, all = 0, seen = Set<String>(), tsv = "page\tword\tx\ty\tfile\tline\tgave\n"
    func click(_ i: Int, _ page: PDFPage, _ p: CGPoint) async -> Place? {
        let box = page.bounds(for: .mediaBox)
        guard let (place, near) = await SyncTeX.place(pageIndex: i, x: p.x - box.minX, y: box.maxY - p.y, pdf: pdf, root: root,
                                                      manuscript: manuscript, model: models[i]) else { return nil }
        guard let read = manuscript.lines(of: place.file), let text = texts[place.file] else { return place }
        // As ProjectStore carries a line over the edits since.
        let now = text.components(separatedBy: "\n").map(LayoutAlign.stripComment), line = LineDiff.line(place.line, from: read, to: now, near: near)
        let back = LineDiff.line(line, from: now, to: read)
        if back != place.line { print("  p\(i + 1) \(place.file):\(place.line) is now \(line), which leads back to \(back)") }
        return Place(file: place.file, line: line)
    }
    /// Clicks `w` at `p` and notes whether that gives one of `wanted`.
    func check(_ i: Int, _ page: PDFPage, _ w: String, _ p: CGPoint, _ wanted: [Place], _ want: Place) async {
        let got = await click(i, page, p), box = page.bounds(for: .mediaBox)
        all += 1
        if let got, wanted.contains(got) { ok += 1 } else { print("  p\(i + 1) '\(w)' want \(wanted.map { "\($0.file):\($0.line)" }.joined(separator: " or ")) got \(got.map { "\($0.file):\($0.line)" } ?? "nothing")") }
        tsv += "\(i + 1)\t\(w)\t\(Int(p.x - box.minX))\t\(Int(box.maxY - p.y))\t\(want.file)\t\(want.line)\t\(got.map { "\($0.file):\($0.line)" } ?? "-")\n"
    }
    /// Where the characters at `r` in `s`, `page`'s text, are drawn. PDFKit gives letters of text lines side by side a common
    /// box as high as all of them; the box of a letter alone it has too, but counts otherwise: a little before the place in `s`.
    func drawn(_ r: NSRange, _ s: NSString, _ page: PDFPage) -> CGRect? {
        guard let whole = page.selection(for: r)?.bounds(for: page) else { return nil }
        let boxes = (r.location..<NSMaxRange(r)).compactMap { page.selection(for: NSRange(location: $0, length: 1))?.bounds(for: page) }
        for shift in 0...min(r.location, 400) {
            let own = (r.location..<NSMaxRange(r)).map { page.characterBounds(at: $0 - shift) }
            if zip(own, boxes).allSatisfy({ abs($0.minX - $1.minX) < 1.5 && whole.insetBy(dx: -2, dy: -2).contains($0) && $0.height > 0 }) { return own.reduce(own[0]) { $0.union($1) } }
        }
        return whole
    }
    let headings = texts["main.tex"]!.components(separatedBy: "\n").enumerated().flatMap { n, l in
        [("\\tableofcontents", "Contents"), ("\\listoffigures", "List of Figures"), ("\\listoftables", "List of Tables"),
         ("\\bibliography{", "References"), ("\\begin{thebibliography}", "References"), ("\\printindex", "Index")].filter { l.hasPrefix($0.0) }.map { ($0.1, Place(file: "main.tex", line: n + 1)) }
    }
    let footcites = texts["main.tex"]!.contains("footcite")
    let citesNames = texts["main.tex"]!.contains("printbibliography") || texts["main.tex"]!.contains("natbib")
    var inReferences = !citesNames
    /// The lines of main.tex with a command ending in `command` that names `key`.
    func naming(_ key: String, _ command: String) -> [Place] {
        texts["main.tex"]!.components(separatedBy: "\n").enumerated().filter { $0.element.range(of: "(\(command))[^\\\\]*[{,]\(key)[},]", options: .regularExpression) != nil }
            .map { Place(file: "main.tex", line: $0.offset + 1) }
    }
    func citing(_ entry: Place) -> [Place] {
        naming(texts[entry.file]!.components(separatedBy: "\n")[entry.line - 1].components(separatedBy: CharacterSet(charactersIn: "{,"))[1], "cite")
    }
    // A label's number stands where the label is, and where a reference names it.
    let aux = (try? String(contentsOf: pdf.deletingPathExtension().appendingPathExtension("aux"), encoding: .utf8)) ?? ""
    var labelled: [String: [Place]] = [:]
    for l in aux.components(separatedBy: "\n") {
        let f = l.components(separatedBy: CharacterSet(charactersIn: "{}")).filter { !$0.isEmpty }
        if f.count > 2, f[0] == "\\newlabel", !f[1].contains("@"), f[2].range(of: "^\\d{4}$", options: .regularExpression) != nil { labelled[f[2]] = naming(f[1], "label|ref|see") }
    }
    let numbering = texts["main.tex"]!.components(separatedBy: "\n").firstIndex { $0.contains("\\thepage") }.map { Place(file: "main.tex", line: $0 + 1) }
    // How far the text has come in main.tex, page after page.
    var reached = 0
    for i in 0..<doc.pageCount {
        let page = doc.page(at: i)!, s = page.string ?? ""
        let t0 = Date()
        models[i] = records[i].flatMap { LayoutPage.build(page: page, pageIndex: i, manuscript: manuscript, records: $0) }
        slowest = max(slowest, Date().timeIntervalSince(t0))
        var before: (Place, CGRect)?
        let heights = words(s).compactMap { page.selection(for: $0.1)?.bounds(for: page).height }.sorted(), usual = heights.isEmpty ? 0 : heights[heights.count / 2]
        let whole = words(s), known = Set(whole.map(\.0)), (tight, at) = unspaced(s)
        let torn = places.filter { $0.value.count == 1 && !known.contains($0.key) && $0.key.range(of: madeUp, options: .regularExpression) != nil }.keys.sorted().compactMap { w -> (String, NSRange)? in
            let r = (tight as NSString).range(of: w, options: .caseInsensitive)
            return r.location == NSNotFound ? nil : (w, NSRange(location: at[r.location + r.length / 2], length: 1))
        }
        // A list's heading, and the contents' entry for it if the class makes one, go to the command that prints the list.
        for (name, command) in headings {
            for r in lines(of: s) where (s as NSString).substring(with: r).range(of: "^\(name)( \\d+)?\\s*$", options: .regularExpression) != nil {
                guard let b = page.selection(for: NSRange(location: r.location, length: name.utf16.count))?.bounds(for: page), b.height > 0.9 * usual else { continue }
                await check(i, page, name, CGPoint(x: b.midX, y: b.midY), [command], command)
            }
        }
        // The page's number, at its foot or else its head, goes to the line that prints it, else to the text nearest to it
        // (or that of the text line before, where the last one is short).
        let rows = lines(of: s).compactMap { r in page.selection(for: r).map { ($0.bounds(for: page), r) } }.filter { $0.0.height > 0 }
        ends: for (b, r) in [rows.last { (s as NSString).substring(with: $0.1) == page.label }, rows.min { $0.0.midY < $1.0.midY }, rows.max { $0.0.midY < $1.0.midY }].compactMap({ $0 }) {
            for m in [#"^[\divxlc]+(?=\s|$)"#, #"(?<=\s|^)[\divxlc]+$"#].map({ (s as NSString).range(of: $0, options: .regularExpression, range: r) }) where m.location != NSNotFound {
                guard b.height < 1.2 * usual, (s as NSString).substring(with: m) == page.label || m == r, let n = page.selection(for: m)?.bounds(for: page) else { continue }
                var wanted = numbering.map { [$0] } ?? []
                if wanted.isEmpty || m == r {
                    let known = whole.compactMap { w, r in places[w]?.count == 1 ? drawn(r, s as NSString, page).map { (places[w]![0], abs($0.midY - n.midY)) } : nil }.filter { $0.1 > 3 }
                    wanted += known.filter { $0.1 < known.map(\.1).min()! + 14 }.map(\.0)
                    for (row, _) in rows.filter({ abs($0.0.midY - b.midY) > 3 }).sorted(by: { abs($0.0.midY - b.midY) < abs($1.0.midY - b.midY) }).prefix(3) {
                        if let near = await click(i, page, CGPoint(x: min(max(n.midX, row.minX + 2), row.maxX - 2), y: row.midY)) { wanted.append(near) }
                    }
                }
                guard let want = wanted.first else { continue }
                await check(i, page, "page " + (s as NSString).substring(with: m), CGPoint(x: n.midX, y: n.midY), wanted, want)
                break ends
            }
        }
        for (n, (w, r)) in (whole + torn).enumerated() {
            if w == "references", s.contains("\nReferences\n") { inReferences = true }
            guard let b = page.selection(for: r)?.bounds(for: page), let ink = drawn(r, s as NSString, page) else { continue }
            let p = CGPoint(x: ink.midX, y: ink.midY)
            var want: Place?
            if w == "ditto" {
                if let (pl, rect) = before, abs(rect.midY - b.midY) < 3, rect.maxX <= b.minX + 1,
                   texts[pl.file]!.components(separatedBy: "\n")[pl.line - 1].contains("ditto") { want = pl }
            } else if let stands = labelled[w] {
                want = stands.first { $0.line >= reached } ?? stands.last
                before = nil
            } else if let found = places[w], found.count == 1 { want = found[0]; before = (found[0], b); seen.insert(w) } else { before = nil }
            guard let want else { continue }
            // What a citation takes from the .bib file, before the references, is printed by the lines that cite the entry.
            if texts[want.file]!.components(separatedBy: "\n")[want.line - 1].contains("printbibliography") { inReferences = true }
            // (as a full citation in a footnote does, in smaller type, below them on the page too).
            var wanted = want.file.hasSuffix(".bib") && (!inReferences || footcites && b.height < 0.98 * usual) ? citing(want) : [want]
            if n < whole.count, !footcites, wanted.count > 1, let next = wanted.first(where: { $0.line >= reached }) { wanted = [next] }
            // The number of a theorem stands beside its text.
            if labelled[w] != nil, texts["main.tex"]!.components(separatedBy: "\n")[want.line - 1].contains("\\begin") { wanted.append(Place(file: want.file, line: want.line + 1)) }
            if wanted.count == 1, wanted[0].file == "main.tex" { reached = wanted[0].line }
            await check(i, page, w, p, wanted, want)
        }
    }
    let missing = places.filter { $0.value.count == 1 && $0.key.count > 3 && !seen.contains($0.key) }.keys.sorted()
    try? tsv.write(to: root.appendingPathComponent("clicks.tsv"), atomically: true, encoding: .utf8)
    print("\(root.lastPathComponent): \(ok) of \(all) clicks right (\(String(format: "%.2f", 100 * Double(ok) / Double(max(all, 1))))%), \(doc.pageCount) pages, slowest page \(String(format: "%.2f", slowest)) s; \(missing.count) source words not found in the PDF")
    if CommandLine.arguments.contains("-v") { print("  not found: " + missing.joined(separator: " ")) }
    done.signal()
}
done.wait()

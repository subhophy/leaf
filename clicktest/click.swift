import Foundation
import PDFKit
// click <folder> [-v]: Cmd-clicks (by the app's own steps, see ProjectStore.inverseSearch) every word and number of
// <folder>/main.pdf that stands once in the folder's sources, plus every "ditto", which must go with the word before it on
// its text line if the source has them on one line. Prints each miss, a summary, and clicks.tsv:
// page, word, x, y (from the page's top left), expected file, expected line, what it gave.
setvbuf(stdout, nil, _IOLBF, 0)
let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), pdf = root.appendingPathComponent("main.pdf")
let word = try! NSRegularExpression(pattern: #"[\p{L}\p{M}]{3,}|\d{4}"#)
func words(_ s: String) -> [(String, NSRange)] {
    let ns = s as NSString
    return word.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { (ns.substring(with: $0.range).precomposedStringWithCompatibilityMapping.lowercased(), $0.range) }
}
struct Place: Equatable { let file: String, line: Int }
let done = DispatchSemaphore(value: 0)
Task.detached {
    // Where each word stands in the sources: comments don't count, a .bib entry's words count for the line it starts on.
    var texts: [String: String] = [:], places: [String: [Place]] = [:]
    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    while let u = e.nextObject() as? URL {
        guard ["tex", "bib"].contains(u.pathExtension), let t = String(textFile: u), let path = u.resolvingSymlinksInPath().path(inside: root) else { continue }
        texts[path] = t
        var entry = 1
        // In verbatim text % is no comment; the documents' only comments with words of their own say so.
        for (n, l) in t.components(separatedBy: "\n").enumerated() {
            if l.hasPrefix("@") { entry = n + 1 }
            let code = l.range(of: "% ").map { l[$0.upperBound...].contains("comment that does not") ? String(l[..<$0.lowerBound]) : l } ?? l
            for w in Set(words(code).map(\.0)) { places[w, default: []].append(Place(file: path, line: u.pathExtension == "bib" ? entry : n + 1)) }
        }
    }
    let doc = PDFDocument(url: pdf)!, main = texts["main.tex"]!
    let outline = TeXOutline.read(root: root, main: "main.tex", open: nil).items
    var records: [String: [Int: SyncTeX.PageRecords]] = [:], models: [String: LayoutPage] = [:], dead = Set<String>()
    var ok = 0, all = 0, slowest = 0.0, seen = Set<String>(), tsv = "page\tword\tx\ty\tfile\tline\tgave\n"
    func click(_ i: Int, _ page: PDFPage, _ p: CGPoint) async -> Place? {
        let box = page.bounds(for: .mediaBox)
        guard let (file, line) = await SyncTeX.inverse(pageIndex: i, x: p.x - box.minX, y: box.maxY - p.y, pdf: pdf, root: root) else { return nil }
        if let list = WrittenList(rawValue: file.pathExtension) {
            return list.origin(ofLine: line, in: file, outline: outline, main: "main.tex", text: main, root: root).map { Place(file: $0.file, line: $0.line) }
        }
        let path = file.path(inside: root) ?? file.path
        guard let text = texts[path] else { return Place(file: path, line: line) }
        let key = "\(path)|\(i)"
        if models[key] == nil, !dead.contains(key) {
            let t0 = Date()
            if records[path] == nil { records[path] = await SyncTeX.pageRecords(pdf: pdf, file: file, root: root) }
            let r = records[path]![i]
            models[key] = r?.range.flatMap { LayoutPage.build(page: page, pageIndex: i, text: text, found: $0, records: r) }
            if models[key] == nil { dead.insert(key) }
            slowest = max(slowest, Date().timeIntervalSince(t0))
        }
        if let l = models[key]?.line(at: p, on: page) { return Place(file: path, line: l) }
        return Place(file: path, line: SyncTeX.refinementRange(forResultLine: line, in: text)?.lowerBound ?? line)
    }
    for i in 0..<doc.pageCount {
        let page = doc.page(at: i)!, box = page.bounds(for: .mediaBox), s = page.string ?? ""
        var before: (Place, CGRect)?
        for (w, r) in words(s) {
            guard let sel = page.selection(for: r) else { continue }
            let b = sel.bounds(for: page), p = CGPoint(x: b.midX, y: b.midY)
            var want: Place?
            if w == "ditto" {
                if let (pl, rect) = before, abs(rect.midY - b.midY) < 3, rect.maxX <= b.minX + 1,
                   texts[pl.file]!.components(separatedBy: "\n")[pl.line - 1].contains("ditto") { want = pl }
            } else if let found = places[w], found.count == 1 { want = found[0]; before = (found[0], b); seen.insert(w) } else { before = nil }
            guard let want else { continue }
            let got = await click(i, page, p)
            all += 1
            if got == want { ok += 1 } else { print("  p\(i + 1) '\(w)' want \(want.file):\(want.line) got \(got.map { "\($0.file):\($0.line)" } ?? "nothing")") }
            tsv += "\(i + 1)\t\(w)\t\(Int(p.x - box.minX))\t\(Int(box.maxY - p.y))\t\(want.file)\t\(want.line)\t\(got.map { "\($0.file):\($0.line)" } ?? "-")\n"
        }
    }
    let missing = places.filter { $0.value.count == 1 && $0.key.count > 3 && !seen.contains($0.key) }.keys.sorted()
    try? tsv.write(to: root.appendingPathComponent("clicks.tsv"), atomically: true, encoding: .utf8)
    print("\(root.lastPathComponent): \(ok) of \(all) clicks right (\(String(format: "%.2f", 100 * Double(ok) / Double(max(all, 1))))%), \(doc.pageCount) pages, slowest page \(String(format: "%.2f", slowest)) s; \(missing.count) source words not found in the PDF")
    if CommandLine.arguments.contains("-v") { print("  not found: " + missing.joined(separator: " ")) }
    done.signal()
}
done.wait()

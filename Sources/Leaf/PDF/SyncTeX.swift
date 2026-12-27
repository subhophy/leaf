import CoreGraphics
import Foundation
import PDFKit

/// Where to flash a highlight in the PDF after a forward search.
/// `rects` are in PDFKit page space (points, origin bottom-left of the media box).
struct SyncTeXTarget: Equatable {
    let id = UUID()
    let pageIndex: Int
    let rects: [CGRect]
    /// Every page SyncTeX associates with the line, sorted (beamer overlays give several).
    var pages: [Int] = []
}

/// Thin wrapper around TeX Live's `synctex` command-line tool.
///
/// SyncTeX coordinates are big points (1/72 in) measured from the TOP-left corner of the
/// page; PDFKit measures from the BOTTOM-left. With page height h:
///     y_pdfkit = h − y_synctex.
/// A box reported by `synctex view` has its reference point (h, v) on the baseline, width W
/// and height H above the baseline, so in PDFKit space it is
///     CGRect(x: h, y: pageHeight − v, width: W, height: H).
enum SyncTeX {
    /// Source line → PDF location. Needs the `.synctex.gz` next to the PDF (we compile with -synctex=1).
    static func forward(file: URL, line: Int, column: Int = 0, pdf: URL, root: URL,
                        pageHeight: (Int) -> CGFloat?) async -> SyncTeXTarget? {
        let rel = file.path(inside: root) ?? file.lastPathComponent
        // synctex matches the input name as TeX recorded it; try the absolute path, then relative forms.
        for name in [file.path, rel, "./" + rel] {
            let r = await Shell.run("synctex", ["view", "-i", "\(line):\(column):\(name)", "-o", pdf.path], cwd: root)
            let records = parse(r.stdout)
            guard let first = records.first, let page = first["Page"].flatMap(Int.init) else { continue }
            let pageIndex = page - 1
            guard let ph = pageHeight(pageIndex) else { return nil }
            // synctex returns many records: zero-size glue (v = 0, H = 0), page-sized boxes and
            // duplicates. Keep real line boxes only, and highlight just the first one.
            var seen = Set<String>()
            let rects: [CGRect] = records.filter { $0["Page"].flatMap(Int.init) == page }.compactMap { rec in
                guard let h = rec["h"].flatMap(Double.init), let v = rec["v"].flatMap(Double.init),
                      let w = rec["W"].flatMap(Double.init), let hh = rec["H"].flatMap(Double.init),
                      v > 0, hh > 0, w > 0, hh < Double(ph) / 3, v <= Double(ph) else { return nil }
                guard seen.insert(String(format: "%.1f %.1f %.1f %.1f", h, v, w, hh)).inserted else { return nil }
                return CGRect(x: h, y: Double(ph) - v - 2, width: w, height: hh + 4)
            }
            var pages: [Int] = []
            for rec in records { if let p = rec["Page"].flatMap(Int.init), !pages.contains(p - 1) { pages.append(p - 1) } }
            return SyncTeXTarget(pageIndex: pageIndex, rects: Array(rects.prefix(1)), pages: pages.sorted())
        }
        return nil
    }

    /// The place in the source of what a page shows at (`x`, `y`), in SyncTeX coordinates: that of
    /// the glyph there, from the page's text alignment `model`, else what SyncTeX itself says (for a
    /// frame or display, which it credits to the `\end`, where that starts), and the words there.
    /// Nil in a file TeX wrote.
    static func place(pageIndex: Int, x: Double, y: Double, pdf: URL, root: URL, manuscript: Manuscript,
                      model: LayoutPage?) async -> (place: Manuscript.Place, words: [String])? {
        var number: Int?, words: [String] = []
        if let model, let page = PDFDocument(url: pdf)?.page(at: pageIndex) {
            let box = page.bounds(for: .mediaBox)
            let p = CGPoint(x: box.minX + x, y: box.maxY - y)
            (number, words) = (model.line(at: p), model.words(at: p))
        }
        if number == nil {
            guard let (file, line) = await inverse(pageIndex: pageIndex, x: x, y: y, pdf: pdf, root: root) else { return nil }
            let path = file.path(inside: root) ?? file.path
            guard let found = manuscript.number(path, line) else {
                return file.deletingPathExtension() == pdf.deletingPathExtension() ? nil : (.init(file: path, line: line), words)
            }
            number = manuscript.environments.first { $0.end == found && collectingEnvironments.contains($0.name) }?.begin ?? found
        }
        return number.map { (WrittenList.origin(of: $0, in: manuscript, root: root) ?? manuscript.places[$0 - 1], words) }
    }

    /// PDF location → source file and line. `x`, `y` are SyncTeX coordinates (top-left origin).
    static func inverse(pageIndex: Int, x: Double, y: Double, pdf: URL, root: URL) async -> (URL, Int)? {
        let r = await Shell.run("synctex", ["edit", "-o", "\(pageIndex + 1):\(x):\(y):\(pdf.path)"], cwd: root)
        guard let rec = parse(r.stdout).first,
              let input = rec["Input"], let line = rec["Line"].flatMap(Int.init), line > 0 else { return nil }
        var url = (input.hasPrefix("/") ? URL(fileURLWithPath: input) : root.appendingPathComponent(input))
            .standardizedFileURL.resolvingSymlinksInPath()
        // Map back under `root` as the app spells it (e.g. /tmp vs /private/tmp), so the same
        // file isn't opened twice under two names.
        if let rel = url.path(inside: root) { url = root.appendingPathComponent(rel) }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, line)
    }

    /// `synctex` prints blocks of `Key:value` lines; a new block starts at each `Output:` line.
    static func parse(_ out: String) -> [[String: String]] {
        var records: [[String: String]] = []
        var cur: [String: String] = [:]
        for raw in out.split(separator: "\n") {
            guard let colon = raw.firstIndex(of: ":") else { continue }
            let key = String(raw[..<colon]), value = String(raw[raw.index(after: colon)...])
            if key == "Output", !cur.isEmpty { records.append(cur); cur = [:] }
            if ["Output", "Input", "Page", "Line", "Column", "x", "y", "h", "v", "W", "H"].contains(key) {
                cur[key] = value
            }
        }
        if !cur.isEmpty { records.append(cur) }
        return records.filter { $0["Page"] != nil || $0["Line"] != nil }
    }
}

extension SyncTeX {
    /// Environments whose body TeX reads as a macro argument before typesetting it. SyncTeX then
    /// attributes everything inside to the `\end{…}` line: beamer frames, and amsmath displays.
    static let collectingEnvironments: Set<String> = [
        "frame", "equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*",
        "flalign", "flalign*", "alignat", "alignat*", "eqnarray", "eqnarray*",
    ]

    struct EnvSpan { let name: String; let begin: Int; let end: Int }   // 1-based lines

    /// All environments in `text`, outermost first for equal starts: one pass of one pattern over
    /// `text` (without its comments), whatever its length.
    static func environments(in text: String) -> [EnvSpan] {
        let code = text as NSString
        let index = LineIndex(code)
        let re = try! NSRegularExpression(pattern: #"\\(begin|end)\{([^}\n]+)\}"#)
        var stack: [(String, Int)] = [], spans: [EnvSpan] = []
        for m in re.matches(in: code as String, range: NSRange(location: 0, length: code.length)) {
            let kind = code.substring(with: m.range(at: 1)), name = code.substring(with: m.range(at: 2))
            let line = index.line(at: m.range.location)
            if kind == "begin" { stack.append((name, line)) }
            else if let k = stack.lastIndex(where: { $0.0 == name }) {
                spans.append(EnvSpan(name: name, begin: stack[k].1, end: line))
                stack.removeSubrange(k...)
            }
        }
        return spans.sorted { $0.begin < $1.begin || ($0.begin == $1.begin && $0.end > $1.end) }
    }

    /// What SyncTeX records of the document's files on one page, in the order TeX shipped it out.
    struct PageRecords {
        /// The line of every record, numbered as in the manuscript.
        var lines: [Int32] = []
        /// The vertical boxes, inner ones first.
        var boxes: [Box] = []
        /// The recorded lines, each with those before it that no page has a record of: TeX credits
        /// what it reads as a whole to the line where that ends.
        var printed = IndexSet()
        /// The box of what the page shows between its head and foot. TeX makes those as it ships the
        /// page out, so they get the page's own line, but for what they show of boxes made before.
        var body: CGRect? {
            func made(_ s: ArraySlice<Int32>) -> Int { s.count { $0 != lines[0] } }
            let all = made(lines[...])
            return all == 0 ? nil : boxes.first { 10 * made(lines[$0.records]) >= 9 * all }?.rect
        }
        /// The lines of the references, if TeX prints them from memory (see `WrittenList.references`).
        var references: [CGRect] = []

        /// `rect` in big points from the page's top-left corner; `records` are the box's own
        /// (the first) and those inside it.
        struct Box { let rect: CGRect; let records: Range<Int> }

        /// The boxes that hold all an environment prints here: a float (which TeX moves away
        /// from the text around it), a minipage, a table. TeX credits a box to the line where it
        /// ends, so the environment is the innermost one that ends there and spans the box's
        /// records. What SyncTeX credits whole to its last line (a beamer frame) tells nothing
        /// apart, and one with lines recorded elsewhere on the page too is only partly in the box.
        func blocks(_ environments: [EnvSpan]) -> [PageBlock] {
            let ending = Dictionary(grouping: environments, by: \.end)
            // What TeX makes as it ships the page out (a leader's box) gets the page's own line.
            let shipped = lines.first
            return boxes.compactMap { box in
                let end = Int(lines[box.records.lowerBound]), inside = lines[box.records].filter { $0 != shipped || $0 == lines[box.records.lowerBound] }
                guard let candidates = ending[end], let first = inside.min().map(Int.init), first < end, Int(inside.max()!) == end,
                      let env = candidates.filter({ $0.begin <= first && $0.name != "document" }).max(by: { $0.begin < $1.begin })
                else { return nil }
                func strays(_ s: ArraySlice<Int32>) -> Bool { s.contains { env.begin < $0 && $0 < env.end } }
                guard !strays(lines[..<box.records.lowerBound]), !strays(lines[box.records.upperBound...]) else { return nil }
                return PageBlock(rect: box.rect, lines: env.begin...env.end)
            }
        }
    }

    /// A box on a page (big points from its top-left corner) and the source lines that print in it.
    struct PageBlock { let rect: CGRect; let lines: ClosedRange<Int> }

    /// What SyncTeX records of `manuscript`'s lines on each page (0-based), read straight from the
    /// `.synctex(.gz)` next to `pdf`.
    static func pageRecords(pdf: URL, manuscript: Manuscript, root: URL) async -> [Int: PageRecords] {
        let base = pdf.deletingPathExtension()
        let gz = base.appendingPathExtension("synctex.gz"), plain = base.appendingPathExtension("synctex")
        let body: String
        if FileManager.default.fileExists(atPath: gz.path) {
            let r = await Shell.run("gzip", ["-dc", gz.path], cwd: root)
            guard r.ok else { return [:] }
            body = r.stdout
        } else if let s = try? String(contentsOf: plain, encoding: .utf8) {
            body = s
        } else { return [:] }
        // A .synctex runs to millions of lines: read its bytes, not Characters.
        let b = Array(body.utf8), n = b.count
        /// The files of the manuscript, by the number SyncTeX gives them.
        var files: [Int: String] = [:], page = -1, out: [Int: PageRecords] = [:]
        var current = PageRecords()
        /// The boxes still open: where each begins in `current.lines`, and its place if it is a
        /// vertical box of one of the files, or a line of the references.
        var open: [(start: Int, rect: CGRect?)] = []
        let printing = manuscript.unnamedReferences.map { $0.lowerBound - 1 }
        let point = 65536 * 72.27 / 72      // TeX's units in a big point
        /// Where XeTeX's places are counted from, and whether a vertical box's is its top, as in LuaTeX.
        var offset = CGPoint.zero, fromTop = false
        /// The number at `i` (digits only) and the index after it.
        func number(at i: Int) -> (Int, Int)? {
            var k = i, v = 0
            while k < n, b[k] >= 48, b[k] <= 57 { v = v * 10 + Int(b[k] - 48); k += 1 }
            return k > i ? (v, k) : nil
        }
        /// The place in "…:h,v:W,H,D", a box's record: H above the baseline v, D below it.
        func rect(at i: Int, _ end: Int, isVertical: Bool) -> CGRect? {
            let f = b[i..<end].split(whereSeparator: { $0 == 58 || $0 == 44 })
                .compactMap { Double(String(decoding: $0, as: UTF8.self)) }.map { $0 / point }
            guard f.count == 5, f[2] > 0, f[3] + f[4] > 0 else { return nil }
            // The page's own box, the first, can't reach above the page.
            if isVertical, current.lines.count == 1 { fromTop = f[1] < f[3] }
            return CGRect(x: offset.x + f[0], y: offset.y + f[1] - (isVertical && fromTop ? 0 : f[3]), width: f[2], height: f[3] + f[4])
        }
        let records: Set<UInt8> = Set("[(hvxkg$".utf8), input = Array("Input:".utf8), offsets = Array(" Offset:".utf8)
        var i = 0
        while i < n {
            let start = i
            while i < n, b[i] != 10 { i += 1 }
            let end = i
            i += 1
            guard end > start else { continue }
            let c = b[start]
            if end - start > input.count, Array(b[start..<start + input.count]) == input {
                // "Input:<tag>:<path>"
                if let (tag, k) = number(at: start + input.count), k < end, b[k] == 58,
                   let path = URL(fileURLWithPath: String(decoding: b[(k + 1)..<end], as: UTF8.self), relativeTo: root).path(inside: root) {
                    files[tag] = path
                }
                continue
            }
            if end - start > offsets.count, Array(b[(start + 1)..<(start + 1 + offsets.count)]) == offsets, let (v, _) = number(at: start + 1 + offsets.count) {
                if c == 88 { offset.x = Double(v) / point } else { offset.y = Double(v) / point }                     // X Y
                continue
            }
            if c == 123 {                                                                     // {
                if let (p, _) = number(at: start + 1) { page = p - 1; current = PageRecords(); open = [] }
                continue
            }
            if c == 125 {                                                                     // }
                if page >= 0, !current.lines.isEmpty { out[page] = current }
                page = -1
                continue
            }
            if c == 93 || c == 41 {                                                           // ] )
                guard let box = open.popLast(), let rect = box.rect else { continue }
                let records = box.start..<current.lines.count
                if c == 93 {
                    current.boxes.append(.init(rect: rect, records: records))
                } else if current.lines[records].allSatisfy({ Int($0) == printing }) {
                    current.references.append(rect)
                }
                continue
            }
            guard page >= 0, records.contains(c) else { continue }
            if c == 91 || c == 40 { open.append((current.lines.count, nil)) }                 // [ (
            // "<type><tag>,<line>:…"
            guard let (tag, k) = number(at: start + 1), k < end, b[k] == 44, let file = files[tag],
                  let (written, after) = number(at: k + 1), let line = manuscript.number(file, written) else { continue }
            current.lines.append(Int32(clamping: line))
            if c == 91 || line == printing && c == 40 { open[open.count - 1].rect = rect(at: after, end, isVertical: c == 91) }
        }
        let recorded = IndexSet(out.values.flatMap { Set($0.lines) }.map { Int($0) })
        return out.mapValues { page in
            var page = page
            for line in Set(page.lines).map({ Int($0) }) {
                page.printed.insert(integersIn: (recorded.integerLessThan(line) ?? line - 1) + 1...line)
            }
            return page
        }
    }
}

/// Page heights of a PDF, read once per search (SyncTeX needs them to flip the y axis).
struct PDFPageHeights {
    private let heights: [CGFloat]
    init(url: URL) {
        guard let doc = CGPDFDocument(url as CFURL) else { heights = []; return }
        heights = (0..<doc.numberOfPages).map { i in
            doc.page(at: i + 1)?.getBoxRect(.mediaBox).height ?? 0      // CGPDF pages are 1-based
        }
    }
    func height(of index: Int) -> CGFloat? { heights.indices.contains(index) ? heights[index] : nil }
}

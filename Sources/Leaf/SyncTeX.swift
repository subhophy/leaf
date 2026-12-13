import CoreGraphics
import Foundation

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

    /// All collecting environments in `text`, outermost first for equal starts: one pass of one
    /// pattern over the text with its comments blanked, whatever its length.
    static func collectingSpans(in text: String) -> [EnvSpan] {
        let code = TeXChar.uncommented(text) as NSString
        let index = LineIndex(code)
        let re = try! NSRegularExpression(pattern: #"\\(begin|end)\{([^}\n]+)\}"#)
        var stack: [(String, Int)] = [], spans: [EnvSpan] = []
        for m in re.matches(in: code as String, range: NSRange(location: 0, length: code.length)) {
            let kind = code.substring(with: m.range(at: 1)), name = code.substring(with: m.range(at: 2))
            guard collectingEnvironments.contains(name) else { continue }
            let line = index.line(at: m.range.location)
            if kind == "begin" { stack.append((name, line)) }
            else if let k = stack.lastIndex(where: { $0.0 == name }) {
                spans.append(EnvSpan(name: name, begin: stack[k].1, end: line))
                stack.removeSubrange(k...)
            }
        }
        return spans.sorted { $0.begin < $1.begin || ($0.begin == $1.begin && $0.end > $1.end) }
    }

    /// Inverse search landed on `line`; if that is the `\end` of a collecting environment,
    /// return the environment's line range to refine within.
    static func refinementRange(forResultLine line: Int, in text: String) -> ClosedRange<Int>? {
        collectingSpans(in: text).first { $0.end == line }.map { $0.begin...$0.end }
    }

    /// The first line of the paragraph that contains `line`. TeX breaks a paragraph into lines only
    /// when it ends, so SyncTeX credits all of its text to the line where it ends (a display, a
    /// blank line); the text itself can start several lines earlier. Walk back over text lines,
    /// stopping at a blank line or an `\end{…}` (the previous block is over), or after a line that
    /// opens the paragraph (`\begin{…}`, `\item`, a heading).
    static func paragraphStart(of line: Int, in text: String) -> Int {
        let src = text.components(separatedBy: "\n")
        let opens = #"^\s*\\(begin|item|(sub)*section|chapter|paragraph|par\b|noindent|maketitle|frametitle)"#
        func code(_ n: Int) -> String { LayoutAlign.stripComment(src[n - 1]) }
        var lo = min(max(line, 1), src.count)
        while lo > 1, code(lo).range(of: opens, options: .regularExpression) == nil {
            let prev = code(lo - 1)
            if prev.trimmingCharacters(in: .whitespaces).isEmpty
                || prev.range(of: #"^\s*\\end\b"#, options: .regularExpression) != nil { break }
            lo -= 1
        }
        return lo
    }

    /// For each page (0-based), the first and last line of `file` that SyncTeX records anything
    /// for on that page, read straight from the `.synctex(.gz)` next to `pdf`. Exact, unlike
    /// sampling points with `synctex edit`, which can miss a display at the top of the page.
    static func pageLineRanges(pdf: URL, file: URL, root: URL) async -> [Int: ClosedRange<Int>] {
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
        let wanted = file.standardizedFileURL.resolvingSymlinksInPath().path
        let b = Array(body.utf8), n = b.count
        var tags = Set<Int>(), page = -1, out: [Int: ClosedRange<Int>] = [:]
        /// The number at `i` (digits only) and the index after it.
        func number(at i: Int) -> (Int, Int)? {
            var k = i, v = 0
            while k < n, b[k] >= 48, b[k] <= 57 { v = v * 10 + Int(b[k] - 48); k += 1 }
            return k > i ? (v, k) : nil
        }
        let records: Set<UInt8> = Set("[(hvxkg$".utf8), input = Array("Input:".utf8)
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
                   URL(fileURLWithPath: String(decoding: b[(k + 1)..<end], as: UTF8.self))
                       .standardizedFileURL.resolvingSymlinksInPath().path == wanted {
                    tags.insert(tag)
                }
                continue
            }
            if c == 123 { if let (p, _) = number(at: start + 1) { page = p - 1 }; continue }     // {
            if c == 125 { page = -1; continue }                                               // }
            // "<type><tag>,<line>:…"
            guard page >= 0, records.contains(c), let (tag, k) = number(at: start + 1), k < end, b[k] == 44,
                  tags.contains(tag), let (line, _) = number(at: k + 1), line > 0 else { continue }
            if let r = out[page] { out[page] = min(r.lowerBound, line)...max(r.upperBound, line) }
            else { out[page] = line...line }
        }
        return out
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

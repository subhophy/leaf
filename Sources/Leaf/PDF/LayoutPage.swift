import CoreGraphics
import Foundation
import PDFKit

/// A PDF page's glyphs, each tagged with the source line that produced it (see `LayoutAlign`).
struct LayoutPage {
    let pageIndex: Int
    let glyphs: [LayoutAlign.Glyph]
    let lines: [Int?]
    /// UTF-16 offset in `page.string` → glyph index, for PDFKit's own hit testing.
    let glyphAtOffset: [Int: Int]

    /// Glyphs in content-stream order. Characters and their boxes come from PDFKit (the box from
    /// `selection(for:)`, since `characterBounds(at:)` drifts from the string's indices where
    /// PDFKit inserts line breaks); PDFKit's own order is a reading order, so we re-sort by the
    /// order in which the content stream draws them (`PDFStreamOrder`).
    static func glyphs(on page: PDFPage) -> (glyphs: [LayoutAlign.Glyph], offsets: [Int: Int]) {
        guard let s = page.string else { return ([], [:]) }
        let ns = s as NSString
        var out: [LayoutAlign.Glyph] = [], offsets: [Int: Int] = [:]
        var i = 0
        while i < ns.length {
            let r = ns.rangeOfComposedCharacterSequence(at: i)
            defer { i = r.location + r.length }
            let ch = ns.substring(with: r)
            if ch.allSatisfy({ $0.isWhitespace || $0.isNewline }) { continue }
            guard let sel = page.selection(for: r) else { continue }
            let rect = sel.bounds(for: page)
            offsets[r.location] = out.count
            out.append(LayoutAlign.Glyph(scalars: LayoutAlign.normalize(ch), rect: rect))
        }
        guard let cg = page.pageRef else { return (out, offsets) }
        let stream = PDFStreamOrder.glyphs(page: cg)
        guard !stream.isEmpty else { return (out, offsets) }
        let rank = PDFStreamOrder.streamRank(of: out.map(\.rect), stream: stream)
        let order = out.indices.sorted { (rank[$0], $0) < (rank[$1], $1) }
        var newIndex = [Int](repeating: 0, count: out.count)
        for (k, old) in order.enumerated() { newIndex[old] = k }
        return (order.map { out[$0] }, offsets.mapValues { newIndex[$0] })
    }

    /// Align `page` against the source lines of `text` that can print on it: `found`, what SyncTeX
    /// records there, widened to whole frames, displays and blocks, and back to the start of the
    /// first paragraph (SyncTeX credits a paragraph's text to the line where it ends, so the true
    /// lines can lie before). What prints inside a block is aligned with the block's own lines,
    /// and the rest with the rest, since TeX may have moved the block away from its place in the
    /// source. Nil if the page is too large to align.
    static func build(page: PDFPage, pageIndex: Int, text: String, found: ClosedRange<Int>,
                      records: SyncTeX.PageRecords?) -> LayoutPage? {
        let environments = SyncTeX.environments(in: text)
        let blocks = records?.blocks(environments) ?? []
        var lo = found.lowerBound, hi = found.upperBound
        for s in environments.filter({ SyncTeX.collectingEnvironments.contains($0.name) }).map({ $0.begin...$0.end })
            + blocks.map(\.lines) {
            if s.contains(lo) { lo = s.lowerBound }
            if s.contains(hi) { hi = s.upperBound }
        }
        lo = SyncTeX.paragraphStart(of: lo, in: text)
        // The title is on this page if its command, or the end of the environment around it, is.
        let title = LayoutAlign.titleLine(text, in: lo...hi).map { t in
            let end = environments.filter { $0.name != "document" && $0.begin <= t && t <= $0.end }.map(\.end).min() ?? t
            let read = LayoutAlign.lineRead(after: end, in: text)
            return records?.lines.contains { t <= $0 && $0 <= read } ?? true
        } ?? false
        let (g, offsets) = glyphs(on: page)
        let src = LayoutAlign.sourceLines(text, range: lo...hi, LayoutAlign.context(for: text), title: title)
        let box = page.bounds(for: .mediaBox)
        let inner = blocks.sorted { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        // Each glyph belongs to the smallest block around it, each line to the shortest one.
        let glyphsIn = Dictionary(grouping: g.indices) { k -> ClosedRange<Int>? in
            let p = CGPoint(x: g[k].rect.midX - box.minX, y: box.maxY - g[k].rect.midY)
            return inner.first { $0.rect.insetBy(dx: -1, dy: -1).contains(p) }?.lines
        }
        let spans = Set(glyphsIn.keys.compactMap { $0 }).sorted { $0.count < $1.count }
        let linesIn = Dictionary(grouping: src) { l in spans.first { $0.contains(l.line) } }
        var lines = [Int?](repeating: nil, count: g.count)
        for (span, members) in glyphsIn {
            guard let found = LayoutAlign.align(glyphs: members.map { g[$0] }, lines: linesIn[span] ?? []) else { return nil }
            for (k, line) in zip(members, found) { lines[k] = line }
        }
        return LayoutPage(pageIndex: pageIndex, glyphs: g, lines: lines, glyphAtOffset: offsets)
    }

    /// The source line under a point (PDFKit page space): the glyph PDFKit hit-tests there, else
    /// (a click between glyphs) the nearest glyph within a few points that has a line.
    func line(at p: CGPoint, on page: PDFPage) -> Int? {
        // On a glyph: its line, or nil for text no source line prints (page numbers, \today),
        // which leaves the answer to SyncTeX.
        let idx = page.characterIndex(at: p)
        if idx >= 0, let k = glyphAtOffset[idx], glyphs[k].rect.insetBy(dx: -1, dy: -1).contains(p) {
            return lines[k]
        }
        var best: (Int, CGFloat)?
        for (k, g) in glyphs.enumerated() where lines[k] != nil && g.rect.width > 0.5 && !g.scalars.isEmpty {
            let r = g.rect
            let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
            // vertical distance counts double: a click belongs to the text line it is on
            let d = dx + 2 * dy
            if d < (best?.1 ?? .infinity) { best = (k, d) }
        }
        guard let best, best.1 <= 8 else { return nil }
        return lines[best.0]
    }

    /// Boxes to highlight for a source line: its glyphs, merged per text line.
    func rects(for line: Int) -> [CGRect] {
        var out: [CGRect] = []
        for k in mainRun(of: line) {
            let g = glyphs[k]
            guard g.rect.width > 0, !g.scalars.isEmpty else { continue }
            if let i = out.lastIndex(where: { abs($0.midY - g.rect.midY) < 0.5 * max($0.height, g.rect.height)
                                              && g.rect.minX - $0.maxX < 2 * g.rect.height }) {
                out[i] = out[i].union(g.rect)
            } else {
                out.append(g.rect)
            }
        }
        return out.map { $0.insetBy(dx: -1.5, dy: -1.5) }
    }

    /// The glyphs of `line` that form its one printed passage. A source line prints as one
    /// stretch of the content stream (TeX sets a paragraph in order), so glyphs of the line that
    /// sit far from the rest in stream order, past many glyphs of other lines, are alignment
    /// strays or text printed elsewhere (a footnote's text). Split where the glyphs of other
    /// lines in between exceed max(8, n/2), n = the line's glyph count, and keep the largest
    /// part (the earlier one on a tie).
    func mainRun(of line: Int) -> [Int] {
        let mine = lines.indices.filter { lines[$0] == line }
        guard mine.count > 1 else { return mine }
        let limit = max(8, mine.count / 2)
        var parts: [[Int]] = [[mine[0]]]
        for (a, b) in zip(mine, mine.dropFirst()) {
            let others = lines[(a + 1)..<b].filter { $0 != nil }.count   // unaligned glyphs don't count
            if others > limit { parts.append([b]) } else { parts[parts.count - 1].append(b) }
        }
        return parts.max { $0.count < $1.count || ($0.count == $1.count && $0[0] > $1[0]) } ?? mine
    }

    /// Source lines that print something on this page.
    var shownLines: Set<Int> { Set(lines.compactMap { $0 }) }
}

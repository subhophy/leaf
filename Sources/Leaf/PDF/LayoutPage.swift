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
    static func glyphs(on page: PDFPage, drawn: [CGSize]) -> (glyphs: [LayoutAlign.Glyph], offsets: [Int: Int]) {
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
        let stream = PDFStreamOrder.read(page: cg, drawn: drawn)
        guard !stream.glyphs.isEmpty || !stream.pictures.isEmpty else { return (out, offsets) }
        let rank = PDFStreamOrder.streamRank(of: out.map(\.rect), stream: stream.glyphs)
        // A picture is one symbol, whatever text it holds: its glyphs give way to it.
        let picture = rank.map { r in stream.pictures.firstIndex { $0.glyphs.contains(Int(max(r, 0))) } }
        let place = rank.enumerated().map { k, r in picture[k].map { out.count + $0 } ?? k }
        let symbols = LayoutAlign.normalize(LayoutAlign.picture)
        out += stream.pictures.map { LayoutAlign.Glyph(scalars: symbols, rect: $0.rect) }
        let ranks = rank + stream.pictures.map { Double($0.glyphs.lowerBound) - 0.5 }
        var order = out.indices.filter { $0 >= rank.count || picture[$0] == nil }.sorted { (ranks[$0], $0) < (ranks[$1], $1) }
        // Arabic or Hebrew can be drawn from left to right: put each stretch in its reading order.
        for run in LayoutAlign.runs(order.map { out[$0] }) {
            for part in order[run.glyphs].split(whereSeparator: { !out[$0].isRightToLeft }) where part.count > 1 {
                order.replaceSubrange(part.startIndex..<part.endIndex, with: part.sorted { out[$0].rect.midX > out[$1].rect.midX })
            }
        }
        var newIndex = [Int](repeating: 0, count: out.count)
        for (k, old) in order.enumerated() { newIndex[old] = k }
        return (order.map { out[$0] }, offsets.mapValues { newIndex[place[$0]] })
    }

    /// Align `page` against the lines of `manuscript` that can print on it: those SyncTeX records
    /// there, from the start of their paragraph, and all of the frames, displays and blocks they
    /// are in. What prints inside a block is aligned with the block's own lines, and the rest with
    /// the rest, since TeX may have moved the block away from its place in the source. Nil if the
    /// page is too large to align.
    static func build(page: PDFPage, pageIndex: Int, manuscript: Manuscript, records: SyncTeX.PageRecords) -> LayoutPage? {
        let environments = manuscript.environments
        var blocks = records.blocks(environments)
        let recorded = IndexSet(Set(records.lines).map { Int($0) })
        var candidates = records.printed
        if let list = manuscript.unnamedReferences { candidates.remove(integersIn: list) }
        for line in recorded { candidates.insert(integersIn: manuscript.paragraphStart(of: line)...line) }
        for s in environments.filter({ SyncTeX.collectingEnvironments.contains($0.name) }).map({ $0.begin...$0.end })
            + blocks.map(\.lines) where recorded.intersects(integersIn: s) { candidates.insert(integersIn: s) }
        // The title is on this page if its command, or the end of the environment around it, is.
        // SyncTeX can credit it to the line TeX has read after it.
        let title = LayoutAlign.titleLine(manuscript.lines).flatMap { t in
            let end = environments.filter { $0.name != "document" && $0.begin <= t && t <= $0.end }.map(\.end).min() ?? t
            return recorded.intersects(integersIn: t...LayoutAlign.lineRead(after: end, in: manuscript.lines)) ? t : nil
        }
        let (g, offsets) = glyphs(on: page, drawn: manuscript.drawn)
        let src = LayoutAlign.sourceLines(manuscript, candidates, title: title) + LayoutAlign.closingLines(manuscript, candidates)
        let box = page.bounds(for: .mediaBox)
        if let list = manuscript.unnamedReferences { blocks += records.references.map { .init(rect: $0, lines: list) } }
        let inner = blocks.sorted { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }
        // Each glyph belongs to the smallest block around it, each line to the shortest one.
        let glyphsIn = Dictionary(grouping: g.indices) { k -> ClosedRange<Int>? in
            let p = CGPoint(x: g[k].rect.midX - box.minX, y: box.maxY - g[k].rect.midY)
            return inner.first { $0.rect.insetBy(dx: -1, dy: -1).contains(p) }?.lines
        }
        let spans = Set(glyphsIn.keys.compactMap { $0 }).sorted { $0.count < $1.count }
        let spanOf = src.map { l in spans.first { $0.contains(l.line) } }
        var lines = [Int?](repeating: nil, count: g.count)
        for (span, members) in glyphsIn {
            let glyphs = members.map { g[$0] }
            var own = zip(src, spanOf).filter { $0.1 == span }.map(\.0)
            let others = zip(src, spanOf).filter { $0.1 != span }.map(\.0)
            if let span, span == manuscript.unnamedReferences { own = WrittenList.references(in: span, of: manuscript, on: glyphs) }
            guard var found = LayoutAlign.align(glyphs: glyphs, lines: own, others: others + manuscript.repeated) else { return nil }
            // An entry of the references goes on until the next one starts.
            if let span, span == manuscript.unnamedReferences {
                for k in found.indices.dropFirst() where found[k] == nil { found[k] = found[k - 1] }
            }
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
            // and to a text beside a picture rather than to the picture's edge
            let d = dx + 2 * dy + (g.isPicture ? 2 : 0)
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

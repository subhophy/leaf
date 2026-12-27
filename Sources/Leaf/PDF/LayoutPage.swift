import CoreGraphics
import Foundation
import PDFKit

/// A PDF page's glyphs, each tagged with the source line that produced it (see `LayoutAlign`).
struct LayoutPage {
    let pageIndex: Int
    let glyphs: [LayoutAlign.Glyph]
    let lines: [Int?]
    /// Where the page's text stands, without its head and foot, if SyncTeX tells.
    let body: CGRect?

    /// Glyphs in content-stream order. Characters and their boxes come from PDFKit (the box from
    /// `selection(for:)`, since `characterBounds(at:)` drifts from the string's indices where
    /// PDFKit inserts line breaks); PDFKit's own order is a reading order, so we re-sort by the
    /// order in which the content stream draws them (`PDFStreamOrder`).
    static func glyphs(on page: PDFPage, drawn: [CGSize]) -> [LayoutAlign.Glyph] {
        guard let s = page.string else { return [] }
        let ns = s as NSString
        var out: [LayoutAlign.Glyph] = []
        var i = 0
        while i < ns.length {
            let r = ns.rangeOfComposedCharacterSequence(at: i)
            defer { i = r.location + r.length }
            let ch = ns.substring(with: r)
            if ch.allSatisfy({ $0.isWhitespace || $0.isNewline }) { continue }
            guard let sel = page.selection(for: r) else { continue }
            out.append(LayoutAlign.Glyph(scalars: LayoutAlign.normalize(ch), rect: sel.bounds(for: page)))
        }
        guard let cg = page.pageRef else { return out }
        let stream = PDFStreamOrder.read(page: cg, drawn: drawn)
        guard !stream.glyphs.isEmpty || !stream.pictures.isEmpty else { return out }
        let rank = PDFStreamOrder.streamRank(of: out.map(\.rect), stream: stream.glyphs)
        for k in out.indices where rank[k] >= 0 && rank[k] == rank[k].rounded() { out[k] = placed(out[k], by: stream.glyphs[Int(rank[k])]) }
        // A picture is one symbol, whatever text it holds: its glyphs give way to it.
        let inPicture = rank.map { r in stream.pictures.contains { $0.glyphs.contains(Int(max(r, 0))) } }
        let symbols = LayoutAlign.normalize(LayoutAlign.picture)
        out += stream.pictures.map { LayoutAlign.Glyph(scalars: symbols, rect: $0.rect) }
        let ranks = rank + stream.pictures.map { Double($0.glyphs.lowerBound) - 0.5 }
        var order = out.indices.filter { $0 >= rank.count || !inPicture[$0] }.sorted { (ranks[$0], $0) < (ranks[$1], $1) }
        // Arabic or Hebrew can be drawn from left to right: put each stretch in its reading order.
        for run in LayoutAlign.runs(order.map { out[$0] }) {
            for part in order[run.glyphs].split(whereSeparator: { !out[$0].isRightToLeft }) where part.count > 1 {
                order.replaceSubrange(part.startIndex..<part.endIndex, with: part.sorted { out[$0].rect.midX > out[$1].rect.midX })
            }
        }
        return order.map { out[$0] }
    }

    /// `glyph` with the turn it is drawn at. PDFKit can give letters of text lines side by side but
    /// not level boxes as high as all of them, or draw a box on over the gap after the letter: those
    /// become the box of the letter `drawn`.
    private static func placed(_ glyph: LayoutAlign.Glyph, by drawn: PDFStreamOrder.Glyph) -> LayoutAlign.Glyph {
        var glyph = LayoutAlign.Glyph(scalars: glyph.scalars, rect: glyph.rect, turns: drawn.turns)
        let box = glyph.upright
        // (large operators and brackets hang below their baseline)
        let isText = glyph.scalars.contains { UnicodeScalar($0)?.properties.isAlphabetic == true || (48...57).contains($0) || [44, 46, 58, 59].contains($0) }
        guard isText, drawn.size > 0, box.height > 1.25 * drawn.size || box.width > 1.5 * drawn.advance else { return glyph }
        let own = CGRect(x: drawn.start.x, y: drawn.start.y - drawn.size / 4, width: drawn.advance, height: drawn.size)
        if own.intersects(box) { glyph = .init(scalars: glyph.scalars, rect: LayoutAlign.Glyph.upright(own, (4 - drawn.turns) % 4), turns: drawn.turns) }
        return glyph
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
        var g = glyphs(on: page, drawn: manuscript.drawn)
        let src = LayoutAlign.sourceLines(manuscript, candidates, title: title) + LayoutAlign.closingLines(manuscript, candidates)
        let box = page.bounds(for: .mediaBox)
        let body = records.body.map { CGRect(x: box.minX + $0.minX, y: box.maxY - $0.maxY, width: $0.width, height: $0.height) }
        let number = body.flatMap { number(outside: $0, in: g, label: page.label) } ?? 0..<0
        for k in number {
            g[k] = .init(scalars: k == number.lowerBound ? LayoutAlign.normalize(LayoutAlign.pageNumber) : [], rect: g[k].rect)
        }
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
            if let span, span == manuscript.unnamedReferences { found = WrittenList.inOrder(found, of: own, on: glyphs) }
            for (k, line) in zip(members, found) { lines[k] = line }
        }
        // Only a line that says \thepage prints the page's number.
        let numbering = manuscript.repeated.filter { $0.scalars.contains(LayoutAlign.normalize(LayoutAlign.pageNumber)[0]) }.map(\.line)
        let printing = number.first.flatMap { lines[$0] }.flatMap { numbering.contains($0) ? $0 : nil } ?? numbering.first
        for k in number { lines[k] = printing }
        return LayoutPage(pageIndex: pageIndex, glyphs: g, lines: lines, body: body)
    }

    /// The word of `g` outside `body` that is the page's number: a numeral with nothing beside it, or
    /// one that reads as the page's `label`.
    private static func number(outside body: CGRect, in g: [LayoutAlign.Glyph], label: String?) -> Range<Int>? {
        let runs = LayoutAlign.runs(g).filter { g[$0.glyphs.lowerBound].turns == 0 && !body.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        let numerals = runs.flatMap { LayoutAlign.words($0, g) }.filter { $0.allSatisfy { g[$0].scalars.allSatisfy(LayoutAlign.numeral.contains) } }
        func isAlone(_ word: Range<Int>) -> Bool {
            let rect = g[word.lowerBound].rect
            return runs.filter { abs($0.rect.midY - rect.midY) < rect.height }.map(\.glyphs) == [word]
        }
        let read = label.map(LayoutAlign.normalize)
        return numerals.first(where: isAlone) ?? numerals.first { $0.flatMap { g[$0].scalars } == read }
    }

    /// The source line of the text at a point (PDFKit page space): of the glyph there, else (a click
    /// between glyphs) of the nearest within a few points. Nil for text no source line prints
    /// (\today), which leaves the answer to SyncTeX; but at the head or foot, which TeX makes as it
    /// ships the page out, the text of the body nearest to it says more.
    func line(at p: CGPoint) -> Int? { glyph(at: p).flatMap { lines[$0] } }

    /// The word that tells the line at a point, then the ones beside it.
    func words(at p: CGPoint) -> [String] {
        guard let k = glyph(at: p), let run = LayoutAlign.runs(glyphs).first(where: { $0.glyphs.contains(k) }) else { return [] }
        let words = LayoutAlign.words(run, glyphs)
        guard let i = words.firstIndex(where: { $0.contains(k) }) else { return [] }
        return [i, i - 1, i + 1].filter(words.indices.contains).map { n in
            String(String.UnicodeScalarView(words[n].flatMap { glyphs[$0].scalars }.compactMap(UnicodeScalar.init)))
        }
    }

    /// The glyph that tells the line at a point.
    private func glyph(at p: CGPoint) -> Int? {
        guard let k = nearest(to: p, { _ in true }), away(k, from: p) <= 8 else { return nil }
        if lines[k] != nil { return k }
        if let body, !body.contains(p) { return nearest(to: p) { lines[$0] != nil && body.intersects(glyphs[$0].rect) } }
        return away(k, from: p) == 0 ? k : nearest(to: p) { lines[$0] != nil && away($0, from: p) <= 8 }
    }

    private func nearest(to p: CGPoint, _ wanted: (Int) -> Bool) -> Int? {
        // (of boxes one in the other, the smaller)
        glyphs.indices.filter { glyphs[$0].rect.width > 0.5 && !glyphs[$0].scalars.isEmpty && wanted($0) }
            .min { (away($0, from: p), glyphs[$0].rect.height) < (away($1, from: p), glyphs[$1].rect.height) }
    }

    private func away(_ k: Int, from p: CGPoint) -> CGFloat {
        let r = glyphs[k].rect
        // vertical distance counts double: a click belongs to the text line it is on
        // and to a text beside a picture rather than to the picture's edge
        return max(r.minX - p.x, 0, p.x - r.maxX) + 2 * max(r.minY - p.y, 0, p.y - r.maxY) + (glyphs[k].isPicture ? 2 : 0)
    }

    /// Boxes to highlight for a source line: its glyphs, merged per text line.
    func rects(for line: Int) -> [CGRect] {
        var out: [(turns: Int, rect: CGRect)] = []
        for k in mainRun(of: line) {
            let g = glyphs[k], r = g.upright
            guard g.rect.width > 0, !g.scalars.isEmpty else { continue }
            if let i = out.lastIndex(where: { $0.turns == g.turns && abs($0.rect.midY - r.midY) < 0.5 * max($0.rect.height, r.height)
                                              && r.minX - $0.rect.maxX < 2 * r.height }) {
                out[i].rect = out[i].rect.union(r)
            } else {
                out.append((g.turns, r))
            }
        }
        return out.map { LayoutAlign.Glyph.upright($0.rect, (4 - $0.turns) % 4).insetBy(dx: -1.5, dy: -1.5) }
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

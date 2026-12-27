import CoreGraphics
import Foundation

/// Where each glyph is drawn, in the order the page's content stream draws it.
///
/// PDFKit's `page.string` is in a reading order of its own (it groups text by baseline, so the
/// numerators of a matrix row come out before their denominators, tikz labels move, …), but the
/// alignment in `LayoutAlign` needs the order TeX shipped the glyphs out. That order is the
/// content stream's, so we interpret the stream's text operators with CGPDFScanner and compute
/// each glyph's origin from the text state:
///     T_rm = [1 0 0 1 0 rise] · T_m · CTM,   origin = (0, 0) · T_rm,
///     advance t_x = ((w₀ · T_fs) + T_c + T_w·[code = 32]) · T_h,   T_m ← [1 0 0 1 t_x 0] · T_m,
/// with w₀ the glyph width from the font's /Widths (or /W for CID fonts) in text space, and
/// TJ adjustments t_x = −n/1000 · T_fs · T_h (PDF 1.7, §9.4.4).
enum PDFStreamOrder {
    /// A glyph's baseline origin, in PDF user space (= PDFKit page space), its advance, its font's
    /// size (0 if a font of pictures doesn't say) and the quarter turns its text is set at.
    struct Glyph {
        let x: CGFloat, y: CGFloat, advance: CGFloat, size: CGFloat, turns: Int
        /// Its origin on the page turned so that its text is upright.
        var start: CGPoint { LayoutAlign.Glyph.upright(CGRect(x: x, y: y, width: 0, height: 0), turns).origin }
    }

    /// A picture put on the page (\includegraphics): its box, and which glyphs are its own.
    struct Picture { let rect: CGRect; let glyphs: Range<Int> }

    /// A picture of one of the sizes `drawn` is one the document draws itself: its glyphs are the page's own.
    static func read(page: CGPDFPage, drawn: [CGSize]) -> (glyphs: [Glyph], pictures: [Picture]) {
        let state = State(drawn: drawn)
        let cs = CGPDFContentStreamCreateWithPage(page)
        state.scan(cs)
        CGPDFContentStreamRelease(cs)
        return (state.out, state.pictures)
    }

    fileprivate struct Font {
        var widths: [Int: CGFloat] = [:]
        var missing: CGFloat = 0.5
        var scale: CGFloat = 0.001          // glyph space → text space
        var twoByte = false
    }

    /// The sizes of the pictures that `pdf` shows from memoize's cache (see `FigureCache`), listed in
    /// `<main>.mmz` beside it.
    static func drawn(in pdf: URL) -> [CGSize] {
        guard let list = String(textFile: pdf.deletingPathExtension().appendingPathExtension("mmz")) else { return [] }
        let files = cached.matches(in: list, range: NSRange(location: 0, length: list.utf16.count)).map { (list as NSString).substring(with: $0.range(at: 1)) }
        return Set(files).compactMap { file in
            CGPDFDocument(pdf.deletingLastPathComponent().appendingPathComponent(file + ".pdf") as CFURL)?.page(at: 1)?.getBoxRect(.mediaBox).size
        }
    }
    /// A picture taken from the cache, named as its file but for the number of the page in it.
    private static let cached = try! NSRegularExpression(pattern: #"\\mmzUsedExtern\s*\{([^}]*?)(?:-\d+)?\.pdf\}"#)

    fileprivate final class State {
        let drawn: [CGSize]
        init(drawn: [CGSize]) { self.drawn = drawn }

        var ctm = CGAffineTransform.identity
        var saved: [CGAffineTransform] = []
        var tm = CGAffineTransform.identity, tlm = CGAffineTransform.identity
        var fs: CGFloat = 1, th: CGFloat = 1, tc: CGFloat = 0, tw: CGFloat = 0, lead: CGFloat = 0, rise: CGFloat = 0
        var font = Font()
        var fonts: [String: Font] = [:]
        var streams: [CGPDFContentStreamRef] = []
        var out: [Glyph] = [], pictures: [Picture] = []
        var depth = 0

        lazy var table: CGPDFOperatorTableRef = {
            let t = CGPDFOperatorTableCreate()!
            CGPDFOperatorTableSetCallback(t, "q") { _, i in State.of(i).saved.append(State.of(i).ctm) }
            CGPDFOperatorTableSetCallback(t, "Q") { _, i in let s = State.of(i); if let m = s.saved.popLast() { s.ctm = m } }
            CGPDFOperatorTableSetCallback(t, "cm") { sc, i in let s = State.of(i); if let m = PDFStreamOrder.popMatrix(sc) { s.ctm = m.concatenating(s.ctm) } }
            CGPDFOperatorTableSetCallback(t, "BT") { _, i in let s = State.of(i); s.tm = .identity; s.tlm = .identity }
            CGPDFOperatorTableSetCallback(t, "Tf") { sc, i in
                let s = State.of(i)
                var size: CGPDFReal = 0, name: UnsafePointer<CChar>?
                guard CGPDFScannerPopNumber(sc, &size), CGPDFScannerPopName(sc, &name), let name else { return }
                s.fs = size; s.font = s.lookupFont(String(cString: name))
            }
            CGPDFOperatorTableSetCallback(t, "Tc") { sc, i in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(sc, &v) { State.of(i).tc = v } }
            CGPDFOperatorTableSetCallback(t, "Tw") { sc, i in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(sc, &v) { State.of(i).tw = v } }
            CGPDFOperatorTableSetCallback(t, "Tz") { sc, i in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(sc, &v) { State.of(i).th = v / 100 } }
            CGPDFOperatorTableSetCallback(t, "TL") { sc, i in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(sc, &v) { State.of(i).lead = v } }
            CGPDFOperatorTableSetCallback(t, "Ts") { sc, i in var v: CGPDFReal = 0; if CGPDFScannerPopNumber(sc, &v) { State.of(i).rise = v } }
            CGPDFOperatorTableSetCallback(t, "Td") { sc, i in State.of(i).moveText(sc, setLeading: false) }
            CGPDFOperatorTableSetCallback(t, "TD") { sc, i in State.of(i).moveText(sc, setLeading: true) }
            CGPDFOperatorTableSetCallback(t, "Tm") { sc, i in let s = State.of(i); if let m = PDFStreamOrder.popMatrix(sc) { s.tm = m; s.tlm = m } }
            CGPDFOperatorTableSetCallback(t, "T*") { _, i in State.of(i).nextLine() }
            CGPDFOperatorTableSetCallback(t, "Tj") { sc, i in
                var str: CGPDFStringRef?
                if CGPDFScannerPopString(sc, &str), let str { State.of(i).show(str) }
            }
            CGPDFOperatorTableSetCallback(t, "'") { sc, i in
                let s = State.of(i); var str: CGPDFStringRef?
                guard CGPDFScannerPopString(sc, &str), let str else { return }
                s.nextLine(); s.show(str)
            }
            CGPDFOperatorTableSetCallback(t, "\"") { sc, i in
                let s = State.of(i); var str: CGPDFStringRef?; var ac: CGPDFReal = 0, aw: CGPDFReal = 0
                guard CGPDFScannerPopString(sc, &str), let str, CGPDFScannerPopNumber(sc, &ac),
                      CGPDFScannerPopNumber(sc, &aw) else { return }
                s.tc = ac; s.tw = aw; s.nextLine(); s.show(str)
            }
            CGPDFOperatorTableSetCallback(t, "TJ") { sc, i in
                let s = State.of(i); var arr: CGPDFArrayRef?
                guard CGPDFScannerPopArray(sc, &arr), let arr else { return }
                for k in 0..<CGPDFArrayGetCount(arr) {
                    var str: CGPDFStringRef?, n: CGPDFReal = 0
                    if CGPDFArrayGetString(arr, k, &str), let str { s.show(str) }
                    else if CGPDFArrayGetNumber(arr, k, &n) { s.advance(-n / 1000 * s.fs * s.th) }
                }
            }
            CGPDFOperatorTableSetCallback(t, "Do") { sc, i in
                var name: UnsafePointer<CChar>?
                if CGPDFScannerPopName(sc, &name), let name { State.of(i).drawForm(String(cString: name)) }
            }
            return t
        }()

        deinit { CGPDFOperatorTableRelease(table) }

        static func of(_ info: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(info!).takeUnretainedValue() }

        func scan(_ cs: CGPDFContentStreamRef) {
            streams.append(cs)
            let scanner = CGPDFScannerCreate(cs, table, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            streams.removeLast()
        }

        func moveText(_ sc: CGPDFScannerRef, setLeading: Bool) {
            var tx: CGPDFReal = 0, ty: CGPDFReal = 0
            guard CGPDFScannerPopNumber(sc, &ty), CGPDFScannerPopNumber(sc, &tx) else { return }
            if setLeading { lead = -ty }
            tlm = CGAffineTransform(translationX: tx, y: ty).concatenating(tlm); tm = tlm
        }

        func nextLine() { tlm = CGAffineTransform(translationX: 0, y: -lead).concatenating(tlm); tm = tlm }

        func advance(_ tx: CGFloat) { tm = CGAffineTransform(translationX: tx, y: 0).concatenating(tm) }

        func show(_ str: CGPDFStringRef) {
            guard let bytes = CGPDFStringGetBytePtr(str) else { return }
            let n = CGPDFStringGetLength(str)
            let step = font.twoByte ? 2 : 1
            var k = 0
            while k + step <= n {
                let code = step == 1 ? Int(bytes[k]) : Int(bytes[k]) << 8 | Int(bytes[k + 1])
                let w0 = (font.widths[code] ?? font.missing) * font.scale
                let trm = CGAffineTransform(translationX: 0, y: rise).concatenating(tm).concatenating(ctm)
                let adv = (w0 * fs + tc + (step == 1 && code == 32 ? tw : 0)) * th
                let o = CGPoint.zero.applying(trm)
                let e = CGPoint(x: adv, y: 0).applying(CGAffineTransform(translationX: 0, y: rise).concatenating(tm).concatenating(ctm))
                let m = tm.concatenating(ctm)
                let turns = (Int((atan2(m.b, m.a) / (.pi / 2)).rounded()) + 4) % 4
                out.append(Glyph(x: o.x, y: o.y, advance: hypot(e.x - o.x, e.y - o.y), size: font.scale == 0.001 ? abs(fs) * hypot(m.c, m.d) : 0, turns: turns))
                advance(adv)
                k += step
            }
        }

        func resource(_ category: String, _ name: String) -> CGPDFObjectRef? {
            guard let cs = streams.last else { return nil }
            return CGPDFContentStreamGetResource(cs, category, name)
        }

        func lookupFont(_ name: String) -> Font {
            let key = "\(streams.count)|\(name)"
            if let f = fonts[key] { return f }
            var f = Font()
            var dict: CGPDFDictionaryRef?
            if let obj = resource("Font", name), CGPDFObjectGetValue(obj, .dictionary, &dict), let dict {
                var sub: UnsafePointer<CChar>?
                let subtype = CGPDFDictionaryGetName(dict, "Subtype", &sub) && sub != nil ? String(cString: sub!) : ""
                if subtype == "Type0" {
                    f.twoByte = true
                    var desc: CGPDFArrayRef?, cid: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetArray(dict, "DescendantFonts", &desc), let desc,
                       CGPDFArrayGetDictionary(desc, 0, &cid), let cid {
                        var dw: CGPDFReal = 1000
                        _ = CGPDFDictionaryGetNumber(cid, "DW", &dw)
                        f.missing = dw
                        var w: CGPDFArrayRef?
                        if CGPDFDictionaryGetArray(cid, "W", &w), let w {
                            // [c [w₁ w₂ …]] or [c_first c_last w]
                            var k = 0
                            let count = CGPDFArrayGetCount(w)
                            while k < count {
                                var c: CGPDFInteger = 0
                                guard CGPDFArrayGetInteger(w, k, &c) else { break }
                                var list: CGPDFArrayRef?
                                if k + 1 < count, CGPDFArrayGetArray(w, k + 1, &list), let list {
                                    for q in 0..<CGPDFArrayGetCount(list) {
                                        var v: CGPDFReal = 0
                                        if CGPDFArrayGetNumber(list, q, &v) { f.widths[c + q] = v }
                                    }
                                    k += 2
                                } else {
                                    var c2: CGPDFInteger = 0, v: CGPDFReal = 0
                                    guard k + 2 < count, CGPDFArrayGetInteger(w, k + 1, &c2),
                                          CGPDFArrayGetNumber(w, k + 2, &v), c2 >= c, c2 - c < 70_000 else { break }
                                    for q in c...c2 { f.widths[q] = v }
                                    k += 3
                                }
                            }
                        }
                    }
                } else {
                    var first: CGPDFInteger = 0
                    _ = CGPDFDictionaryGetInteger(dict, "FirstChar", &first)
                    var w: CGPDFArrayRef?
                    if CGPDFDictionaryGetArray(dict, "Widths", &w), let w {
                        for q in 0..<CGPDFArrayGetCount(w) {
                            var v: CGPDFReal = 0
                            if CGPDFArrayGetNumber(w, q, &v) { f.widths[first + q] = v }
                        }
                    }
                    var fm: CGPDFArrayRef?, a: CGPDFReal = 0
                    if subtype == "Type3", CGPDFDictionaryGetArray(dict, "FontMatrix", &fm), let fm,
                       CGPDFArrayGetNumber(fm, 0, &a) {
                        f.scale = a
                        f.missing = 0.5 / max(abs(a), 1e-6)
                    } else {
                        f.missing = 500
                    }
                }
            }
            fonts[key] = f
            return f
        }

        /// Pictures, and text inside form XObjects (reused logos or headers).
        func drawForm(_ name: String) {
            guard depth < 8, let obj = resource("XObject", name) else { return }
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(obj, .stream, &stream), let stream,
                  let dict = CGPDFStreamGetDictionary(stream) else { return }
            var sub: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &sub), let sub, String(cString: sub) == "Form" else {
                pictures.append(Picture(rect: CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm), glyphs: out.count..<out.count))
                return
            }
            var res: CGPDFDictionaryRef?
            _ = CGPDFDictionaryGetDictionary(dict, "Resources", &res)
            let start = out.count, drawn = pictures.count
            let saveCTM = ctm, saveTM = tm, saveTLM = tlm, saveFont = font, saveFS = fs
            var m: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dict, "Matrix", &m), let m, let t = PDFStreamOrder.matrix(from: m) { ctm = t.concatenating(ctm) }
            guard let parent = streams.last else { return }
            let cs = CGPDFContentStreamCreateWithStream(stream, res ?? CGPDFStreamGetDictionary(stream)!, parent)
            depth += 1
            scan(cs)
            depth -= 1
            CGPDFContentStreamRelease(cs)
            // pdfTeX and LuaTeX name what a document includes Im…, and boxes TeX made itself Fm….
            var bounds: CGPDFArrayRef?
            if name.hasPrefix("Im"), CGPDFDictionaryGetArray(dict, "BBox", &bounds), let bounds, let b = PDFStreamOrder.numbers(bounds, 4),
               !self.drawn.contains(where: { abs($0.width - (b[2] - b[0])) < 0.01 && abs($0.height - (b[3] - b[1])) < 0.01 }) {
                // One picture, whatever others it holds.
                pictures.removeSubrange(drawn...)
                pictures.append(Picture(rect: CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]).applying(ctm), glyphs: start..<out.count))
            }
            ctm = saveCTM; tm = saveTM; tlm = saveTLM; font = saveFont; fs = saveFS
        }
    }

    fileprivate static func popMatrix(_ sc: CGPDFScannerRef) -> CGAffineTransform? {
        var v = [CGPDFReal](repeating: 0, count: 6)
        for k in (0..<6).reversed() { guard CGPDFScannerPopNumber(sc, &v[k]) else { return nil } }
        return CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
    }

    fileprivate static func matrix(from a: CGPDFArrayRef) -> CGAffineTransform? {
        numbers(a, 6).map { v in CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]) }
    }

    fileprivate static func numbers(_ a: CGPDFArrayRef, _ count: Int) -> [CGPDFReal]? {
        guard CGPDFArrayGetCount(a) == count else { return nil }
        var v = [CGPDFReal](repeating: 0, count: count)
        for k in 0..<count { guard CGPDFArrayGetNumber(a, k, &v[k]) else { return nil } }
        return v
    }

    /// Order PDFKit's glyphs (with their true boxes) as the content stream draws them: each takes
    /// the index of the stream glyph whose baseline lies in its box and that starts nearest to where
    /// the box does (which can go on over the gap after the glyph). Glyphs without a partner keep
    /// their place after the previous one.
    static func streamRank(of boxes: [CGRect], stream: [Glyph]) -> [Double] {
        var used = [Bool](repeating: false, count: stream.count)
        var rank = [Double](repeating: 0, count: boxes.count)
        // bucket stream glyphs by baseline (2 pt bands) for speed
        var bands: [Int: [Int]] = [:]
        for (k, g) in stream.enumerated() { bands[Int((g.y / 2).rounded(.down)), default: []].append(k) }
        // The letters of a ligature share its box, and its one glyph.
        func isShared(_ i: Int) -> Bool { i > 0 && boxes[i] == boxes[i - 1] }
        // A low box tells more surely which glyph is its own than one as high as several text lines.
        var partner = [Int?](repeating: nil, count: boxes.count)
        for i in boxes.indices.sorted(by: { (boxes[$0].height, $0) < (boxes[$1].height, $1) }) where !isShared(i) {
            let r = boxes[i]
            var best: (Int, CGFloat)?
            if r.width > 0 || r.height > 0 {
                let lo = Int(((r.minY - 1) / 2).rounded(.down)), hi = Int(((r.maxY + 1) / 2).rounded(.down))
                for b in lo...max(lo, hi) {
                    for k in bands[b] ?? [] {
                        let g = stream[k], box = LayoutAlign.Glyph.upright(r, g.turns), start = g.start
                        guard start.y >= box.minY - 1, start.y <= box.maxY + 1 else { continue }
                        var d = abs(start.x - box.minX)
                        guard d <= max(box.width, 2) else { continue }
                        if used[k] { d += 1000 }
                        if d < (best?.1 ?? .infinity) { best = (k, d) }
                    }
                }
            }
            if let best { used[best.0] = true; partner[i] = best.0 }
        }
        var last = -1.0
        for i in boxes.indices {
            if !isShared(i) { last = partner[i].map(Double.init) ?? last + 0.001 }
            rank[i] = last
        }
        // PDFKit gives the two parts of a small fraction nearly the same box, so either could have
        // taken the other's glyph: the higher box has the higher baseline.
        for i in boxes.indices.dropLast() {
            let (a, b) = (boxes[i], boxes[i + 1])
            guard abs(a.midX - b.midX) < 0.5, a.midY != b.midY, a.intersects(b) else { continue }
            let (p, q) = (stream[max(0, Int(rank[i]))], stream[max(0, Int(rank[i + 1]))])
            guard abs(p.x - q.x) < 0.5, p.y != q.y, (a.midY > b.midY) != (p.y > q.y) else { continue }
            rank.swapAt(i, i + 1)
        }
        return rank
    }
}

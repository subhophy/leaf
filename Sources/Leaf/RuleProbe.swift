import AppKit

/// PROBE ONLY (scratch branch, never for main): `-LeafRuleProbe <out.json>`.
/// For each wrapped \section line, renders the text view once over the whole heading and once over
/// only its second row (the way a scroll exposes a strip), and counts pixel rows that differ.
@MainActor
enum RuleProbe {
    static func startIfRequested() {
        guard let out = UserDefaults.standard.string(forKey: "LeafRuleProbe") else { return }
        Task { @MainActor in
            var tv: LeafTextView?
            for _ in 0..<600 where tv == nil {
                tv = find()
                if tv == nil { try? await Task.sleep(for: .milliseconds(50)) }
            }
            try? await Task.sleep(for: .seconds(3))
            var report: [String: Any] = [:]
            if let tv { report = measure(tv) } else { report["error"] = "no editor" }
            let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: URL(fileURLWithPath: out))
            NSApp.terminate(nil)
        }
    }

    private static func find() -> LeafTextView? {
        func walk(_ v: NSView?) -> LeafTextView? {
            guard let v else { return nil }
            if let t = v as? LeafTextView, !t.string.isEmpty { return t }
            for s in v.subviews { if let t = walk(s) { return t } }
            return nil
        }
        for w in NSApp.windows where w.isVisible { if let t = walk(w.contentView) { return t } }
        return nil
    }

    private static func render(_ tv: NSView, _ rect: NSRect) -> NSBitmapImageRep? {
        guard let rep = tv.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        tv.cacheDisplay(in: rect, to: rep)
        return rep
    }

    private static func measure(_ tv: LeafTextView) -> [String: Any] {
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return ["error": "no layout"] }
        lm.ensureLayout(for: tc)
        let ns = tv.string as NSString
        let re = try! NSRegularExpression(pattern: #"^[ \t]*\\section\{.*$"#, options: [.anchorsMatchLines])
        var headings: [[String: Any]] = []
        var wrapped = 0, withExtraLine = 0
        let o = tv.textContainerOrigin
        for m in re.matches(in: tv.string, range: NSRange(location: 0, length: ns.length)) {
            let glyphs = lm.glyphRange(forCharacterRange: m.range, actualCharacterRange: nil)
            var rows: [NSRect] = []
            lm.enumerateLineFragments(forGlyphRange: glyphs) { r, _, _, _, _ in rows.append(r.offsetBy(dx: o.x, dy: o.y)) }
            guard rows.count >= 2 else { continue }
            wrapped += 1
            let whole = NSIntegralRect(NSRect(x: 0, y: rows[0].minY - 4, width: tv.bounds.width, height: rows[1].maxY - rows[0].minY + 8))
            // Starts inside the second row (as a scroll strip can), so the first row is not in it.
            let top = rows[1].minY.rounded(.up) + 2
            let strip = NSRect(x: 0, y: top, width: tv.bounds.width, height: rows[1].maxY.rounded(.down) - top)
            guard let a = render(tv, whole), let b = render(tv, strip), let pa = a.bitmapData, let pb = b.bitmapData else { continue }
            let scale = CGFloat(a.pixelsWide) / whole.width
            let dy = Int(((strip.minY - whole.minY) * scale).rounded())
            let spp = a.bitsPerPixel / 8
            var lineRows: [[Int]] = []
            for y in 0..<b.pixelsHigh where y + dy < a.pixelsHigh {
                var count = 0
                for x in 0..<min(a.pixelsWide, b.pixelsWide) {
                    let i = (y + dy) * a.bytesPerRow + x * spp, j = y * b.bytesPerRow + x * (b.bitsPerPixel / 8)
                    var d = 0
                    for k in 0..<3 { d = max(d, abs(Int(pa[i + k]) - Int(pb[j + k]))) }
                    if d > 6 { count += 1 }
                }
                if count > 40 { lineRows.append([y, count]) }
            }
            if !lineRows.isEmpty { withExtraLine += 1 }
            if headings.count < 12 { headings.append(["line": ns.substring(to: m.range.location).filter { $0 == "\n" }.count + 1, "rows": rows.count, "differing_pixel_rows": lineRows]) }
        }
        return ["wrapped_headings": wrapped, "headings_with_differences": withExtraLine, "samples": headings]
    }
}

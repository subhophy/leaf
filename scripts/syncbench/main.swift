import Foundation
import PDFKit

// Accuracy bench for LayoutAlign/LayoutPage against ground-truth fixtures.
// Build:  swiftc -O scripts/syncbench/main.swift Sources/Leaf/PDF/LayoutAlign.swift Sources/Leaf/PDF/LayoutPage.swift Sources/Leaf/PDF/PDFStreamOrder.swift -o syncbench
// Run:    ./syncbench <fixture dir> name…   (each name has name.tex, name.pdf, name.json)
// A fixture glyph lists every source line that counts as correct for it ("ok").

struct Fixture: Decodable {
    struct G: Decodable { let c: String; let x: Double; let y: Double; let ok: [Int] }
    struct P: Decodable { let range: [Int]?; let glyphs: [G] }
    let pages: [P]
}

let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[1])
var allOK = 0, allN = 0
for name in args.dropFirst(2) {
    var text = try! String(contentsOf: dir.appendingPathComponent(name + ".tex"), encoding: .utf8)
    text = text.replacingOccurrences(of: #"\\leafmk\{\d+\}"#, with: "", options: .regularExpression)
    let fx = try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: dir.appendingPathComponent(name + ".json")))
    let doc = PDFDocument(url: dir.appendingPathComponent(name + ".pdf"))!
    var ok = 0, n = 0, clickOK = 0, unmatched = 0, slowest = 0.0, total = 0.0
    var errors: [String] = []
    for (pi, fp) in fx.pages.enumerated() {
        guard let r = fp.range, let page = doc.page(at: pi), !fp.glyphs.isEmpty else { continue }
        let t0 = Date()
        guard let model = LayoutPage.build(page: page, pageIndex: pi, text: text, range: r[0]...r[1]) else {
            print("page \(pi + 1): no model"); continue
        }
        let dt = Date().timeIntervalSince(t0); slowest = max(slowest, dt); total += dt
        for g in fp.glyphs {
            let want = LayoutAlign.normalize(g.c)
            let p = CGPoint(x: g.x, y: g.y)
            var best: (Int, CGFloat)?
            for (k, mg) in model.glyphs.enumerated() where mg.scalars == want {
                let d = hypot(mg.rect.midX - p.x, mg.rect.midY - p.y)
                if d < (best?.1 ?? 4) { best = (k, d) }
            }
            n += 1
            let okSet = Set(g.ok)
            if let best {
                if let l = model.lines[best.0], okSet.contains(l) { ok += 1 }
                else if errors.count < 40 {
                    errors.append("p\(pi + 1) '\(g.c)' got \(model.lines[best.0].map(String.init) ?? "nil") want \(g.ok.first ?? 0)…\(g.ok.last ?? 0)")
                }
            } else { unmatched += 1 }
            if let l = model.line(at: p, on: page), okSet.contains(l) { clickOK += 1 }
        }
    }
    allOK += ok; allN += n
    print(String(format: "%@: glyphs %d/%d correct (%.2f%%), clicks %d/%d (%.2f%%), %d glyphs not found; align time total %.2fs, slowest page %.3fs",
                 name, ok, n, 100 * Double(ok) / Double(max(n, 1)), clickOK, n, 100 * Double(clickOK) / Double(max(n, 1)),
                 unmatched, total, slowest))
    errors.forEach { print("  " + $0) }
}
print(String(format: "ALL: %.2f%%", 100 * Double(allOK) / Double(max(allN, 1))))

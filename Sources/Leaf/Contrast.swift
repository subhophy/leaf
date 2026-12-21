import AppKit

/// Legible syntax colours on every background.
///
/// Contrast is measured two ways: as WCAG 2 defines it, (L₁ + 0.05) / (L₂ + 0.05) with L the
/// relative luminance, and as APCA's lightness contrast Lc (Somers, APCA-W3 0.0.98G-4g, the
/// WCAG 3 draft), which follows perceived contrast better, above all for light text on a dark
/// background. Body text and headings need 7:1 and Lc 75, every other colour (the cursor too)
/// 4.5:1 and Lc 60 (10:1 / Lc 90 and 7:1 / Lc 75 with Increase Contrast).
///
/// A see-through pane shows the theme colour P at opacity α over the blurred desktop D, blended
/// per channel: α·P + (1 − α)·D, over each desktop the background must hold over (see
/// `EditorBackground.desktops`).
///
/// Where a colour falls short it moves only in lightness, in OKLab (Ottosson 2020), keeping hue
/// and as much chroma as sRGB allows. The three accents move together, and so do comments and
/// braces, so the lightness steps between the kinds survive. Where no lightness reaches the
/// floor, the colour goes as far as it can.
///
/// Colours are kept calm as well as legible: none stands out more than a ceiling (body text
/// Lc 88, the rest Lc 65 in light themes and 72 in dark) on the pane it sits on, and code
/// colours keep OKLCH chroma between 0.12 and 0.15, so every scheme reads evenly, with a little
/// pop on each background and no glare.
enum Contrast {
    typealias RGB = (r: Double, g: Double, b: Double)

    static let textTarget = 7.0, otherTarget = 4.5
    static let textLc = 75.0, otherLc = 60.0
    /// The calm band: the most a colour stands out (APCA Lc), lower in light themes, where code at
    /// Lc 72 sat as dark as the text and read as grey; and how vivid a code colour is (OKLCH
    /// chroma), enough to have a little life, never glaring. Increase Contrast lifts the ceilings.
    static let textCalm = 88.0, calmChroma = 0.15, popChroma = 0.12
    static func otherCalm(_ dark: Bool) -> Double { dark ? 72 : 65 }
    /// No glow: on a dark theme nothing is lighter than OKLCH lightness 0.92.
    static let darkMaxLightness = 0.92
    /// `palette` tuned for a pane of opacity `alpha` (1 = opaque) over each of `desktops` (sRGB).
    /// Results are cached: a look is resolved on every redraw.
    /// `pane` is the colour laid at `alpha` (see `veil`).
    static func tuned(_ palette: EditorPalette, pane: NSColor, paneOpacity alpha: Double, desktops: [RGB], raised: Bool) -> EditorPalette {
        let key = Key(name: palette.name, alpha: alpha, raised: raised, desktops: desktops.flatMap { [$0.r, $0.g, $0.b] })
        lock.lock(); defer { lock.unlock() }
        if let t = cache[key] { return t }
        if cache.count > 512 { cache.removeAll() }      // keep it bounded
        let dark = palette.isDark
        let bg = srgb(pane)
        let panes: [RGB] = alpha >= 1 || desktops.isEmpty ? [bg] : desktops.map { d -> RGB in
            (alpha * bg.r + (1 - alpha) * d.r, alpha * bg.g + (1 - alpha) * d.g, alpha * bg.b + (1 - alpha) * d.b)
        }
        let paneY = panes.map { luminance($0.r, $0.g, $0.b) }
        let (wT, lT) = raised ? (10.0, 90.0) : (textTarget, textLc)
        let (wO, lO) = raised ? (7.0, 75.0) : (otherTarget, otherLc)
        /// On the theme's side of every pane, with both contrasts at least (w, l).
        func ok(_ v: RGB, _ w: Double, _ l: Double) -> Bool {
            let y = luminance(v.r, v.g, v.b)
            for (p, py) in zip(panes, paneY) {
                if (y > py) != dark || ratio(y, py) < w - 1e-9 || abs(apca(text: v, background: p)) < l - 1e-6 { return false }
            }
            return true
        }
        struct Ink { var L, C, h: Double }
        func ink(_ c: NSColor) -> Ink { let o = oklch(c); return Ink(L: o.L, C: o.C, h: o.h) }
        func rgb(_ i: Ink, _ L: Double) -> RGB { fromOKLCH(L, i.C, i.h) }
        let extreme = dark ? darkMaxLightness : 0
        /// The lightness `i` must move to (toward contrast) to pass; nil if it can't.
        func need(_ i: Ink, _ w: Double, _ l: Double) -> Double? {
            if ok(rgb(i, i.L), w, l) { return i.L }
            guard ok(rgb(i, extreme), w, l) else { return nil }
            var a = i.L, b = extreme
            for _ in 0..<26 { let m = (a + b) / 2; if ok(rgb(i, m), w, l) { b = m } else { a = m } }
            return b
        }
        func single(_ c: NSColor, _ w: Double, _ l: Double) -> NSColor {
            let i = ink(c)
            guard let L = need(i, w, l) else { return color(rgb(i, extreme), alpha: c.alphaComponent) }
            return L == i.L ? c : color(rgb(i, L), alpha: c.alphaComponent)
        }
        /// Moves the colours together, by the largest step any of them needs.
        func group(_ cs: [NSColor], _ w: Double, _ l: Double) -> [NSColor] {
            let inks = cs.map(ink)
            var shift = 0.0
            for i in inks {
                guard let L = need(i, w, l) else { return cs.map { _ in color(rgb(i, extreme), alpha: 1) } }
                shift = max(shift, abs(L - i.L))
            }
            return zip(cs, inks).map { c, i in
                guard shift > 0 else { return c }
                var L = dark ? i.L + shift : i.L - shift
                if !ok(rgb(i, L), w, l) { L = need(Ink(L: L, C: i.C, h: i.h), w, l) ?? extreme }
                return color(rgb(i, L), alpha: c.alphaComponent)
            }
        }
        /// Calm: no louder than `ceiling` on every pane, and between `popChroma` (code colours,
        /// `pop`) and `calmChroma` in vividness. The colour moves back toward the paper in
        /// lightness until it is that quiet or reaches its floor, whichever comes first; if more
        /// chroma would cost the floor, it keeps its own.
        func calm(_ c: NSColor, _ ceiling: Double, _ w: Double, _ l: Double, pop: Bool = false) -> NSColor {
            guard !raised else { return c }
            let own = ink(c)
            let calmed = min(own.C, calmChroma)
            for chroma in [pop ? max(calmed, min(popChroma, calmChroma)) : calmed, calmed] {
                var i = own
                i.C = chroma
                func loud(_ L: Double) -> Bool { panes.allSatisfy { abs(apca(text: rgb(i, L), background: $0)) > ceiling } }
                /// The point nearest the paper, from `i.L`, where `holds` still holds.
                func edge(_ holds: (Double) -> Bool) -> Double {
                    var a = i.L, b = dark ? 0.0 : 1.0
                    for _ in 0..<26 { let m = (a + b) / 2; if holds(m) { a = m } else { b = m } }
                    return a
                }
                guard ok(rgb(i, i.L), w, l) else { continue }
                let quiet = loud(i.L) ? edge(loud) : i.L, floor = edge { ok(rgb(i, $0), w, l) }
                let L = dark ? max(quiet, floor) : min(quiet, floor)
                return color(rgb(i, L), alpha: c.alphaComponent)
            }
            return c
        }
        let text = calm(single(palette.text, wT, lT), textCalm, wT, lT), heading = single(palette.heading, wT, lT)
        let cursor = single(palette.cursor, wO, lO)
        let accents = group([palette.command, palette.environment, palette.math], wO, lO).map { calm($0, otherCalm(dark), wO, lO, pop: true) }
        let muted = group([palette.comment, palette.brace], wO, lO).map { calm($0, otherCalm(dark), wO, lO) }
        let p = EditorPalette(
            name: "\(palette.name)@\(alpha)", isDark: dark, background: palette.background, text: text,
            command: accents[0], environment: accents[1], math: accents[2], brace: muted[1], comment: muted[0],
            heading: heading, selection: palette.selection, cursor: cursor, grain: palette.grain,
            pdfGround: palette.pdfGround, sidebar: palette.sidebar)
        cache[key] = p
        return p
    }
    private struct Key: Hashable { let name: String, alpha: Double, raised: Bool, desktops: [Double] }
    private static var cache: [Key: EditorPalette] = [:]
    static var cacheCount: Int { lock.lock(); defer { lock.unlock() }; return cache.count }
    private static let lock = NSLock()

    /// The tone of the system's blurred material behind a see-through pane, over a desktop in the
    /// theme's own tone (measured: sRGB 226 over white, 39 over black).
    static func material(dark: Bool) -> Double { dark ? 39 / 255 : 226 / 255 }
    /// The least OKLCH chroma a see-through pane's tint keeps (see `veil`): enough that the
    /// schemes' hues stay apart (about 45° between neighbours gives an OKLab distance of 0.025).
    static let minimumTint = 0.04
    /// How far each background level moves a see-through pane's lightness toward the material
    /// (OKLab L), so every level looks its own: a clear step in light themes; in dark ones the
    /// pane also gains chroma against the material, so a smaller step looks as far.
    static func levelStep(dark: Bool) -> Double { dark ? 0.025 : 0.04 }
    /// How much more chroma each see-through level gives a light pane's tint (a share of its own),
    /// so a light pane deepens in colour as it deepens in tone instead of turning dusty; dark
    /// grounds are rich enough already.
    static func tintGain(dark: Bool) -> Double { dark ? 0 : 0.15 }

    /// The colour a see-through pane lays over the blurred material, at `alpha`, so the pane shows
    /// the theme's tint at every transparency rather than fading toward grey as it gets clearer.
    /// Over the material in the theme's tone (`material`), it shows the paper's hue and chroma at
    /// the level's lightness where the pane can; where it can't (a pane at a third strength can't
    /// lift white material to a pastel paper, or darken black material to a deep ground) it comes
    /// as near that lightness as it can, giving up chroma only if no lightness will do.
    ///
    /// No tinted pane turns grey: the paper's chroma is first raised to `minimumTint` (the palest
    /// papers, barely tinted on solid paper, read as grey once the desktop shows through); a
    /// neutral paper (Paper) stays neutral, as it is when opaque. Each level
    /// (`depth`, 1 for the least see-through) starts `levelStep` further toward the material, so
    /// the levels of one scheme differ in depth while keeping its hue.
    static func veil(_ paper: NSColor, alpha: Double, depth: Int, dark: Bool) -> NSColor {
        guard alpha < 1 else { return paper }
        let d = material(dark: dark)
        let (L0, C, h) = oklch(paper)
        let C0 = C > tinted                                     // no tinted pane turns grey
            ? max(C, minimumTint) * (1 + tintGain(dark: dark) * Double(depth)) : 0
        let lo = (1 - alpha) * d, hi = lo + alpha              // what the pane can show, per channel
        let toward: Double = oklch(d, d, d).0 > L0 ? 1 : -1     // the material's side of the paper
        let start = L0 + toward * levelStep(dark: dark) * Double(depth)
        for k in 0...20 {
            let chroma = C0 * Double(20 - k) / 20
            for i in 0...500 {
                for L in [start + toward * Double(i) * 0.002, start - toward * Double(i) * 0.002] where (0...1).contains(L) {
                    let t = fromOKLCH(L, chroma, h)
                    if [t.r, t.g, t.b].allSatisfy({ $0 >= lo - 1e-9 && $0 <= hi + 1e-9 }) {
                        return color(((t.r - lo) / alpha, (t.g - lo) / alpha, (t.b - lo) / alpha), alpha: paper.alphaComponent)
                    }
                }
            }
        }
        return paper
    }

    // MARK: Measures

    /// Relative luminance of an sRGB colour.
    static func luminance(_ c: NSColor) -> Double {
        let s = srgb(c)
        return luminance(s.r, s.g, s.b)
    }

    static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// APCA lightness contrast Lc of `text` on `background` (APCA-W3 0.0.98G-4g): positive for
    /// dark text on a light background, negative for light on dark; black on white is 106.
    static func apca(text t: (r: Double, g: Double, b: Double), background b: (r: Double, g: Double, b: Double)) -> Double {
        func y(_ c: (r: Double, g: Double, b: Double)) -> Double {
            let v = 0.2126729 * pow(c.r, 2.4) + 0.7151522 * pow(c.g, 2.4) + 0.0721750 * pow(c.b, 2.4)
            return v < 0.022 ? v + pow(0.022 - v, 1.414) : v
        }
        let yt = y(t), yb = y(b)
        guard abs(yb - yt) >= 0.0005 else { return 0 }
        if yb > yt {
            let s = (pow(yb, 0.56) - pow(yt, 0.57)) * 1.14
            return s < 0.1 ? 0 : (s - 0.027) * 100
        }
        let s = (pow(yb, 0.65) - pow(yt, 0.62)) * 1.14
        return s > -0.1 ? 0 : (s + 0.027) * 100
    }

    /// Luminance of the pane: the theme colour at opacity `alpha` over a grey desktop of value `d`.
    static func backdropLuminance(_ background: NSColor, alpha: Double, desktop d: Double) -> Double {
        let s = srgb(background)
        func mix(_ x: Double) -> Double { alpha * x + (1 - alpha) * d }
        return luminance(mix(s.r), mix(s.g), mix(s.b))
    }

    // MARK: Colour spaces

    static func srgb(_ c: NSColor) -> (r: Double, g: Double, b: Double) {
        let s = c.usingColorSpace(.sRGB) ?? c
        return (Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent))
    }

    private static func color(_ v: (r: Double, g: Double, b: Double), alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat(v.r), green: CGFloat(v.g), blue: CGFloat(v.b), alpha: alpha)
    }

    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func encoded(_ l: Double) -> Double {
        let l = min(max(l, 0), 1)
        return l <= 0.0031308 ? 12.92 * l : 1.055 * pow(l, 1 / 2.4) - 0.055
    }

    /// OKLab (Ottosson 2020) in polar form: lightness, chroma, hue in radians.
    static func oklch(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let (lr, lg, lb) = (linear(r), linear(g), linear(b))
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        return (L, (a * a + bb * bb).squareRoot(), atan2(bb, a))
    }

    /// A colour in OKLCH (hue in radians).
    static func oklch(_ c: NSColor) -> (L: Double, C: Double, h: Double) {
        let s = srgb(c); let (L, C, h) = oklch(s.r, s.g, s.b); return (L, C, h)
    }
    /// Below this OKLCH chroma a colour reads as grey and has no hue to speak of.
    static let tinted = 0.005

    /// The hue (radians) in `band` (degrees) farthest from every one of `hues` (radians): one that
    /// can't be mistaken for any of them.
    static func freeHue(apartFrom hues: [Double], in band: ClosedRange<Int>) -> Double {
        func gap(_ d: Int) -> Double {
            let h = Double(d) * .pi / 180
            return hues.map { abs(remainder(h - $0, 2 * .pi)) }.min() ?? .pi
        }
        return Double(band.max { gap($0) < gap($1) } ?? band.lowerBound) * .pi / 180
    }

    /// Back to sRGB; chroma is reduced, keeping lightness and hue, if the colour is out of gamut.
    static func fromOKLCH(_ L: Double, _ C: Double, _ h: Double) -> (r: Double, g: Double, b: Double) {
        func linearRGB(_ c: Double) -> (Double, Double, Double) {
            let a = c * cos(h), b = c * sin(h)
            let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
            return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        }
        func inGamut(_ v: (Double, Double, Double)) -> Bool {
            [v.0, v.1, v.2].allSatisfy { $0 >= -1e-6 && $0 <= 1 + 1e-6 }
        }
        var v = linearRGB(C)
        if !inGamut(v) {
            var lo = 0.0, hi = C
            for _ in 0..<20 {
                let mid = (lo + hi) / 2
                if inGamut(linearRGB(mid)) { lo = mid } else { hi = mid }
            }
            v = linearRGB(lo)
        }
        return (encoded(v.0), encoded(v.1), encoded(v.2))
    }
}

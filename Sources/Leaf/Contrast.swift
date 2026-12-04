import AppKit

/// Legible syntax colours on every background, and which schemes stay legible on which.
///
/// Contrast is measured two ways: as WCAG 2 defines it, (L₁ + 0.05) / (L₂ + 0.05) with L the
/// relative luminance, and as APCA's lightness contrast Lc (Somers, APCA-W3 0.0.98G-4g, the
/// WCAG 3 draft), which follows perceived contrast better, above all for light text on a dark
/// background. Body text and headings need 7:1 and Lc 75, every other colour (the cursor too)
/// 4.5:1 and Lc 60 (10:1 / Lc 90 and 7:1 / Lc 75 with Increase Contrast).
///
/// A see-through pane shows the theme colour P at opacity α over the blurred desktop D, blended
/// per channel: α·P + (1 − α)·D. Frosted must hold over any desktop (black and white); Light and
/// Clear over what is measured behind the window (`Backdrop`), or over any desktop when nothing
/// could be measured.
///
/// Where a colour falls short it moves only in lightness, in OKLab (Ottosson 2020), keeping hue
/// and as much chroma as sRGB allows. The three accents move together, and so do comments and
/// braces, so the lightness steps between the kinds survive. A scheme is legible on a background
/// when every colour can reach its floor there, the accents keep at least 70 % of their chroma,
/// and every pair of kinds stays apart: ΔE_OK ≥ 0.08 between accents and against the text,
/// 0.06 for comments and braces, and 0.02 (about one JND) in simulations of protanopia,
/// deuteranopia and tritanopia (Brettel, Viénot and Mollon 1997). That last floor is kept low on
/// purpose, so the schemes can keep their palettes' harmony and keep code colours off their
/// backgrounds' hues; every kind still stays apart for typical colour vision.
enum Contrast {
    typealias RGB = (r: Double, g: Double, b: Double)

    static let textTarget = 7.0, otherTarget = 4.5
    static let textLc = 75.0, otherLc = 60.0
    /// No glow: on a dark theme nothing is lighter than OKLCH lightness 0.92.
    static let darkMaxLightness = 0.92
    static let minChromaKept = 0.7, accentSeparation = 0.08, mutedSeparation = 0.06, cvdSeparation = 0.02

    struct Tuned {
        let palette: EditorPalette
        /// Every colour meets its floor and the kinds stay apart (see above).
        let legible: Bool
    }

    /// `palette` tuned for a pane of opacity `alpha` (1 = opaque) over each of `desktops` (sRGB).
    /// Results are cached: a look is resolved on every redraw.
    static func tuned(_ palette: EditorPalette, paneOpacity alpha: Double, desktops: [RGB], raised: Bool) -> Tuned {
        let key = Key(name: palette.name, alpha: alpha, raised: raised, desktops: desktops.flatMap { [$0.r, $0.g, $0.b] })
        lock.lock(); defer { lock.unlock() }
        if let t = cache[key] { return t }
        if cache.count > 512 { cache.removeAll() }      // a new backdrop now and then; keep it bounded
        let dark = palette.isDark
        let bg = srgb(palette.background)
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
        func ink(_ c: NSColor) -> Ink { let s = srgb(c); let (L, C, h) = oklch(s.r, s.g, s.b); return Ink(L: L, C: C, h: h) }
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
        var legible = true
        func single(_ c: NSColor, _ w: Double, _ l: Double) -> NSColor {
            let i = ink(c)
            guard let L = need(i, w, l) else { legible = false; return color(rgb(i, extreme), alpha: c.alphaComponent) }
            return L == i.L ? c : color(rgb(i, L), alpha: c.alphaComponent)
        }
        /// Moves the colours together, by the largest step any of them needs.
        func group(_ cs: [NSColor], _ w: Double, _ l: Double) -> [NSColor] {
            let inks = cs.map(ink)
            var shift = 0.0
            for i in inks {
                guard let L = need(i, w, l) else { legible = false; return cs.map { _ in color(rgb(i, extreme), alpha: 1) } }
                shift = max(shift, abs(L - i.L))
            }
            return zip(cs, inks).map { c, i in
                guard shift > 0 else { return c }
                var L = dark ? i.L + shift : i.L - shift
                if !ok(rgb(i, L), w, l) { L = need(Ink(L: L, C: i.C, h: i.h), w, l) ?? extreme }
                return color(rgb(i, L), alpha: c.alphaComponent)
            }
        }
        let text = single(palette.text, wT, lT), heading = single(palette.heading, wT, lT)
        let cursor = single(palette.cursor, wO, lO)
        let accents = group([palette.command, palette.environment, palette.math], wO, lO)
        let muted = group([palette.comment, palette.brace], wO, lO)
        let p = EditorPalette(
            name: "\(palette.name)@\(alpha)", isDark: dark, background: palette.background, text: text,
            command: accents[0], environment: accents[1], math: accents[2], brace: muted[1], comment: muted[0],
            heading: heading, selection: palette.selection, cursor: cursor)
        if legible {
            let kept = zip([palette.command, palette.environment, palette.math], accents).map { ink($1).C / max(ink($0).C, 1e-6) }
            legible = kept.min()! >= minChromaKept && separated(p)
        }
        let t = Tuned(palette: p, legible: legible)
        cache[key] = t
        return t
    }
    private struct Key: Hashable { let name: String, alpha: Double, raised: Bool, desktops: [Double] }
    private static var cache: [Key: Tuned] = [:]
    static var cacheCount: Int { lock.lock(); defer { lock.unlock() }; return cache.count }
    private static let lock = NSLock()

    /// Every pair of kinds apart, for normal vision and in the three dichromacy simulations
    /// (comments and braces may look alike; text keeps the wider margin from both).
    static func separated(_ p: EditorPalette) -> Bool {
        let kinds: [(String, NSColor)] = [("text", p.text), ("command", p.command), ("environment", p.environment),
                                          ("math", p.math), ("brace", p.brace), ("comment", p.comment)]
        let muted: Set = ["brace", "comment"]
        for a in 0..<kinds.count {
            for b in (a + 1)..<kinds.count {
                let (na, ca) = kinds[a], (nb, cb) = kinds[b]
                if muted.contains(na) && muted.contains(nb) { continue }
                let x = srgb(ca), y = srgb(cb)
                let faint = na != "text" && (muted.contains(na) || muted.contains(nb))
                let need = faint ? mutedSeparation : accentSeparation
                if deltaE(x, y) < need { return false }
                for d in Dichromacy.allCases where deltaE(d.simulate(x), d.simulate(y)) < cvdSeparation { return false }
            }
        }
        return true
    }

    /// Euclidean distance in OKLab; 0.02 is about one just-noticeable difference.
    static func deltaE(_ x: RGB, _ y: RGB) -> Double {
        func lab(_ c: RGB) -> (Double, Double, Double) { let (L, C, h) = oklch(c.r, c.g, c.b); return (L, C * cos(h), C * sin(h)) }
        let (a, b) = (lab(x), lab(y))
        return ((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)).squareRoot()
    }

    /// Brettel, Viénot and Mollon (1997) dichromacy simulation, with the sRGB matrices and
    /// separating planes precomputed in libDaltonLens (public domain).
    enum Dichromacy: CaseIterable {
        case protan, deutan, tritan
        private var data: (m1: [Double], m2: [Double], n: [Double]) {
            switch self {
            case .protan: return ([0.14980, 1.19548, -0.34528, 0.10764, 0.84864, 0.04372, 0.00384, -0.00540, 1.00156],
                                  [0.14570, 1.16172, -0.30742, 0.10816, 0.85291, 0.03892, 0.00386, -0.00524, 1.00139],
                                  [0.00048, 0.00393, -0.00441])
            case .deutan: return ([0.36477, 0.86381, -0.22858, 0.26294, 0.64245, 0.09462, -0.02006, 0.02728, 0.99278],
                                  [0.37298, 0.88166, -0.25464, 0.25954, 0.63506, 0.10540, -0.01980, 0.02784, 0.99196],
                                  [-0.00281, -0.00611, 0.00892])
            case .tritan: return ([1.01277, 0.13548, -0.14826, -0.01243, 0.86812, 0.14431, 0.07589, 0.80500, 0.11911],
                                  [0.93678, 0.18979, -0.12657, 0.06154, 0.81526, 0.12320, -0.37562, 1.12767, 0.24796],
                                  [0.03901, -0.02788, -0.01113])
            }
        }
        func simulate(_ c: RGB) -> RGB {
            let v = [Contrast.linear(c.r), Contrast.linear(c.g), Contrast.linear(c.b)], d = data
            let m = v[0] * d.n[0] + v[1] * d.n[1] + v[2] * d.n[2] >= 0 ? d.m1 : d.m2
            func row(_ i: Int) -> Double { Contrast.encoded(m[3 * i] * v[0] + m[3 * i + 1] * v[1] + m[3 * i + 2] * v[2]) }
            return (row(0), row(1), row(2))
        }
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

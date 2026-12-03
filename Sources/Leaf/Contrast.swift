import AppKit

/// Legible, calm syntax colours on every background.
///
/// Contrast is measured two ways: as WCAG 2 defines it, (L₁ + 0.05) / (L₂ + 0.05) with L the
/// relative luminance, and as APCA's lightness contrast Lc (Somers, APCA-W3 0.0.98G-4g, the
/// WCAG 3 draft), which follows perceived contrast better, above all for light text on a dark
/// background. Body text needs 7:1 and Lc 75, every other colour 4.5:1 and Lc 60.
///
/// Colours are moved only in lightness, in OKLab (Ottosson 2020), keeping hue and chroma. They
/// also sit on a ladder: comments and braces lowest, then the three accents a lightness step
/// (ΔL 0.04) apart in the palette's `ladder` order, then the text. Lightness is the one cue every
/// form of colour blindness keeps (Brettel, Viénot and Mollon 1997), so the kinds stay apart
/// for everyone, and the comments stay the faintest. Accents are kept dusty (chroma at most 0.13
/// in light themes, 0.11 in dark), comments and braces muted (0.04).
///
/// A see-through pane shows the theme colour P at opacity α over the blurred desktop D, blended
/// per channel: α·P + (1 − α)·D. The desktop is unknown, so colours are tuned against the
/// hardest desktop the background allows: black for a light theme, white for a dark one, as long
/// as the targets can still be met there; otherwise the hardest grey where they can, but never
/// easier than mid-grey (D = 0.5). Opaque and Frosted thus hold over any desktop. Light and Clear
/// show so much desktop that no colour reaches the targets over the darkest (light theme) or
/// brightest (dark theme) ones; there the targets are scaled down together and hold from that
/// grey on.
enum Contrast {
    /// WCAG 2 ratios: body text and headings; everything else (commands, maths, braces, comments).
    static let textTarget = 7.0, otherTarget = 4.5
    /// APCA Lc for the same two groups.
    static let textLc = 75.0, otherLc = 60.0
    /// OKLab lightness between neighbouring kinds on the ladder.
    static let step = 0.04
    /// Dusty accents, muted comments and braces (OKLCH chroma).
    static let lightAccentChroma = 0.13, darkAccentChroma = 0.11, mutedChroma = 0.04

    /// `palette` tuned for a pane of opacity `alpha` (1 = opaque). Results are cached: a look is
    /// resolved on every redraw.
    static func tuned(_ palette: EditorPalette, paneOpacity alpha: Double, raised: Bool) -> EditorPalette {
        let key = "\(palette.name)|\(alpha)|\(raised)"
        lock.lock(); defer { lock.unlock() }
        if let p = cache[key] { return p }
        let dark = palette.isDark
        // From the hardest desktop toward mid-grey, the first where the darkest (light theme) or
        // lightest (dark theme) colour possible still has 7.5:1, room for the targets.
        let bg = srgb(palette.background)
        func pane(_ d: Double) -> (r: Double, g: Double, b: Double) {
            (alpha * bg.r + (1 - alpha) * d, alpha * bg.g + (1 - alpha) * d, alpha * bg.b + (1 - alpha) * d)
        }
        func bestOn(_ d: Double) -> Double { ratio(dark ? 1 : 0, luminance(pane(d).r, pane(d).g, pane(d).b)) }
        var d = dark ? 1.0 : 0.0, best = bestOn(d)
        for k in 1...10 where best < 7.5 {
            d = dark ? 1 - Double(k) * 0.05 : Double(k) * 0.05
            best = bestOn(d)
        }
        let back = pane(d), backY = luminance(back.r, back.g, back.b)
        // Contrast in the theme's own polarity: a colour on the wrong side of the pane has none.
        func wcag(_ v: (r: Double, g: Double, b: Double)) -> Double {
            let y = luminance(v.r, v.g, v.b)
            return (y > backY) == dark ? ratio(y, backY) : 1
        }
        func lc(_ v: (r: Double, g: Double, b: Double)) -> Double {
            let c = apca(text: v, background: back)
            return dark ? -c : c
        }
        // The ceiling bounds what's reachable; targets beyond it are scaled down together, so
        // comments stay fainter than text.
        let lExt = dark ? darkMaxLightness : lightMinLightness
        let room = 0.97 * lc(fromOKLCH(lExt, 0, 0))
        var (wT, wO) = raised ? (10.0, 7.0) : (textTarget, otherTarget)
        var (lT, lO) = raised ? (90.0, 75.0) : (textLc, otherLc)
        wO = min(wO, best * wO / wT); wT = min(wT, best)
        lO *= min(lT, room) / lT; lT = min(lT, room)

        // Work in u, which grows with contrast: lightness on a dark theme, 1 − lightness on a light one.
        func u(_ L: Double) -> Double { dark ? L : 1 - L }
        let uExt = u(lExt)
        struct Ink { var L, C, h: Double }
        func ink(_ c: NSColor, maxChroma: Double = .infinity) -> Ink {
            let s = srgb(c)
            let (L, C, h) = oklch(s.r, s.g, s.b)
            return dark ? Ink(L: min(L, darkMaxLightness), C: min(C, maxChroma, darkMaxChroma), h: h)
                        : Ink(L: L, C: min(C, maxChroma), h: h)
        }
        func rgb(_ i: Ink, _ x: Double) -> (r: Double, g: Double, b: Double) { fromOKLCH(dark ? x : 1 - x, i.C, i.h) }
        /// The least u at which `i` reaches both targets (uExt if it can't).
        func floorU(_ i: Ink, _ w: Double, _ l: Double) -> Double {
            func ok(_ x: Double) -> Bool { let v = rgb(i, x); return wcag(v) >= w - 1e-9 && lc(v) >= l - 1e-6 }
            guard ok(uExt) else { return uExt }
            if ok(0) { return 0 }
            var a = 0.0, b = uExt
            for _ in 0..<32 { let m = (a + b) / 2; if ok(m) { b = m } else { a = m } }
            return b
        }
        func paint(_ i: Ink, _ x: Double, like c: NSColor) -> NSColor {
            capped(color(rgb(i, x), alpha: c.alphaComponent), dark: dark)
        }

        // Text, headings and the cursor: at least their targets.
        func strong(_ c: NSColor) -> (NSColor, Double) {
            let i = ink(c)
            let x = min(uExt, max(u(i.L), floorU(i, wT, lT)))
            return (paint(i, x, like: c), x)
        }
        let (text, uText) = strong(palette.text)
        let heading = strong(palette.heading).0, cursor = strong(palette.cursor).0

        // The ladder below the text.
        let accentChroma = dark ? darkAccentChroma : lightAccentChroma
        let comment = ink(palette.comment, maxChroma: mutedChroma), brace = ink(palette.brace, maxChroma: mutedChroma)
        let accents: [EditorPalette.Accent: (NSColor, Ink)] = [
            .command: (palette.command, ink(palette.command, maxChroma: accentChroma)),
            .environment: (palette.environment, ink(palette.environment, maxChroma: accentChroma)),
            .math: (palette.math, ink(palette.math, maxChroma: accentChroma))]
        let floorComment = floorU(comment, wO, lO), floorBrace = floorU(brace, wO, lO)
        let s = max(0, min(step, (uText - max(floorComment, floorBrace)) / 4))
        /// u kept within [lo, hi] (its floor winning over the step).
        func place(_ i: Ink, floor f: Double, _ lo: Double, _ hi: Double) -> Double {
            min(max(u(i.L), lo, f), max(hi, f))
        }
        let uComment = place(comment, floor: floorComment, 0, uText - 4 * s)
        let uBrace = place(brace, floor: floorBrace, 0, uText - 4 * s)
        var placed: [EditorPalette.Accent: NSColor] = [:]
        var prev = max(uComment, uBrace)
        let byLightness: [EditorPalette.Accent] = [.command, .environment, .math].sorted {
            u(accents[$0]!.1.L) < u(accents[$1]!.1.L)
        }
        let order = palette.ladder.count == 3 ? palette.ladder : byLightness
        for (n, a) in order.enumerated() {
            let (c, i) = accents[a]!
            let x = place(i, floor: floorU(i, wO, lO), prev + s, uText - Double(3 - n) * s)
            placed[a] = paint(i, x, like: c)
            prev = x
        }
        let p = EditorPalette(
            name: key, isDark: dark, background: palette.background, text: text,
            command: placed[.command]!, environment: placed[.environment]!, math: placed[.math]!,
            brace: paint(brace, uBrace, like: palette.brace), comment: paint(comment, uComment, like: palette.comment),
            heading: heading, selection: palette.selection, cursor: cursor, ladder: palette.ladder)
        cache[key] = p
        return p
    }
    private static var cache: [String: EditorPalette] = [:]
    private static let lock = NSLock()

    /// The ceiling: on a dark theme nothing is brighter than OKLCH lightness 0.92 (about #E6E6E6)
    /// nor more colourful than chroma 0.14, since near-white or vivid text on a dark, frosted pane
    /// seems to glow; on a light theme nothing is darker than 0.2 (about #1A1A1A).
    static let darkMaxLightness = 0.92, darkMaxChroma = 0.14, lightMinLightness = 0.2

    static func capped(_ c: NSColor, dark: Bool) -> NSColor {
        let s = srgb(c)
        let (L, C, h) = oklch(s.r, s.g, s.b)
        let L2 = dark ? min(L, darkMaxLightness) : max(L, lightMinLightness)
        let C2 = dark ? min(C, darkMaxChroma) : C
        guard abs(L2 - L) > 1e-4 || abs(C2 - C) > 1e-4 else { return c }
        return color(fromOKLCH(L2, C2, h), alpha: c.alphaComponent)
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

    private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func encoded(_ l: Double) -> Double {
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

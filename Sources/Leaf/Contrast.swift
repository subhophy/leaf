import AppKit

/// Legible syntax colours on every background. Contrast is measured as WCAG 2 defines it,
/// (L₁ + 0.05) / (L₂ + 0.05) with L the relative luminance, and a colour that falls short is made
/// darker or lighter in OKLCH, keeping its hue, by the least change that reaches the target.
///
/// A see-through pane shows the theme colour P at opacity α over the blurred desktop D, blended
/// per channel: α·P + (1 − α)·D. The desktop is unknown, so colours are tuned against a mid-grey
/// one (D = 0.5), the typical case on the theme's harder side; over a white or black desktop the
/// contrast at Light and Clear can be lower, since no colour can be legible on both extremes
/// there (see `EditorBackground`).
enum Contrast {
    /// Body text and headings; everything else (commands, maths, braces, comments).
    static let textTarget = 7.0, otherTarget = 4.5

    /// `palette` tuned for a pane of opacity `alpha` (1 = opaque). Colours that already reach
    /// their target are left as they are. Results are cached: a look is resolved on every redraw.
    static func tuned(_ palette: EditorPalette, paneOpacity alpha: Double, raised: Bool) -> EditorPalette {
        let key = "\(palette.name)|\(alpha)|\(raised)"
        lock.lock(); defer { lock.unlock() }
        if let p = cache[key] { return p }
        let back = backdropLuminance(palette.background, alpha: alpha, desktop: 0.5)
        // The best any colour can do on this backdrop; targets beyond it are scaled down together
        // so that comments stay fainter than text.
        let best = max(ratio(0, back), ratio(1, back))
        let text = min(raised ? 10 : textTarget, best)
        let other = min(raised ? textTarget : otherTarget, best * otherTarget / textTarget)
        func fix(_ c: NSColor, _ target: Double) -> NSColor { ensure(c, target, against: back) }
        let p = EditorPalette(
            name: key, isDark: palette.isDark, background: palette.background,
            text: fix(palette.text, text), command: fix(palette.command, other),
            environment: fix(palette.environment, other), math: fix(palette.math, other),
            brace: fix(palette.brace, other), comment: fix(palette.comment, other),
            heading: fix(palette.heading, text), selection: palette.selection, cursor: fix(palette.cursor, text))
        cache[key] = p
        return p
    }
    private static var cache: [String: EditorPalette] = [:]
    private static let lock = NSLock()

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

    /// Luminance of the pane: the theme colour at opacity `alpha` over a grey desktop of value `d`.
    static func backdropLuminance(_ background: NSColor, alpha: Double, desktop d: Double) -> Double {
        let s = srgb(background)
        func mix(_ x: Double) -> Double { alpha * x + (1 - alpha) * d }
        return luminance(mix(s.r), mix(s.g), mix(s.b))
    }

    /// `c` with its OKLCH lightness moved as little as possible until its contrast against a
    /// background of luminance `back` is at least `target`, or as far as it gets if unreachable.
    static func ensure(_ c: NSColor, _ target: Double, against back: Double) -> NSColor {
        let s = srgb(c)
        let (L0, C, h) = oklch(s.r, s.g, s.b)
        func contrast(_ L: Double) -> Double {
            let v = fromOKLCH(L, C, h)
            return ratio(luminance(v.r, v.g, v.b), back)
        }
        guard contrast(L0) < target else { return c }
        for i in 1...200 {
            let d = Double(i) * 0.005
            for L in [L0 - d, L0 + d] where L >= 0 && L <= 1 && contrast(L) >= target {
                return color(fromOKLCH(L, C, h), alpha: c.alphaComponent)
            }
        }
        let L = stride(from: 0.0, through: 1.0, by: 0.005).max { contrast($0) < contrast($1) } ?? L0
        return color(fromOKLCH(L, C, h), alpha: c.alphaComponent)
    }

    // MARK: Colour spaces

    private static func srgb(_ c: NSColor) -> (r: Double, g: Double, b: Double) {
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

import AppKit

/// The texture of a sheet of paper, in two layers drawn in the ink's colour, so they darken a light
/// paper and lighten a dark one by the same OKLab lightness step on any paper:
///
/// - Fibres, after the random fibre network of Kallmes & Corte, "The structure of paper I"
///   (Tappi 43, 1960): thin segments at random places and angles, part of them clumped into flocs
///   (Dodson, J. R. Stat. Soc. B 33, 1971). How many fibres cover a spot sets its shade, which
///   gives both single fibres and paper's soft, cloudy formation.
/// - Film grain on top, after Newson, Delon & Galerne, "A Stochastic Film Grain Model for
///   Resolution-Independent Rendering" (Computer Graphics Forum, 2017): disks of log-normal
///   radius at Poisson-distributed centres, λ = ln(1 / (1 − coverage)) / (π E[r²]), so a fraction
///   `coverage` of the paper lies under grains.
///
/// Both are drawn at the screen's own resolution into one seamless tile, the same in every run,
/// over a base colour chosen so that the textured paper averages the palette's paper.
enum PaperGrain {
    static let tile = 256.0                       // points
    /// The strongest lightness change of each layer.
    static let fibreStrength = 0.03, grainStrength = 0.03
    /// Fibres, in points: length, width, the paper's mean number of fibres over a spot, the share
    /// of fibres in flocs, flocs per square point and their spread.
    static let fibreLength = 7.0, fibreWidth = 0.15, fibreCover = 2.0
    static let flocShare = 0.35, flocDensity = 0.006, flocSpread = 7.0
    /// Grains, in points: median radius and its log-normal spread.
    static let coverage = 0.18, grainRadius = 0.14, radiusSpread = 0.4

    /// A pattern of paper in `ink`, for `draw(_:in:)` over `base(ink:paper:)`.
    static func pattern(ink: NSColor, paper: NSColor) -> NSColor {
        let alpha = alphas(ink: ink, paper: paper)
        return NSColor(patternImage: NSImage(size: NSSize(width: tile, height: tile), flipped: false) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            let scale = max(1, Int(abs(cg.userSpaceToDeviceSpaceTransform.a).rounded()))
            for (mask, a) in [(fibreMask(scale: scale), alpha.fibre), (grainMask(scale: scale), alpha.grain)] {
                guard let mask else { continue }
                cg.saveGState()
                cg.clip(to: rect, mask: mask)
                ink.withAlphaComponent(a).setFill()
                rect.fill(using: .sourceOver)
                cg.restoreGState()
            }
            return true
        })
    }

    /// The colour under the texture, set away from the ink so that the two together average
    /// `paper`: textured and flat areas of one paper then meet without an edge.
    static func base(ink: NSColor, paper: NSColor) -> NSColor {
        let alpha = alphas(ink: ink, paper: paper)
        // The masks average one half (fibres) and `coverage` (grains).
        let kept = (1 - alpha.fibre / 2) * (1 - alpha.grain * coverage)
        guard let p = paper.usingColorSpace(.sRGB), let i = ink.usingColorSpace(.sRGB) else { return paper }
        func lift(_ p: CGFloat, _ i: CGFloat) -> CGFloat { max(0, min(1, (p - i * (1 - kept)) / kept)) }
        return NSColor(srgbRed: lift(p.redComponent, i.redComponent), green: lift(p.greenComponent, i.greenComponent),
                       blue: lift(p.blueComponent, i.blueComponent), alpha: 1)
    }

    /// Each layer's alpha, so that it moves OKLab lightness by its strength on this paper.
    private static func alphas(ink: NSColor, paper: NSColor) -> (fibre: CGFloat, grain: CGFloat) {
        let step = max(abs(Contrast.oklch(ink).L - Contrast.oklch(paper).L), max(fibreStrength, grainStrength))
        return (fibreStrength / step, grainStrength / step)
    }

    /// Fills `rect` with `pattern`. In a layer-backed view the pattern is fixed to the view's own
    /// coordinates already, so it scrolls with the text.
    static func draw(_ pattern: NSColor, in rect: NSRect) {
        pattern.setFill()
        rect.fill(using: .sourceOver)
    }

    /// The fibres' shade at `scale` pixels a point: white where most fibres lie.
    private static func fibreMask(scale: Int) -> CGImage? {
        let n = Int(tile) * scale, s = Double(scale)
        var mass = [Float](repeating: 0, count: n * n)
        var rng = SplitMix64(seed: 5)
        let flocs = (0..<Int(flocDensity * tile * tile)).map { _ in
            (x: Double.random(in: 0..<tile, using: &rng), y: Double.random(in: 0..<tile, using: &rng))
        }
        let count = Int(fibreCover * tile * tile / (fibreLength * fibreWidth))
        for i in 0..<count {
            var x = Double.random(in: 0..<tile, using: &rng), y = Double.random(in: 0..<tile, using: &rng)
            if Double(i) < flocShare * Double(count), let floc = flocs.randomElement(using: &rng) {
                x = floc.x + flocSpread * rng.normal()
                y = floc.y + flocSpread * rng.normal()
            }
            let angle = Double.random(in: 0..<Double.pi, using: &rng)
            let length = fibreLength * exp(0.3 * rng.normal())
            let steps = Int(2 * length * s) + 1          // two samples a pixel
            for k in 0...steps {
                let t = Double(k) / Double(steps) - 0.5
                let px = Int(((x + cos(angle) * length * t) * s).rounded(.down))
                let py = Int(((y + sin(angle) * length * t) * s).rounded(.down))
                mass[wrap(py, n) * n + wrap(px, n)] += 1     // the tile wraps round
            }
        }
        // Shades spread over the middle 99% of a normal distribution: ±2.58 standard deviations.
        let mean = mass.reduce(0, +) / Float(mass.count)
        let sd = max((mass.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(mass.count)).squareRoot(), 1e-6)
        let bytes = mass.map { UInt8(max(0, min(1, ($0 - mean) / (5.15 * sd) + 0.5)) * 255) }
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func wrap(_ i: Int, _ n: Int) -> Int { (i % n + n) % n }

    /// The grains at `scale` pixels a point: white under a grain. Grains across an edge are drawn
    /// on the far side too, so tiles meet without a seam; overlapping grains show once.
    private static func grainMask(scale: Int) -> CGImage? {
        let n = Int(tile) * scale
        guard let cg = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                 space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        cg.setFillColor(gray: 0, alpha: 1)
        cg.fill(CGRect(x: 0, y: 0, width: n, height: n))
        cg.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        cg.setFillColor(gray: 1, alpha: 1)
        var rng = SplitMix64(seed: 3)
        let meanSquare = exp(2 * log(grainRadius) + 2 * radiusSpread * radiusSpread)   // E[r²]
        let count = Int(log(1 / (1 - coverage)) / (.pi * meanSquare) * tile * tile)
        for _ in 0..<count {
            let x = Double.random(in: 0..<tile, using: &rng), y = Double.random(in: 0..<tile, using: &rng)
            let r = grainRadius * exp(radiusSpread * rng.normal())
            for dx in [-tile, 0, tile] where x + dx + r > 0 && x + dx - r < tile {
                for dy in [-tile, 0, tile] where y + dy + r > 0 && y + dy - r < tile {
                    cg.fillEllipse(in: CGRect(x: x + dx - r, y: y + dy - r, width: 2 * r, height: 2 * r))
                }
            }
        }
        return cg.makeImage()
    }
}

/// A small seeded generator (Steele, Lea & Flood 2014), so the texture is the same in every run.
private struct SplitMix64: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E4B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A standard normal number (Box–Muller).
    mutating func normal() -> Double {
        let u = Double.random(in: 0..<1, using: &self), v = Double.random(in: 0..<1, using: &self)
        return sqrt(-2 * log(1 - u)) * cos(2 * .pi * v)
    }
}

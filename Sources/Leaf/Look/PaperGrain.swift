import AppKit

/// The texture of a sheet of paper: layers, each a grey mask laid on in one colour by the same
/// OKLab lightness step on any paper. Ink-coloured layers darken a light paper and lighten a dark
/// one; the others go the other way, toward white or black.
///
/// - Fibres, after the random fibre network of Kallmes & Corte, "The structure of paper I"
///   (Tappi 43, 1960): thin segments at random places and angles, part of them clumped into flocs
///   (Dodson, J. R. Stat. Soc. B 33, 1971). How many fibres cover a spot sets its shade, which
///   gives both single fibres and paper's soft, cloudy formation.
/// - Grains, after Newson, Delon & Galerne, "A Stochastic Film Grain Model for
///   Resolution-Independent Rendering" (Computer Graphics Forum, 2017): disks of log-normal
///   radius at Poisson-distributed centres, λ = ln(1 / (1 − coverage)) / (π E[r²]), so a fraction
///   `coverage` of the paper lies under them. Two kinds: fine film grain in ink and paler flecks,
///   so the texture is irregular, not even noise. No grain grows past `largestGrain` times its
///   median, so none reads as a dot.
///
/// All are drawn at the screen's own resolution into one seamless tile, the same in every run,
/// over a base colour chosen so that the textured paper averages the palette's paper.
enum PaperGrain {
    static let tile = 256.0                       // points
    static let largestGrain = 2.0                 // times the median radius
    /// How much stronger every layer is on a light paper, where the same step shows less.
    static let lightPaperBoost = 1.5
    /// Each grain's density, between `lightestShade` and 1, as a real grain's silver or dye is
    /// never quite the same twice.
    static let lightestShade = 0.4
    static var meanShade: Double { (1 + lightestShade) / 2 }

    /// Fibres, in points: length, width, the paper's mean number of fibres over a spot, the share
    /// of fibres in flocs, flocs per square point and their spread.
    static let fibreLength = 7.0, fibreWidth = 0.15, fibreCover = 2.0
    static let flocShare = 0.35, flocDensity = 0.006, flocSpread = 7.0

    /// One layer: its mask, how much it moves lightness at most, and whether it goes toward the ink.
    private struct Layer {
        enum Kind { case fibres, grains(coverage: Double, radius: Double, spread: Double, seed: UInt64) }
        let kind: Kind, strength: Double, towardInk: Bool
        /// The mask's mean: one half for fibres (shades spread round the middle), `coverage` for grains.
        var meanMask: Double {
            switch kind {
            case .fibres: return 0.5
            case .grains(let coverage, _, _, _): return coverage * meanShade
            }
        }
        func mask(scale: Int) -> CGImage? {
            switch kind {
            case .fibres:
                return PaperGrain.fibreMask(scale: scale)
            case .grains(let coverage, let radius, let spread, let seed):
                return PaperGrain.grainMask(scale: scale, coverage: coverage, radius: radius, spread: spread,
                                            seed: seed)
            }
        }
    }

    /// Bottom to top: fibres, fine film grain and paler flecks. Radii in points
    /// (median and log-normal spread).
    private static let layers = [
        Layer(kind: .fibres, strength: 0.04, towardInk: true),
        Layer(kind: .grains(coverage: 0.18, radius: 0.16, spread: 0.4, seed: 3), strength: 0.05, towardInk: true),
        Layer(kind: .grains(coverage: 0.06, radius: 0.16, spread: 0.5, seed: 7), strength: 0.05, towardInk: false),
    ]

    /// The texture of a paper in `ink`, to draw over `base(ink:paper:)`; `strength` scales every
    /// layer (a lighter texture for a surface beside the paper, such as the sidebar).
    static func texture(ink: NSColor, paper: NSColor, strength: Double = 1) -> Texture {
        Texture(paints: layers.map { paint($0, ink: ink, paper: paper, strength: strength).cgColor })
    }

    /// One paper's texture: its layers composed into a tile once per screen scale, then tiled.
    final class Texture: @unchecked Sendable {
        private let paints: [CGColor]
        private let lock = NSLock()
        private var tiles: [Int: CGImage] = [:]

        fileprivate init(paints: [CGColor]) { self.paints = paints }

        /// Fills `rect` of the current context. Tiles start at the view's own origin, so in a
        /// scrolling view the texture moves with what the view shows.
        func draw(in rect: NSRect) {
            guard let cg = NSGraphicsContext.current?.cgContext else { return }
            let scale = max(1, Int(abs(cg.userSpaceToDeviceSpaceTransform.a).rounded()))
            guard let image = tile(scale: scale) else { return }
            cg.saveGState()
            cg.clip(to: rect)
            cg.draw(image, in: CGRect(x: 0, y: 0, width: PaperGrain.tile, height: PaperGrain.tile), byTiling: true)
            cg.restoreGState()
        }

        /// The texture's tile at a screen scale, `PaperGrain.tile` points square.
        func tile(scale: Int) -> CGImage? {
            lock.withLock {
                if let made = tiles[scale] { return made }
                let n = Int(PaperGrain.tile) * scale
                guard let cg = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                let all = CGRect(x: 0, y: 0, width: n, height: n)
                for (mask, paint) in zip(PaperGrain.masks(scale: scale), paints) {
                    guard let mask else { continue }
                    cg.saveGState()
                    cg.clip(to: all, mask: mask)
                    cg.setFillColor(paint)
                    cg.fill(all)
                    cg.restoreGState()
                }
                let made = cg.makeImage()
                tiles[scale] = made
                return made
            }
        }
    }

    /// Makes the masks ahead, off the main thread, so a textured paper's first window opens fast.
    static func prepare() {
        DispatchQueue.global(qos: .userInitiated).async {
            for scale in [2, 1] { _ = masks(scale: scale) }
        }
    }

    /// The colour under the texture, set so that the two together average `paper`: textured and
    /// flat areas of one paper then meet without an edge. Each layer, on average, takes a share
    /// ā of its colour c: x ↦ (1 − ā) x + ā c, so the whole is linear in the base and inverts.
    static func base(ink: NSColor, paper: NSColor) -> NSColor {
        guard let p = paper.usingColorSpace(.sRGB) else { return paper }
        var gain = 1.0, offset = [0.0, 0.0, 0.0]          // average = gain · base + offset
        for layer in layers {
            guard let c = paint(layer, ink: ink, paper: paper).usingColorSpace(.sRGB) else { continue }
            let a = Double(c.alphaComponent) * layer.meanMask
            let rgb = [c.redComponent, c.greenComponent, c.blueComponent].map(Double.init)
            gain *= 1 - a
            offset = zip(offset, rgb).map { (1 - a) * $0 + a * $1 }
        }
        let target = [p.redComponent, p.greenComponent, p.blueComponent].map(Double.init)
        let b = zip(target, offset).map { max(0, min(1, ($0 - $1) / gain)) }
        return NSColor(srgbRed: CGFloat(b[0]), green: CGFloat(b[1]), blue: CGFloat(b[2]), alpha: 1)
    }

    /// A layer's colour, at the alpha that moves OKLab lightness by its strength on this paper.
    private static func paint(_ layer: Layer, ink: NSColor, paper: NSColor, strength: Double = 1) -> NSColor {
        let paperL = Contrast.oklch(paper).L
        let light = paperL > Contrast.oklch(ink).L
        let colour = layer.towardInk ? ink : (light ? NSColor.white : NSColor.black)
        let move = layer.strength * (light ? lightPaperBoost : 1)
        let step = max(abs(Contrast.oklch(colour).L - paperL), move)
        return colour.withAlphaComponent(strength * move / step)
    }

    /// The layers' masks at `scale`, made once and shared by every pane that shows paper.
    fileprivate static func masks(scale: Int) -> [CGImage?] {
        maskLock.withLock {
            if let made = madeMasks[scale] { return made }
            let made = layers.map { $0.mask(scale: scale) }
            madeMasks[scale] = made
            return made
        }
    }
    private static let maskLock = NSLock()
    private static var madeMasks: [Int: [CGImage?]] = [:]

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
        return grayImage(mass.map { UInt8(max(0, min(1, ($0 - mean) / (5.15 * sd) + 0.5)) * 255) }, size: n)
    }

    /// An 8-bit grey image, `size` pixels square.
    private static func grayImage(_ bytes: [UInt8], size n: Int) -> CGImage? {
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private static func wrap(_ i: Int, _ n: Int) -> Int { (i % n + n) % n }

    /// Grains at `scale` pixels a point: each grain's density under it, written straight into the
    /// pixels with an antialiased edge. Where grains overlap the denser shows, as in a union of
    /// disks; positions wrap round, so tiles meet without a seam.
    private static func grainMask(scale: Int, coverage: Double, radius: Double, spread: Double,
                                  seed: UInt64) -> CGImage? {
        let n = Int(tile) * scale, s = Double(scale)
        var bytes = [UInt8](repeating: 0, count: n * n)
        var rng = SplitMix64(seed: seed)
        let meanSquare = exp(2 * log(radius) + 2 * spread * spread)   // E[r²]
        let count = Int(log(1 / (1 - coverage)) / (.pi * meanSquare) * tile * tile)
        for _ in 0..<count {
            let x = Double.random(in: 0..<tile, using: &rng) * s, y = Double.random(in: 0..<tile, using: &rng) * s
            let r = radius * min(exp(spread * rng.normal()), largestGrain) * s
            let shade = Double.random(in: lightestShade...1, using: &rng)
            for py in Int((y - r - 1).rounded(.down))...Int((y + r + 1).rounded(.up)) {
                for px in Int((x - r - 1).rounded(.down))...Int((x + r + 1).rounded(.up)) {
                    // How much of the pixel the disk covers, to a pixel-wide edge.
                    let cover = r + 0.5 - ((Double(px) + 0.5 - x) * (Double(px) + 0.5 - x)
                                           + (Double(py) + 0.5 - y) * (Double(py) + 0.5 - y)).squareRoot()
                    guard cover > 0 else { continue }
                    let i = wrap(py, n) * n + wrap(px, n)
                    bytes[i] = max(bytes[i], UInt8(min(cover, 1) * shade * 255))
                }
            }
        }
        return grayImage(bytes, size: n)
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

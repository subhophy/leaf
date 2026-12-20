import AppKit

/// Film grain for a paper, after the Boolean model of Newson, Delon & Galerne, "A Stochastic Film
/// Grain Model for Resolution-Independent Rendering" (Computer Graphics Forum, 2017): grain centres
/// fall as a Poisson process, each grain a disk of log-normal radius, with intensity
/// λ = ln(1 / (1 − coverage)) / (π E[r²]) so that a fraction `coverage` of the paper lies under
/// grains. Drawing the disks at the screen's own resolution, with antialiasing, stands in for the
/// lens's blur.
///
/// Grains take the ink's colour, so they darken a light paper and lighten a dark one, by the same
/// OKLab lightness step `strength` on any paper. The grain is one seamless tile, the same in every
/// run, drawn sharp at 1x and 2x.
enum FilmGrain {
    static let coverage = 0.18
    static let strength = 0.04
    /// Grain radii, in points: median and log-normal spread.
    static let medianRadius = 0.14, radiusSpread = 0.4
    static let tile = 128.0

    /// A pattern of grains in `ink` on `paper`, for `draw(_:in:of:)`.
    static func pattern(ink: NSColor, paper: NSColor) -> NSColor {
        let alpha = min(1, strength / max(abs(Contrast.oklch(ink).L - Contrast.oklch(paper).L), strength))
        return NSColor(patternImage: NSImage(size: NSSize(width: tile, height: tile), flipped: false) { _ in
            ink.withAlphaComponent(alpha).setFill()
            let path = NSBezierPath()
            for g in grains {
                // Grains across an edge also show on the far side, so tiles meet without a seam.
                for dx in [-tile, 0, tile] where g.x + dx + g.r > 0 && g.x + dx - g.r < tile {
                    for dy in [-tile, 0, tile] where g.y + dy + g.r > 0 && g.y + dy - g.r < tile {
                        path.appendOval(in: NSRect(x: g.x + dx - g.r, y: g.y + dy - g.r, width: 2 * g.r, height: 2 * g.r))
                    }
                }
            }
            path.windingRule = .nonZero    // overlapping grains show once: the union of the disks
            path.fill()
            return true
        })
    }

    /// Fills `rect` with `pattern`, fixed to `view` so it moves with what the view shows.
    static func draw(_ pattern: NSColor, in rect: NSRect, of view: NSView) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        context.patternPhase = view.convert(NSPoint.zero, to: nil)
        pattern.setFill()
        rect.fill(using: .sourceOver)
        context.restoreGraphicsState()
    }

    private static let grains: [(x: Double, y: Double, r: Double)] = {
        var rng = SplitMix64(seed: 3)
        let meanSquare = exp(2 * log(medianRadius) + 2 * radiusSpread * radiusSpread)   // E[r²]
        let count = Int(log(1 / (1 - coverage)) / (.pi * meanSquare) * tile * tile)
        return (0..<count).map { _ in
            // Box–Muller for the radius's normal logarithm.
            let z = sqrt(-2 * log(1 - Double.random(in: 0..<1, using: &rng))) * cos(2 * .pi * Double.random(in: 0..<1, using: &rng))
            return (Double.random(in: 0..<tile, using: &rng), Double.random(in: 0..<tile, using: &rng),
                    medianRadius * exp(radiusSpread * z))
        }
    }()
}

/// A small seeded generator (Steele, Lea & Flood 2014), so the grain is the same in every run.
private struct SplitMix64: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE5_E4B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

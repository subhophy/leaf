import AppKit

/// The soft shade round PDF pages (`Look.pageShade`), which lifts them off the panes, and marks
/// their edges on panes as white as they are. It belongs to the pages: it falls from their edges,
/// as from sheets lying on the panes, and nowhere else. The PDF view draws it under its pages
/// (`LeafPDFView.placeShades`), and the split view goes on with it past the edge of their pane
/// (`LeafSplitView.placeShades`), both from the same frames (`LeafPDFView.shaded`).
@MainActor final class PageShades {
    /// How far the shade reaches, to nothing.
    static let reach: CGFloat = 12
    /// The spread of its fall from the page's edge.
    private static let spread: CGFloat = 3.5
    /// Its colour, and how strong it is at the page's edge.
    struct Tone: Equatable { let color: NSColor, strength: Float }

    private let zPosition: CGFloat
    private var layers: [CALayer] = []
    init(zPosition: CGFloat = 0) { self.zPosition = zPosition }

    /// Shades `pages`, given in `layer`'s coordinates, in which a point is `scale` long, in `tone` (nil: not at all).
    func place(_ pages: [CGRect], tone: Tone?, in layer: CALayer, scale: CGFloat = 1) {
        let pages = tone == nil ? [] : pages
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while layers.count < pages.count {
            let shade = CALayer()
            shade.zPosition = zPosition
            shade.shadowOffset = .zero
            layers.append(shade)
        }
        for (i, shade) in layers.enumerated() {
            shade.isHidden = i >= pages.count
            guard !shade.isHidden, let tone else { continue }
            if shade.superlayer !== layer { layer.addSublayer(shade) }
            shade.frame = pages[i]
            shade.shadowColor = tone.color.cgColor
            shade.shadowOpacity = tone.strength * 2          // a shadow is at half its strength at the edge
            shade.shadowRadius = Self.spread * scale
            shade.shadowPath = CGPath(rect: shade.bounds, transform: nil)
        }
    }
}

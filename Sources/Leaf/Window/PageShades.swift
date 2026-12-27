import AppKit

/// The soft shade round PDF pages that lie on panes as white as they are (`Look.panesLikePaper`),
/// where a page's edge wouldn't show otherwise. It belongs to the pages: it falls from their edges,
/// as from sheets lying on the panes, and nowhere else. The PDF view draws it under its pages
/// (`LeafPDFView.placeShades`), and the split view goes on with it past the edge of their pane
/// (`LeafSplitView.placeShades`), both from the same frames (`LeafPDFView.shaded`).
@MainActor final class PageShades {
    /// How far the shade reaches, to nothing.
    static let reach: CGFloat = 12
    /// How dark it is at the page's edge, and the spread of its fall from there.
    private static let strength: Float = 0.07, spread: CGFloat = 3.5

    private let zPosition: CGFloat
    private var layers: [CALayer] = []
    init(zPosition: CGFloat = 0) { self.zPosition = zPosition }

    /// Shades `pages`, given in `layer`'s coordinates, in which a point is `scale` long.
    func place(_ pages: [CGRect], in layer: CALayer, scale: CGFloat = 1) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while layers.count < pages.count {
            let shade = CALayer()
            shade.zPosition = zPosition
            shade.shadowOpacity = Self.strength * 2          // a shadow is at half its strength at the edge
            shade.shadowOffset = .zero
            layers.append(shade)
        }
        for (i, shade) in layers.enumerated() {
            shade.isHidden = i >= pages.count
            guard !shade.isHidden else { continue }
            if shade.superlayer !== layer { layer.addSublayer(shade) }
            shade.frame = pages[i]
            shade.shadowRadius = Self.spread * scale
            shade.shadowPath = CGPath(rect: shade.bounds, transform: nil)
        }
    }
}

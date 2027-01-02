import AppKit
import SwiftUI

/// The colour schemes as small pictures, each in the variant (light or dark) the theme shows:
/// circles in the menus (`ColorsPicker`), tiles in Settings (`ColorTiles`).
extension EditorPalette {
    /// A circle, half paper and half command colour, for a menu item; the chosen one has a ring.
    /// It is the same size with and without the ring, so the circles keep their places.
    @MainActor func circle(chosen: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 28, height: 28), flipped: false) { [background, command] bounds in
            let disc = bounds.insetBy(dx: 4, dy: 4)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(ovalIn: disc).addClip()
            background.setFill()
            disc.fill()
            let half = NSBezierPath()
            half.move(to: NSPoint(x: disc.minX, y: disc.minY))
            half.line(to: NSPoint(x: disc.maxX, y: disc.minY))
            half.line(to: NSPoint(x: disc.maxX, y: disc.maxY))
            half.close()
            command.setFill()
            half.fill()
            NSGraphicsContext.restoreGraphicsState()
            let rim = NSBezierPath(ovalIn: disc)
            NSColor.labelColor.withAlphaComponent(0.25).setStroke()
            rim.stroke()
            if chosen {
                let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                NSColor.controlAccentColor.setStroke()
                ring.stroke()
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Every colour scheme as a small page of code, its name below; a click chooses it.
struct ColorTiles: View {
    var settings: LookSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Colors")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(EditorColors.allCases) { colors in
                    let chosen = settings.prefs.colors == colors
                    Button { settings.prefs.colors = colors } label: {
                        VStack(spacing: 6) {
                            page(settings.palette(of: colors), chosen: chosen)
                            Text(colors.label).font(.callout).fontWeight(chosen ? .semibold : .regular)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colors")
    }

    /// A heading, text with maths, an environment and a comment, as strokes this many points long.
    private static let lines: [[(ink: KeyPath<EditorPalette, NSColor>, length: CGFloat)]] = [
        [(\.command, 22), (\.heading, 26)],
        [(\.text, 18), (\.math, 20), (\.text, 12)],
        [(\.environment, 30), (\.text, 16)],
        [(\.comment, 40)],
    ]

    private func page(_ palette: EditorPalette, chosen: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.lines.indices, id: \.self) { line in
                HStack(spacing: 4) {
                    ForEach(Self.lines[line].indices, id: \.self) { i in
                        let stroke = Self.lines[line][i]
                        Capsule().fill(Color(nsColor: palette[keyPath: stroke.ink])).frame(width: stroke.length, height: 4)
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: palette.background), in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.2)) }
        .overlay { if chosen { shape.inset(by: -3).stroke(Color.accentColor, lineWidth: 2.5) } }
    }
}

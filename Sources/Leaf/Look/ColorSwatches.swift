import AppKit
import SwiftUI

/// The colour schemes as small pictures, each in the variant (light or dark) the theme shows:
/// full-width bands in the menus (`ColorBand`), tiles in Settings (`ColorTiles`).

/// A scheme's picture for a menu item, a swatch of its paper. It carries the palette, and marks the
/// item for `ColorBand`, which takes its place.
final class ColorSwatch: NSImage {
    private(set) nonisolated(unsafe) var palette: EditorPalette?

    convenience init(_ palette: EditorPalette) {
        self.init(size: NSSize(width: 16, height: 16))
        self.palette = palette
        addRepresentation(NSCustomImageRep(size: size, flipped: false) { bounds in
            palette.background.setFill()
            bounds.fill()
            return true
        })
    }
}

/// A menu item drawn as a band across the whole menu: the scheme's name on its paper, in its
/// command colour, and its code colours at the end. SwiftUI makes the item and keeps its title,
/// image and tick; the band shows what the item holds now, and choosing it performs the item.
final class ColorBand: NSView {
    /// From now on, every menu item that has a `ColorSwatch` is a band. Called before the first menu is made.
    @MainActor static func watchMenus() {
        // Any menu in the process posts this, so perhaps off the main thread; Leaf's own are made on it.
        _ = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: nil) { n in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated {
                for item in (n.object as? NSMenu)?.items ?? [] where item.view == nil && item.image is ColorSwatch {
                    item.view = ColorBand(item.title)
                }
            }
        }
    }

    private init(_ title: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 190, height: 28))
        autoresizingMask = .width
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard let item = enclosingMenuItem, let palette = (item.image as? ColorSwatch)?.palette else { return }
        palette.background.setFill()
        bounds.fill()
        // The highlight is an outline without a colour of its own, so the scheme's always show as they are.
        if item.isHighlighted {
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 6, yRadius: 6)
            outline.lineWidth = 2
            (palette.isDark ? NSColor.white : .black).withAlphaComponent(0.6).setStroke()
            outline.stroke()
        }

        let font = NSFont.systemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .semibold)
        let ink: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.command]
        func draw(_ text: String, x: CGFloat) {
            let size = text.size(withAttributes: ink)
            text.draw(at: NSPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: ink)
        }
        if item.state == .on { draw("✓", x: 10) }
        draw(item.title, x: 28)

        let dot: CGFloat = 7, gap: CGFloat = 3
        var x = bounds.maxX - 14 - 3 * dot - 2 * gap
        for color in [palette.command, palette.environment, palette.math] {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: (bounds.height - dot) / 2, width: dot, height: dot)).fill()
            x += dot + gap
        }
    }

    // A view in a menu gets the clicks and keys that would have chosen its item.
    override var acceptsFirstResponder: Bool { true }
    override func mouseUp(with event: NSEvent) { choose() }
    override func keyDown(with event: NSEvent) {
        if ["\r", "\u{3}", " "].contains(event.charactersIgnoringModifiers) { choose() } else { super.keyDown(with: event) }
    }
    override func accessibilityPerformPress() -> Bool { choose(); return true }
    override func accessibilityValue() -> Any? { enclosingMenuItem?.state == .on ? "selected" : nil }

    private func choose() {
        guard let item = enclosingMenuItem, let menu = item.menu else { return }
        menu.cancelTracking()
        menu.performActionForItem(at: menu.index(of: item))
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

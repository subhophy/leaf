import AppKit
import SwiftUI

/// Title bar controls on a pill of frosted glass, floating over the content under the bar, every
/// pill alike (`Glass`). The glass takes the tone of what lies under it: light, with dark ink, over pages;
/// the theme's own over text, so a pill over a dark editor is dark glass, not a light patch.
/// The same glass in an inactive window, as the system draws it there (no outline or backing
/// of Leaf's own).
struct TitlebarGlass: ViewModifier {
    /// On a pill of its own; or, false, on the title's (`TitlebarBacking`), taking only the ink.
    var pill = true
    /// Whether the whole content fades in an inactive window; false where it fades its own ink.
    var fadesInk = true

    func body(content: Content) -> some View {
        content
            .modifier(TitlebarInk.Fade(shown: fadesInk))
            .modifier(Glass(shown: pill))
            .modifier(TitlebarTone())
    }

    /// Glass of Leaf's own: the clearest material (a blur of what lies under it, faintly
    /// tinted) and the lit rim. Over paper the material lets a little of the page through as it
    /// is (`paperClear`): on white, with no colour for a blur to carry, it read as flat frosted
    /// grey (7% of what lies under it showing, against 9 to 14% over the editor). The haze
    /// under the bar keeps the ink readable on it. macOS's Liquid Glass drew pills made after the window opened (on a view
    /// switch) whiter and clearer than the ones made with it, whatever variant was asked for.
    private struct Glass: ViewModifier {
        var shown: Bool
        @Environment(\.titlebarOnPaper) private var onPaper
        /// How much of the page shows through the material over paper, unblurred.
        private static let paperClear = 0.03
        func body(content: Content) -> some View {
            content
                .background {
                    if shown {
                        Capsule().fill(.ultraThinMaterial).opacity(onPaper ? 1 - Self.paperClear : 1)
                    }
                }
                .overlay { if shown { Rim() } }
        }
    }

    /// The glass's lit edge, as iOS draws it: bright along the top, fading round the sides, a
    /// little light again at the bottom. Dark on light glass, where a bright edge vanishes.
    private struct Rim: View {
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            let ink: Color = scheme == .dark ? .white : .black
            let top = scheme == .dark ? 0.35 : 0.14
            Capsule()
                .strokeBorder(LinearGradient(colors: [ink.opacity(top), ink.opacity(top / 5), ink.opacity(top / 2)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// A pill takes the tone of what lies under most of it (`TitlebarPaper`): light over a page,
/// the theme's elsewhere, its glass and all its ink alike (frosted glass hides what lies
/// behind, so ink reads on the glass, not on what is under it). Crisp: no glow, which read
/// as blur.
struct TitlebarTone: ViewModifier {
    @State private var overPages = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.signals) private var signals
    @Environment(\.paperSignals) private var paperSignals
    @Environment(\.windowTone) private var window

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, overPages ? .light : scheme)
            .environment(\.signals, overPages ? paperSignals : signals)       // amber that reads on light glass
            .environment(\.titlebarOnPaper, overPages)
            .environment(\.windowTone, window ?? WindowTone(scheme: scheme, signals: signals))
            .background(Probe(overPages: $overPages))
    }

    /// The window's own tone again, not the pill's: for what a pill opens (`titlebarPopover`).
    struct Undone: ViewModifier {
        @Environment(\.colorScheme) private var scheme
        @Environment(\.signals) private var signals
        @Environment(\.windowTone) private var window
        func body(content: Content) -> some View {
            content
                .environment(\.colorScheme, window?.scheme ?? scheme)
                .environment(\.signals, window?.signals ?? signals)
        }
    }

    /// Asks `TitlebarPaper` about its own place whenever pages or pills move: where it is drawn, as pills on their way
    /// are carried by their layers (`slideContent`), and what the window shows of it.
    private struct Probe: NSViewRepresentable {
        @Binding var overPages: Bool
        func makeNSView(context: Context) -> Tracker { Tracker() }
        func updateNSView(_ v: Tracker, context: Context) {
            v.report = { now in DispatchQueue.main.async { overPages = now } }
            v.check()
        }

        final class Tracker: NSView {
            var report: (Bool) -> Void = { _ in }
            private var over: Bool?
            private let observers = Observers()

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                observers.removeAll()
                TitlebarPills.views.add(self)
                if let w = window {
                    observers.observe(.titlebarPaperMoved, object: w) { [weak self] _ in self?.needsLayout = true }
                }
                check()
            }

            override func layout() {
                super.layout()
                check()
            }

            func check() {
                guard let w = window else { return }
                var place = convert(bounds, to: nil)
                guard place.minY < w.frame.height else { return }      // waiting out of sight (`TitlebarRow`)
                if let layer, let all = w.contentView?.superview?.layer {
                    let drawn = layer.convert(layer.bounds, to: all).intersection(all.bounds)
                    guard drawn.width >= 1 else { return }
                    (place.origin.x, place.size.width) = (drawn.minX, drawn.width)
                }
                let now = TitlebarPaper.overPages(place, in: w, was: over)
                guard now != over else { return }
                over = now
                report(now)
            }
        }
    }
}

/// Title bar controls that belong together, side by side, on one pill of glass.
struct TitlebarGroup<Content: View>: View {
    /// False where its pill is drawn for it (`TitlebarGlass.pill`).
    var pill = true
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .font(TitlebarHover.font)
            .modifier(TitlebarGlass(pill: pill))
    }
}

/// The title bar controls' colour: the label colour, faded to the strength of the secondary label
/// colour when the window is not the key window. The fade is an opacity, not a colour, because a
/// menu's label (the sync status, the settings) is drawn by AppKit in the label colour whatever
/// SwiftUI's foreground style.
/// The ink fades on its pill, not with it (`TitlebarGlass`).
struct TitlebarInk: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.primary)
    }

    struct Fade: ViewModifier {
        var shown = true
        @Environment(\.controlActiveState) private var state
        @Environment(\.colorScheme) private var scheme

        func body(content: Content) -> some View {
            content.opacity(shown && state == .inactive ? TitlebarInk.fade(scheme) : 1)
        }
    }

    /// The secondary label colour's strength over the label colour's, in the scheme's appearance
    /// (the tertiary one, the plain title bar's, all but vanished on clear glass).
    static func fade(_ scheme: ColorScheme) -> CGFloat {
        var fade: CGFloat = 1
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            func alpha(_ c: NSColor) -> CGFloat { c.usingColorSpace(.sRGB)?.alphaComponent ?? 1 }
            fade = alpha(.secondaryLabelColor) / alpha(.labelColor)
        }
        return fade
    }
}

/// The gap between two groups of title bar controls, each on its own pill.
struct TitlebarDivider: View {
    var body: some View { Color.clear.frame(width: 1, height: 18) }
}

/// The title bar's buttons: a highlight under the pointer and while pressed, as the system's
/// title bar buttons have, so a click shows at once.
struct TitlebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .modifier(TitlebarHover(pressed: configuration.isPressed))
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// The hit area and highlight of a title bar control: a capsule at least `size`, the whole
/// of which takes the click (not only the glyph's pixels; see `TitlebarHost.Host`), lit under
/// the pointer and when pressed: on its glass, the control's icon grows a little under the pointer
/// and shrinks while pressed, as glass controls do (a lit capsule would be a pill inside the
/// pill), drawn at each size (`TitlebarSymbol`) so it stays sharp.
struct TitlebarHover: ViewModifier {
    /// The height of the band the controls are centred in: the title bar's, or in full screen,
    /// where there is none, room for a pill clear of the screen's edge.
    static func band(_ bar: CGFloat) -> CGFloat { max(bar, size.height + TitlebarStrip<EmptyView>.spacing) }

    /// The controls' scale (their hover area).
    static let scale: CGFloat = 1.1
    /// Every title bar control's size, in whole points so that it lands on the pixel grid.
    static let size = CGSize(width: (32 * scale).rounded(), height: (30 * scale).rounded())
    /// The size of every icon on the bar, a little taller than the traffic lights. Icons are
    /// drawn with the same optical area (`SymbolInk`), so a wide one is a little lower, a tall
    /// one a little narrower, and a heavy one a little smaller.
    static let glyph = CGSize(width: 16.5, height: 14.5)
    /// How much larger an outlined sheet (a document, a window, the sidebar) is drawn: a thin
    /// outline round an empty sheet reads smaller than a line drawing of the same size.
    static let outlineScale: CGFloat = 1.12
    /// Whether a symbol is an outlined sheet, by SF Symbols' names: one with a sheet (`doc`,
    /// `rectangle`, `sidebar`, `macwindow`, as in `arrow.down.doc`) and nothing filled.
    static func isOutlinedSheet(_ symbol: String) -> Bool {
        let parts = symbol.split(separator: ".")
        return parts.contains { ["doc", "rectangle", "sidebar", "macwindow"].contains($0) }
            && !parts.contains { $0.hasPrefix("fill") }
    }
    /// The bar's labels (the page).
    static let font = Font.system(size: 15.5)
    /// The status beside the title (`SyncBadge`), set as body text.
    static var statusFont: NSFont { .preferredFont(forTextStyle: .body) }
    /// Space either side of a control's text, as on a toolbar's text button.
    static let textInset: CGFloat = 14 * scale
    /// The room an icon has on either side in its control: the gap between a control's ink and
    /// the next thing on its pill.
    static var room: CGFloat { (size.width - glyph.width) / 2 }

    let pressed: Bool, minWidth: CGFloat
    init(pressed: Bool = false, minWidth: CGFloat = TitlebarHover.size.width) { (self.pressed, self.minWidth) = (pressed, minWidth) }
    @EnvironmentObject private var pointer: TitlebarPointer
    @Environment(\.isEnabled) private var isEnabled
    @State private var cell = CGRect.zero

    func body(content: Content) -> some View {
        let lit = isEnabled && pointer.location.map { cell.contains($0) } == true
        content
            .frame(minWidth: minWidth, minHeight: Self.size.height)
            .contentShape(Capsule())
            .environment(\.titlebarGrow, pressed ? 0.94 : lit ? 1.06 : 1)
            .background(GeometryReader { g in
                Color.clear.preference(key: TitlebarCells.self, value: [g.frame(in: .named(TitlebarCells.space))])
            })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TitlebarCells.space)) } action: { cell = $0 }
    }
}

/// An icon on the title bar: its symbol's ink, with the area of `TitlebarHover.glyph`. A symbol's
/// image carries padding that differs from symbol to symbol (room for text alignment), so sizing
/// images draws their shapes at different sizes and heights; the ink alone, at one area, draws
/// every icon the same size to the eye, centred. Under the pointer it is drawn a little larger,
/// pressed a little smaller (`titlebarGrow`): drawn at that size, never a scaled bitmap.
struct TitlebarSymbol: View {
    let name: String
    @Environment(\.titlebarGrow) private var grow

    /// Each side's scale from the common optical area: `TitlebarHover.outlineScale` for an
    /// outlined sheet, wherever it is on the bar.
    static func scale(_ name: String) -> CGFloat {
        TitlebarHover.isOutlinedSheet(name) ? TitlebarHover.outlineScale : 1
    }

    var body: some View {
        Image(nsImage: SymbolInk.image(name, scale: Self.scale(name) * grow)).renderingMode(.template)
    }
}

/// A symbol sized by its ink, at the optical area of `TitlebarHover.glyph` (each side times
/// `scale`), and centred on its ink to the eye (see `image`). How large a glyph reads goes with both the box its ink spans
/// and how much ink fills it: a tall document reads larger than a square magnifier of the same box
/// area. So a sparse icon is drawn larger: each side is √(glyph area / A) · (lineCoverage /
/// coverage)^¼, the optical area (box area A times √coverage) of a line drawing of
/// `TitlebarHover.glyph`'s box at `lineCoverage`. A dense one (a solid ▶) keeps the box area,
/// never smaller: on the bar, shrunk by its ink, it read smaller than the rest. The symbol is drawn once, large (`fine` times the text size), to measure its ink;
/// each icon is that drawing, cropped to the ink and resampled to the display's pixels, so what is
/// measured is what is shown, in the symbol's own proportions. (Drawing the symbol again at the
/// small size let the system fit it to whole pixels, a little flatter or narrower each time.) The
/// image is whole points with room around the ink, so it lands on the pixel grid and its
/// anti-aliased edges are never cut.
@MainActor enum SymbolInk {
    private static let fine: CGFloat = 8
    /// The share of its box a regular-weight line drawing inks (the bar's magnifiers, palette and
    /// » measure 0.26 to 0.34); a symbol at this coverage or more keeps the plain box area.
    private static let lineCoverage: CGFloat = 0.3
    /// The share of its box a solid shape inks: ▶ measures 0.58; the bar's outlined sheets, the
    /// densest line drawings, 0.32 to 0.48.
    private static let solidCoverage: CGFloat = 0.53
    private static var drawn: [String: (symbol: NSImage, ink: CGRect, centre: CGPoint, coverage: CGFloat)] = [:]
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String, scale larger: CGFloat = 1) -> NSImage {
        let key = "\(name)@\(larger)"
        if let i = cache[key] { return i }
        guard let (symbol, ink, centre, coverage) = inked(name) else { return NSImage(size: NSSize(width: 1, height: 1)) }
        // The ink's size in points, at one optical area for every symbol.
        let g = TitlebarHover.glyph
        let k = larger * (g.width * g.height / (ink.width * ink.height)).squareRoot()   // points per pixel of the large drawing
            * max(1, pow(lineCoverage / coverage, 0.25))
        let inked = CGSize(width: ink.width * k, height: ink.height * k)
        let margin: CGFloat = 1                          // room for the edges' anti-aliasing
        // The point drawn at the image's centre. A solid shape is seen by its mass: halfway from
        // its box centre to its centre of mass, so a ▶, heavy at its flat side, sits centred to
        // the eye. A line drawing is seen by its outline (its strokes' mass says little about its
        // shape), so it stays centred on its box, as does any symmetric symbol.
        let pull: CGFloat = coverage >= solidCoverage ? 0.5 : 0
        let optical = CGPoint(x: ink.midX + pull * (centre.x - ink.midX), y: ink.midY + pull * (centre.y - ink.midY))
        let shift = CGSize(width: abs(optical.x - ink.midX) * k, height: abs(optical.y - ink.midY) * k)
        let size = NSSize(width: (inked.width + 2 * (margin + shift.width)).rounded(.up),
                          height: (inked.height + 2 * (margin + shift.height)).rounded(.up))
        // The symbol's own outlines, drawn at the size they are shown (for whatever display, at
        // whatever scale), its optical centre at the image's: as sharp as the system's own
        // symbols. (A bitmap of the large drawing, resampled, smeared straight strokes across pixels.)
        let origin = CGPoint(x: size.width / 2 - optical.x * k, y: size.height / 2 - optical.y * k)
        let image = NSImage(size: size, flipped: true) { _ in
            symbol.draw(in: NSRect(x: origin.x, y: origin.y, width: symbol.size.width * k, height: symbol.size.height * k),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }

    /// The symbol at `fine` times its text size, its ink's bounds in its pixels when drawn so, the
    /// ink's centre of mass, and the share of those bounds its ink covers.
    private static func inked(_ name: String) -> (NSImage, CGRect, CGPoint, CGFloat)? {
        if let d = drawn[name] { return (d.symbol, d.ink, d.centre, d.coverage) }
        // The symbol itself drawn large (its image at the default size is whole points, a little
        // off its proportions), one pixel per point.
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: fine * NSFont.systemFontSize, weight: .regular)),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(symbol.size.width.rounded(.up)),
                                         pixelsHigh: Int(symbol.size.height.rounded(.up)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let data = rep.bitmapData else { return nil }
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current = context
        symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
        NSGraphicsContext.restoreGraphicsState()
        var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1, alpha = 0, sumX = 0, sumY = 0
        for y in 0..<rep.pixelsHigh {                    // rows from the top
            for x in 0..<rep.pixelsWide {
                let a = Int(data[y * rep.bytesPerRow + x * 4 + 3])
                guard a > 0 else { continue }
                alpha += a; sumX += a * x; sumY += a * y
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        // Top-left origin, as CGImage cropping counts.
        let ink = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        // Pixel centres, so a symmetric ink's centre of mass is its box's centre.
        let centre = CGPoint(x: CGFloat(sumX) / CGFloat(alpha) + 0.5, y: CGFloat(sumY) / CGFloat(alpha) + 0.5)
        let coverage = CGFloat(alpha) / 255 / (ink.width * ink.height)
        drawn[name] = (symbol, ink, centre, coverage)
        return (symbol, ink, centre, coverage)
    }
}

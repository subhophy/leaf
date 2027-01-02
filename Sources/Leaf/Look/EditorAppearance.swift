import AppKit
import CoreText
import SwiftUI

// MARK: - Themes

enum EditorThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "Match System"
        case .light:  return "Light"
        case .dark:   return "Dark"
        }
    }

    func isDark(for scheme: ColorScheme) -> Bool {
        switch self {
        case .light: return false
        case .dark: return true
        case .system: return scheme == .dark
        }
    }
}

/// Concrete colours, so the editor looks the same whatever the window chrome is doing.
struct EditorPalette: Equatable {
    let name: String
    let isDark: Bool
    let background, text, command, environment, math, brace, comment, heading, selection, cursor: NSColor
    /// Paper with a faint texture of fibres and grain (`PaperGrain`) behind the text.
    var grain = false

    static func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: a)
    }

    /// The faint colours (comments, braces) pulled `fraction` of the way toward the text colour,
    /// for Increase Contrast.
    func emphasized(_ fraction: CGFloat) -> EditorPalette {
        guard fraction > 0 else { return self }
        func mix(_ c: NSColor) -> NSColor { c.blended(withFraction: fraction, of: text) ?? c }
        return EditorPalette(name: "\(name)+\(fraction)", isDark: isDark, background: background, text: text,
                             command: command, environment: environment, math: math, brace: mix(brace),
                             comment: mix(comment), heading: heading, selection: selection, cursor: cursor, grain: grain)
    }
}

/// The colours that signal, in the theme's own key: red for errors and orange for warnings at the
/// lightness of its code colours but louder, and kept apart from their hues (see `signals`), green for text a tracked
/// change put in, the comment colour for notes and advice; and the theme's own command colour for what is chosen
/// (`accent`).
struct Signals: Equatable {
    let error, warning, added, note, accent: NSColor
    /// A highlighter's yellow, as strong as it goes over text: what a comment is on.
    let highlight: NSColor
    /// The system's, where no theme applies.
    static let system = Signals(error: .systemRed, warning: .systemOrange, added: .systemGreen, note: .secondaryLabelColor,
                                accent: .controlAccentColor, highlight: .systemYellow.withAlphaComponent(0.3))
}

extension EditorPalette {
    /// The most chroma (OKLCH) a signal colour takes: vivid, short of neon.
    static let signalChroma = 0.18

    /// The palette's signal colours, worked out once for each palette's colours: they are asked for
    /// several times each time a window draws itself again.
    var signals: Signals {
        let key = [command, environment, math, background, comment]
        return Self.signalsLock.withLock {
            if let made = Self.madeSignals[key] { return made }
            let made = makeSignals()
            Self.madeSignals[key] = made
            return made
        }
    }
    private static let signalsLock = NSLock()
    private static var madeSignals: [[NSColor]: Signals] = [:]

    private func makeSignals() -> Signals {
        let (L, C, h) = Contrast.oklch(command)
        func color(_ L: Double, _ C: Double, _ h: Double) -> NSColor {
            let v = Contrast.fromOKLCH(L, C, h)
            return NSColor(srgbRed: v.r, green: v.g, blue: v.b, alpha: 1)
        }
        // Signals must pop from the code: each takes the hue in its band farthest from the code
        // colours' and is as vivid as that hue gets (up to `signalChroma`) while it keeps the
        // contrast floor on the paper, nearest the code's lightness among equals. Warnings range
        // from orange to gold in dark, but stop at orange in light, where amber at the depth a
        // light paper needs turns brown.
        let code = [command, environment, math].map { Contrast.oklch($0).h }
        let paper = Contrast.luminance(background)
        func signal(_ band: ClosedRange<Int>) -> NSColor {
            let hue = Contrast.freeHue(apartFrom: code, in: band)
            let fits = stride(from: 0.30, through: 0.94, by: 0.01).map { l in (l, color(l, Self.signalChroma, hue)) }
                .filter { Contrast.ratio(Contrast.luminance($0.1), paper) >= Contrast.otherTarget }
            let best = fits.max { a, b in
                let (ca, cb) = ((Contrast.oklch(a.1).C * 1000).rounded(), (Contrast.oklch(b.1).C * 1000).rounded())
                return ca != cb ? ca < cb : abs(a.0 - L) > abs(b.0 - L)
            }
            return best?.1 ?? color(L, C, hue)
        }
        // The accent at the strength of the system's (iOS's tab bar blue: L .60, C .22), as vivid
        // as the hue allows; in dark a little lighter, as far as white ink on it keeps 3:1.
        let accent = isDark ? color(0.62, 0.20, h) : color(0.60, 0.22, h)
        return Signals(error: signal(15...35), warning: signal(isDark ? 45...90 : 45...52), added: signal(140...165), note: comment, accent: accent,
                       highlight: color(0.89, 0.17, 95 * .pi / 180).withAlphaComponent(isDark ? 0.14 : 0.42))
    }
}

extension EnvironmentValues {
    /// The window's signal colours, for issue and to-do symbols.
    var signals: Signals {
        get { self[SignalsKey.self] }
        set { self[SignalsKey.self] = newValue }
    }
}

private struct SignalsKey: EnvironmentKey { static let defaultValue = Signals.system }

extension EnvironmentValues {
    /// The signal colours on white paper (`Look.paperSignals`), for symbols over a page.
    var paperSignals: Signals {
        get { self[PaperSignalsKey.self] }
        set { self[PaperSignalsKey.self] = newValue }
    }
}

private struct PaperSignalsKey: EnvironmentKey { static let defaultValue = Signals.system }

extension View {
    /// The look's colours for everything in a window: its signal colours, on its own ground and
    /// on paper.
    func windowColors(of look: Look) -> some View {
        environment(\.signals, look.palette.signals).environment(\.paperSignals, look.paperSignals)
    }
}

extension EditorColors {
    /// The signal colours on white paper: the light theme's, in either look.
    var paperSignals: Signals { palette(dark: false).signals }
    /// The to-do pins' colour: they sit on white paper.
    var pin: NSColor { paperSignals.warning }
}

// MARK: - Background and the resolved look

/// How much of the desktop shows through the editor and PDF panes.
enum EditorBackground: String, CaseIterable, Identifiable {
    case opaque, frosted, light, clear
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// 0 … 1: how see-through the panes are; nil when opaque.
    var transparency: Double? {
        switch self {
        case .opaque: return nil
        case .frosted: return 0.2
        case .light: return 0.5
        case .clear: return 0.9
        }
    }

    /// The blurred backdrops (sRGB) the colours are tuned to stay legible over: none when opaque,
    /// the material over any desktop, black to white, when frosted (`Contrast.materialRange`).
    /// Light and Clear let so much through that no colours hold over every desktop, so there they
    /// are tuned for the material over a desktop in the theme's own tone (`Contrast.material`) and
    /// keep their design; how well they read then depends on what is behind the window, which is
    /// the user's to choose.
    func desktops(dark: Bool) -> [Contrast.RGB] {
        func grey(_ d: Double) -> Contrast.RGB { (d, d, d) }
        let range = Contrast.materialRange(dark: dark)
        switch self {
        case .opaque: return []
        case .frosted: return [grey(range.lowerBound), grey(range.upperBound)]
        case .light, .clear: return [grey(Contrast.material(dark: dark))]
        }
    }
}

/// Everything the window's look depends on, worked out in one place from the two settings and
/// the system: light or dark, Reduce Transparency, Increase Contrast. Every surface (editor,
/// PDF side, title bar band, window) draws from this, so no combination can disagree.
struct Look: Equatable {
    let palette: EditorPalette
    /// The signal colours on white paper (`EditorColors.paperSignals`).
    let paperSignals: Signals
    /// How see-through the panes are, 0 … 1; nil when they are opaque.
    let transparency: Double?
    /// What the window asks of the system's appearance; nil follows macOS.
    let colorScheme: ColorScheme?
    /// The background setting is overridden by Reduce Transparency or Increase Contrast.
    let overridden: Bool
    /// How much of the theme colour covers the blurred desktop in the panes (1 = opaque).
    let paneOpacity: Double
    /// The colour laid over the blurred desktop in the panes, at `paneOpacity`: the theme's
    /// background, strengthened so its tint survives the transparency (see `Contrast.veil`).
    let paneColor: NSColor

    var isClear: Bool { transparency != nil }

    /// Whether the panes are as white as a page (within 0.02 in OKLab; the tinted papers are 0.04
    /// or more from white), so nothing but its shade (`pageShade`) marks a page's edge.
    var panesLikePaper: Bool {
        let (L, C, _) = Contrast.oklch(paneColor)
        return hypot(1 - L, C) < 0.02
    }

    /// The shade round PDF pages: a shadow, which takes the panes' own tint, or on dark panes, where
    /// a shadow hardly shows and on black not at all, a glow in the theme's colour. Each about as
    /// faint as the other: 6 steps of lightness (CIE L*) from the pane at the page's edge.
    var pageShade: PageShades.Tone {
        palette.isDark ? .init(color: palette.command, strength: 0.08) : .init(color: .black, strength: 0.07)
    }

    /// `paneColor` for a pane whose paper texture lies over it: the two average the paper's colour,
    /// as on an opaque pane (see `PaperGrain.base`).
    var texturedPaneColor: NSColor {
        Contrast.veil(PaperGrain.base(ink: palette.text, paper: palette.background), alpha: paneOpacity, dark: palette.isDark)
    }

    init(theme: EditorThemeChoice, colors: EditorColors = .seaside, background: EditorBackground, scheme: ColorScheme,
         reduceTransparency: Bool, increaseContrast: Bool) {
        let base = colors.palette(dark: theme.isDark(for: scheme))
        paperSignals = colors.paperSignals
        overridden = background != .opaque && (reduceTransparency || increaseContrast)
        let shown: EditorBackground = overridden ? .opaque : background
        transparency = shown.transparency
        // Each colour placed for legibility on this background (see `Contrast`); with Increase
        // Contrast the faint colours are first pulled toward the text as well.
        paneOpacity = transparency.map { 1 - 0.75 * $0 } ?? 1
        paneColor = Contrast.veil(base.background, alpha: paneOpacity, dark: base.isDark)
        palette = Contrast.tuned(base.emphasized(increaseContrast ? 0.6 : 0), pane: paneColor, paneOpacity: paneOpacity,
                                 desktops: shown.desktops(dark: base.isDark), raised: increaseContrast)
        colorScheme = theme == .system ? nil : (base.isDark ? .dark : .light)
    }
}

/// The look settings: theme, colors, background, font and size, margins and editor aids, one set
/// for the whole app, which Settings (⌘,), the View menu and every window's palette menu all
/// change, so every window and menu always shows the same look. Only which panes a window shows
/// (`layout`) is each project's own, kept with its project for next time (except in scripted
/// runs, which keep it in memory); a project that never chose one opens in the view picked in
/// Settings, which edits `LookPrefs.defaults`.
final class LookPrefs: ObservableObject {
    static let defaults = LookPrefs()

    /// The project (`Projects.key`) whose view this is; nil for the defaults.
    var project: String? { didSet { if project != oldValue { publish() } } }

    /// Every project's own choices (its `perProject` settings), by project, in one saved dictionary.
    private static let saved = "projectLooks"
    private var unsaved: [String: [String: Any]] = [:]
    private let observers = Observers()
    private var shown: [String] = []

    init(project: String? = nil) {
        self.project = project
        shown = snapshot()
        // The look may change in Settings, in another window's menus or by a launch argument.
        observers.observe(UserDefaults.didChangeNotification) { [weak self] _ in
            guard let self, self.snapshot() != self.shown else { return }
            self.publish()
        }
    }

    var theme: EditorThemeChoice {
        get { choice(EditorDefaults.theme) ?? .system }
        set { set(newValue.rawValue, EditorDefaults.theme) }
    }
    var colors: EditorColors {
        get { choice(EditorDefaults.colors) ?? .seaside }
        set { set(newValue.rawValue, EditorDefaults.colors) }
    }
    var background: EditorBackground {
        get { choice(EditorDefaults.background) ?? .light }
        set { set(newValue.rawValue, EditorDefaults.background) }
    }
    var font: EditorFontChoice {
        get { choice(EditorDefaults.font) ?? .ibmPlexMono }
        set { set(newValue.rawValue, EditorDefaults.font) }
    }
    /// The text's weight, chosen for each font by itself. Until it is, it's the regular one: measured, that is where all
    /// of them are evenly dark (stems of 80 to 92 thousandths of the size; a medium's are 95 to 114).
    var fontWeight: EditorFontWeight {
        get { font.nearest(to: number(EditorDefaults.fontWeight(of: font)).flatMap(EditorFontWeight.init) ?? .regular) }
        set { set(newValue.rawValue, EditorDefaults.fontWeight(of: font)) }
    }
    /// The text size before any is chosen.
    static let standardFontSize: Double = 14
    var fontSize: Double {
        get { number(EditorDefaults.fontSize) ?? Self.standardFontSize }
        set { set(min(max(newValue, 10), 24), EditorDefaults.fontSize) }
    }
    /// How close the editor's text comes to its left and right edges, in points. Lines always
    /// wrap to the width left between the margins.
    var margin: Double {
        get { number(EditorDefaults.margin) ?? EditorMargin.regular.rawValue }
        set { set(newValue, EditorDefaults.margin) }
    }
    /// The editor aids that are on; each is its own setting, on unless turned off.
    var aids: EditorAids {
        get { EditorAids(EditorAids.items.filter { flag($0.key) ?? true }.map(\.aid)) }
        set {
            for item in EditorAids.items where newValue.contains(item.aid) != aids.contains(item.aid) {
                set(newValue.contains(item.aid), item.key)
            }
        }
    }
    /// What the window shows: editor and PDF side by side, one of them, or each in its own window.
    var layout: PaneLayout {
        get { choice(EditorDefaults.layout) ?? .split }
        set { set(newValue.rawValue, EditorDefaults.layout) }
    }
    /// Comments and tracked changes have their cards beside the text, not only once you click one.
    var reviewsBeside: Bool {
        get { flag(EditorDefaults.reviewsBeside) ?? false }
        set { set(newValue, EditorDefaults.reviewsBeside) }
    }

    /// One of a setting's choices, saved by its name.
    private func choice<T: RawRepresentable>(_ key: String) -> T? where T.RawValue == String {
        (value(key) as? String).flatMap(T.init(rawValue:))
    }

    /// A number, saved as one or passed as a launch argument (which arrives as text).
    private func number(_ key: String) -> Double? {
        let v = value(key)
        return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
    }

    /// A switch, saved as one or passed as a launch argument (YES / NO).
    private func flag(_ key: String) -> Bool? {
        let v = value(key)
        return (v as? NSNumber)?.boolValue ?? (v as? String).map { ["yes", "true", "1"].contains($0.lowercased()) }
    }

    /// The settings each project keeps for itself; every other one is the app's, shared by all windows.
    private static let perProject: Set<String> = [EditorDefaults.layout]

    private func value(_ key: String) -> Any? {
        if let p = project, Self.perProject.contains(key), let v = own(p)[key] { return v }
        return UserDefaults.standard.object(forKey: key)
    }

    private func own(_ p: String) -> [String: Any] {
        Projects.remembersLast ? (UserDefaults.standard.dictionary(forKey: Self.saved)?[p] as? [String: Any] ?? [:])
            : unsaved[p] ?? [:]
    }

    private func set(_ v: Any, _ key: String) {
        guard let p = project, Self.perProject.contains(key) else { UserDefaults.standard.set(v, forKey: key); return }
        if Projects.remembersLast {
            var all = UserDefaults.standard.dictionary(forKey: Self.saved) ?? [:]
            // Only what is still the project's own is kept: looks saved per window before the
            // look became one for the app are dropped.
            var mine = (all[p] as? [String: Any] ?? [:]).filter { Self.perProject.contains($0.key) }
            mine[key] = v
            all[p] = mine
            UserDefaults.standard.set(all, forKey: Self.saved)       // publishes, via the observer
        } else {
            unsaved[p, default: [:]][key] = v
        }
        publish()
    }

    private func snapshot() -> [String] {
        [theme.rawValue, colors.rawValue, background.rawValue, font.rawValue, String(fontWeight.rawValue), String(fontSize), String(margin), String(aids.rawValue), layout.rawValue, String(reviewsBeside)]
    }

    private func publish() {
        shown = snapshot()
        objectWillChange.send()
    }
}

/// The look settings and the system state they combine with, for any view that needs them: a
/// window's (`LookPrefs` of its project), or the defaults in Settings.
struct LookSettings: DynamicProperty {
    @ObservedObject var prefs: LookPrefs
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(prefs: LookPrefs = .defaults) { _prefs = ObservedObject(wrappedValue: prefs) }

    var look: Look {
        Look(theme: prefs.theme, colors: prefs.colors, background: prefs.background, scheme: scheme,
             reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased)
    }
    /// A colour scheme as designed, in the variant (light or dark) the theme shows now.
    func palette(of colors: EditorColors) -> EditorPalette { colors.palette(dark: prefs.theme.isDark(for: scheme)) }
    /// Why the background setting isn't in effect, if it isn't.
    var overrideNote: String? {
        guard look.overridden else { return nil }
        return reduceTransparency ? "Opaque while Reduce Transparency is on" : "Opaque while Increase Contrast is on"
    }
}

// MARK: - Fonts

/// Coding fonts offered in Settings. Plex, JetBrains Mono, Fira Code, Source Code Pro, Paper Mono
/// and Maple Mono ship inside Leaf.app (SIL Open Font License); SF Mono and Menlo come with macOS.
enum EditorFontChoice: String, CaseIterable, Identifiable {
    case sfMono, ibmPlexMono, jetBrainsMono, firaCode, sourceCodePro, paperMono, mapleMono, menlo
    var id: String { rawValue }

    var family: String {
        switch self {
        case .sfMono: return "SF Mono"
        case .ibmPlexMono: return "IBM Plex Mono"
        case .jetBrainsMono: return "JetBrains Mono"
        case .firaCode: return "Fira Code"
        case .sourceCodePro: return "Source Code Pro"
        case .paperMono: return "Paper Mono"
        case .mapleMono: return "Maple Mono"
        case .menlo: return "Menlo"
        }
    }

    /// `weight`: one the font has.
    func font(size: CGFloat, weight: EditorFontWeight = .regular) -> NSFont {
        if let d = faces[weight], let f = NSFont(descriptor: d, size: size) { return f }
        return .monospacedSystemFont(ofSize: size, weight: weight.system)
    }

    var isAvailable: Bool { !weights.isEmpty }

    /// The weights the font has, lightest first.
    private var weights: [EditorFontWeight] { self == .sfMono ? EditorFontWeight.allCases : faces.keys.sorted() }

    /// Those on offer for the text: bold is left to headings.
    var textWeights: [EditorFontWeight] { weights.filter { $0 < .bold } }

    func nearest(to weight: EditorFontWeight) -> EditorFontWeight {
        textWeights.min { abs($0.rawValue - weight.rawValue) < abs($1.rawValue - weight.rawValue) } ?? .regular
    }

    /// For headings in text set in `weight`: semibold beside regular, two steps heavier where the font goes that far.
    func emphasis(of weight: EditorFontWeight) -> EditorFontWeight {
        let least = max(EditorFontWeight.semibold.rawValue, weight.rawValue + 200)
        return weights.first { $0.rawValue >= least } ?? weights.last ?? weight
    }

    /// The font's upright faces by weight: Leaf's own, whatever versions of them this Mac has too. A variable
    /// font is set to each weight on its own axis: macOS lists only the instances its file names, and JetBrains
    /// Mono names no semibold.
    private var faces: [EditorFontWeight: NSFontDescriptor] {
        if let known = Self.known[self] { return known }
        let all = BundledFonts.faces[family] ?? NSFontDescriptor(fontAttributes: [.family: family]).matchingFontDescriptors(withMandatoryKeys: [.family])
        var out: [EditorFontWeight: NSFontDescriptor] = [:]
        for d in all where !d.symbolicTraits.contains(.italic) {
            guard let font = NSFont(descriptor: d, size: 12) else { continue }
            if let axis = Self.weightAxis(of: font) {
                for w in EditorFontWeight.allCases where axis.range.contains(w.rawValue) {
                    out[w] = d.addingAttributes([.variation: [axis.id: w.rawValue]])
                }
                break
            }
            if let w = Self.weight(of: font) { out[w] = d }
        }
        Self.known[self] = out
        return out
    }
    private static var known: [EditorFontChoice: [EditorFontWeight: NSFontDescriptor]] = [:]

    /// As the font's own OS/2 table gives it (usWeightClass).
    private static func weight(of font: NSFont) -> EditorFontWeight? {
        guard let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?, table.count > 5 else { return nil }
        return EditorFontWeight(rawValue: Double(Int(table[4]) << 8 | Int(table[5])))
    }

    private static func weightAxis(of font: NSFont) -> (id: Int, range: ClosedRange<Double>)? {
        guard let axes = CTFontCopyVariationAxes(font) as? [[CFString: Any]] else { return nil }
        for axis in axes {
            guard let id = axis[kCTFontVariationAxisIdentifierKey] as? Int, id == 0x7767_6874,      // "wght"
                  let low = axis[kCTFontVariationAxisMinimumValueKey] as? Double,
                  let high = axis[kCTFontVariationAxisMaximumValueKey] as? Double, low < high else { continue }
            return (id, low...high)
        }
        return nil
    }
}

/// The weights text is set in, on the scale fonts share (OpenType's). Thinner and heavier ones don't suit reading.
enum EditorFontWeight: Double, CaseIterable, Comparable, Identifiable {
    case light = 300, regular = 400, medium = 500, semibold = 600, bold = 700
    var id: Double { rawValue }
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .light: return "Light"
        case .regular: return "Regular"
        case .medium: return "Medium"
        case .semibold: return "Semibold"
        case .bold: return "Bold"
        }
    }

    /// The same weight on macOS's own scale.
    var system: NSFont.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

/// The .ttf files in Leaf.app/Contents/Resources/Fonts.
enum BundledFonts {
    /// The faces in those files, by family. Asked for first, they are registered too, for this process only.
    static let faces: [String: [NSFontDescriptor]] = {
        let folders = [
            Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
            // `swift run` from the package folder: no bundle, use the source tree.
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Fonts"),
        ].compactMap { $0 }
        let files = folders.lazy.compactMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }.first ?? []
        var faces: [String: [NSFontDescriptor]] = [:]
        for f in files where f.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
            for d in CTFontManagerCreateFontDescriptorsFromURL(f as CFURL) as? [NSFontDescriptor] ?? [] {
                if let family = d.object(forKey: .family) as? String { faces[family, default: []].append(d) }
            }
        }
        return faces
    }()
}

/// The editor's side margins on offer: how close text may come to the left and right edges.
enum EditorMargin: Double, CaseIterable, Identifiable {
    case narrow = 12, regular = 28, wide = 56, wider = 96
    var id: Double { rawValue }
    var label: String {
        switch self {
        case .narrow: return "Narrow"
        case .regular: return "Regular"
        case .wide: return "Wide"
        case .wider: return "Wider"
        }
    }
}

/// Aids in the editor, each turned on or off in Settings or the View menu. Only Autocomplete and
/// Inline Suggestions change the text, and only when you take what they offer; the structure aids
/// apply to LaTeX files.
struct EditorAids: OptionSet, Hashable {
    let rawValue: Int
    /// A number beside each line (one per line, however many rows it wraps to).
    static let lineNumbers = EditorAids(rawValue: 1 << 0)
    /// Room and a hairline above each \part, \chapter, \section and \subsection.
    static let sectionLines = EditorAids(rawValue: 1 << 1)
    /// A thin bar beside every environment, one column per level of nesting (the one around the
    /// caret stronger).
    static let environmentGuides = EditorAids(rawValue: 1 << 2)
    /// A soft box around the bracket, \left/\right or \begin/\end at the caret and its partner.
    static let matchingBrackets = EditorAids(rawValue: 1 << 3)
    /// A list of the project's names (commands, environments, labels, citations, packages, files)
    /// that opens as you type one.
    static let autocomplete = EditorAids(rawValue: 1 << 4)
    /// Ghost text after the caret that finishes the line as the project's LaTeX usually goes on; Tab takes it.
    static let inlineSuggestions = EditorAids(rawValue: 1 << 5)

    struct Item: Identifiable {
        let aid: EditorAids, label: String, key: String
        var id: String { key }
    }
    /// Each aid with its name and its stored setting (also a launch argument, e.g. -editorLineNumbers NO).
    static let items = [
        Item(aid: .lineNumbers, label: "Line Numbers", key: "editorLineNumbers"),
        Item(aid: .sectionLines, label: "Section Lines", key: "editorSectionLines"),
        Item(aid: .environmentGuides, label: "Environment Guides", key: "editorEnvironmentGuides"),
        Item(aid: .matchingBrackets, label: "Matching Brackets", key: "editorMatchingBrackets"),
        Item(aid: .autocomplete, label: "Autocomplete", key: "editorAutocomplete"),
        Item(aid: .inlineSuggestions, label: "Inline Suggestions", key: "editorInlineSuggestions"),
    ]
}

// MARK: - Stored settings

enum EditorDefaults {
    static let theme = "editorTheme"
    /// An `EditorColors` scheme: classic, paper, seaside, coral, picnic, fern, blossom or lavender.
    static let colors = "editorColors"
    static let font = "editorFont"
    /// An `EditorFontWeight`, 300 to 600, for each font: `editorFontWeight.mapleMono`.
    static func fontWeight(of font: EditorFontChoice) -> String { "editorFontWeight." + font.rawValue }
    static let fontSize = "editorFontSize"
    /// The editor's side margins, in points (see `EditorMargin`).
    static let margin = "editorMargin"
    /// An `EditorBackground`: opaque, frosted, light or clear.
    static let background = "editorBackground"
    /// A `PaneLayout`: split, editor, pdf or windows.
    static let layout = "editorLayout"
    static let reviewsBeside = "editorReviewsBeside"
}

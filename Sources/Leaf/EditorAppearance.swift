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
                             comment: mix(comment), heading: heading, selection: selection, cursor: cursor)
    }
}

// MARK: - Background and the resolved look

/// How much of the desktop shows through the editor and PDF panes.
enum EditorBackground: String, CaseIterable, Identifiable {
    case opaque, frosted, light, clear
    var id: String { rawValue }
    var label: String {
        switch self {
        case .opaque: return "Opaque"
        case .frosted: return "Frosted"
        case .light: return "Light"
        case .clear: return "Clear"
        }
    }
    /// 0 … 1: how see-through the panes are; nil when opaque.
    var transparency: Double? {
        switch self {
        case .opaque: return nil
        case .frosted: return 0.2
        case .light: return 0.5
        case .clear: return 0.9
        }
    }

    /// The blurred desktops (sRGB) the colours are tuned to stay legible over: none when opaque,
    /// any desktop (black and white) when frosted. Light and Clear let so much through that no
    /// colours hold over every desktop, so there they are tuned for a desktop in the theme's own
    /// tone (dark behind a dark theme, light behind a light one) and keep their design; how well
    /// they read then depends on what is behind the window, which is the user's to choose.
    func desktops(dark: Bool) -> [Contrast.RGB] {
        func grey(_ d: Double) -> Contrast.RGB { (d, d, d) }
        switch self {
        case .opaque: return []
        case .frosted: return [grey(0), grey(1)]
        case .light, .clear: return [grey(dark ? 0 : 1)]
        }
    }
}

/// Everything the window's look depends on, worked out in one place from the two settings and
/// the system: light or dark, Reduce Transparency, Increase Contrast. Every surface (editor,
/// PDF side, title bar band, window) draws from this, so no combination can disagree.
struct Look: Equatable {
    let palette: EditorPalette
    /// How see-through the panes are, 0 … 1; nil when they are opaque.
    let transparency: Double?
    /// What the window asks of the system's appearance; nil follows macOS.
    let colorScheme: ColorScheme?
    /// The background setting is overridden by Reduce Transparency or Increase Contrast.
    let overridden: Bool
    /// How much of the theme colour covers the blurred desktop in the panes (1 = opaque).
    let paneOpacity: Double

    var isClear: Bool { transparency != nil }

    /// The window server's blur of the desktop behind the window: stronger as more shows through,
    /// so text stays legible (24 … 64 pt).
    var blurRadius: Int { transparency.map { Int(24 + 40 * $0) } ?? 0 }

    init(theme: EditorThemeChoice, colors: EditorColors = .seaside, background: EditorBackground, scheme: ColorScheme,
         reduceTransparency: Bool, increaseContrast: Bool) {
        let base = colors.palette(dark: theme.isDark(for: scheme))
        overridden = background != .opaque && (reduceTransparency || increaseContrast)
        let shown: EditorBackground = overridden ? .opaque : background
        transparency = shown.transparency
        // Each colour placed for legibility on this background (see `Contrast`); with Increase
        // Contrast the faint colours are first pulled toward the text as well.
        paneOpacity = transparency.map { 1 - 0.75 * $0 } ?? 1
        palette = Contrast.tuned(base.emphasized(increaseContrast ? 0.6 : 0), paneOpacity: paneOpacity,
                                 desktops: shown.desktops(dark: base.isDark), raised: increaseContrast)
        colorScheme = theme == .system ? nil : (base.isDark ? .dark : .light)
    }
}

/// One window's look: theme, colors, background, font and size, and which panes it shows
/// (`layout`). Each project window has its own, so two projects can look different side by side;
/// a setting never changed in a window follows the defaults, which Settings (⌘,) edits through
/// `LookPrefs.defaults`. A window's own choices are kept with its project for next time (except
/// in scripted runs, which keep them in memory).
final class LookPrefs: ObservableObject {
    static let defaults = LookPrefs()

    /// The project (`Projects.key`) whose own look this is; nil for the defaults.
    var project: String? { didSet { if project != oldValue { publish() } } }

    /// Every project's own choices, by project, in one saved dictionary.
    private static let saved = "projectLooks"
    private var unsaved: [String: [String: Any]] = [:]
    private var token: NSObjectProtocol?
    private var shown: [String] = []

    init(project: String? = nil) {
        self.project = project
        shown = snapshot()
        // The defaults may change in Settings, in another window's menus or by a launch argument.
        token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                       object: nil, queue: .main) { [weak self] _ in
            guard let self, self.snapshot() != self.shown else { return }
            self.publish()
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }

    var theme: EditorThemeChoice {
        get { EditorThemeChoice(rawValue: value(EditorDefaults.theme) as? String ?? "") ?? .system }
        set { set(newValue.rawValue, EditorDefaults.theme) }
    }
    var colors: EditorColors {
        get { EditorColors(rawValue: value(EditorDefaults.colors) as? String ?? "") ?? .seaside }
        set { set(newValue.rawValue, EditorDefaults.colors) }
    }
    var background: EditorBackground {
        get { EditorBackground(rawValue: value(EditorDefaults.background) as? String ?? "") ?? .light }
        set { set(newValue.rawValue, EditorDefaults.background) }
    }
    var font: EditorFontChoice {
        get { EditorFontChoice(rawValue: value(EditorDefaults.font) as? String ?? "") ?? .ibmPlexMono }
        set { set(newValue.rawValue, EditorDefaults.font) }
    }
    var fontSize: Double {
        get { number(EditorDefaults.fontSize) ?? 14 }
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
        get { PaneLayout(rawValue: value(EditorDefaults.layout) as? String ?? "") ?? .split }
        set { set(newValue.rawValue, EditorDefaults.layout) }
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

    private func value(_ key: String) -> Any? {
        if let p = project, let v = own(p)[key] { return v }
        return UserDefaults.standard.object(forKey: key)
    }

    private func own(_ p: String) -> [String: Any] {
        Projects.remembersLast ? (UserDefaults.standard.dictionary(forKey: Self.saved)?[p] as? [String: Any] ?? [:])
            : unsaved[p] ?? [:]
    }

    private func set(_ v: Any, _ key: String) {
        guard let p = project else { UserDefaults.standard.set(v, forKey: key); return }
        if Projects.remembersLast {
            var all = UserDefaults.standard.dictionary(forKey: Self.saved) ?? [:]
            var mine = all[p] as? [String: Any] ?? [:]
            mine[key] = v
            all[p] = mine
            UserDefaults.standard.set(all, forKey: Self.saved)       // publishes, via the observer
        } else {
            unsaved[p, default: [:]][key] = v
        }
        publish()
    }

    private func snapshot() -> [String] {
        [theme.rawValue, colors.rawValue, background.rawValue, font.rawValue, String(fontSize), String(margin), String(aids.rawValue), layout.rawValue]
    }

    private func publish() {
        shown = snapshot()
        objectWillChange.send()
    }
}

/// The look settings and the system state they combine with, for any view that needs them: a
/// window's own (`LookPrefs` of its project), or the defaults in Settings.
struct LookSettings: DynamicProperty {
    @ObservedObject var prefs: LookPrefs
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(prefs: LookPrefs = .defaults) { _prefs = ObservedObject(wrappedValue: prefs) }

    var theme: Binding<EditorThemeChoice> {
        Binding(get: { prefs.theme }, set: { prefs.theme = $0 })
    }
    var colors: Binding<EditorColors> {
        Binding(get: { prefs.colors }, set: { prefs.colors = $0 })
    }
    var background: Binding<EditorBackground> {
        Binding(get: { prefs.background }, set: { prefs.background = $0 })
    }
    var font: Binding<EditorFontChoice> {
        Binding(get: { prefs.font }, set: { prefs.font = $0 })
    }
    var layout: Binding<PaneLayout> {
        Binding(get: { prefs.layout }, set: { prefs.layout = $0 })
    }
    var fontSize: Binding<Double> {
        Binding(get: { prefs.fontSize }, set: { prefs.fontSize = $0 })
    }
    var margin: Binding<Double> {
        Binding(get: { prefs.margin }, set: { prefs.margin = $0 })
    }
    var look: Look {
        Look(theme: prefs.theme, colors: prefs.colors, background: prefs.background, scheme: scheme,
             reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased)
    }
    /// Why the background setting isn't in effect, if it isn't.
    var overrideNote: String? {
        guard look.overridden else { return nil }
        return reduceTransparency ? "Opaque while Reduce Transparency is on" : "Opaque while Increase Contrast is on"
    }
}

// MARK: - Fonts

/// Coding fonts offered in Settings. Plex, JetBrains Mono, Fira Code and Source Code Pro ship
/// inside Leaf.app (SIL Open Font License); SF Mono and Menlo come with macOS.
enum EditorFontChoice: String, CaseIterable, Identifiable {
    case sfMono, ibmPlexMono, jetBrainsMono, firaCode, sourceCodePro, menlo
    var id: String { rawValue }

    var family: String {
        switch self {
        case .sfMono: return "SF Mono"
        case .ibmPlexMono: return "IBM Plex Mono"
        case .jetBrainsMono: return "JetBrains Mono"
        case .firaCode: return "Fira Code"
        case .sourceCodePro: return "Source Code Pro"
        case .menlo: return "Menlo"
        }
    }

    func font(size: CGFloat, bold: Bool = false) -> NSFont {
        if self == .sfMono {
            return .monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
        }
        // NSFontManager weights: 5 = regular, 8 = semibold (also picks named instances of variable fonts).
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: bold ? 8 : 5, size: size)
            ?? NSFont(name: family, size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }

    var isAvailable: Bool {
        self == .sfMono || NSFontManager.shared.availableMembers(ofFontFamily: family) != nil
    }
}

enum BundledFonts {
    /// Register the .ttf files in Leaf.app/Contents/Resources/Fonts for this process only.
    static func register() {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("Fonts"),
            // `swift run` from the package folder: no bundle, use the source tree.
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Fonts"),
        ].compactMap { $0 }
        for dir in candidates {
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            else { continue }
            for f in files where ["ttf", "otf"].contains(f.pathExtension.lowercased()) {
                CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil)
            }
            return
        }
    }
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

/// Display-only aids in the editor, each turned on or off in Settings, the View menu or a
/// window's own settings menu. None changes the text; the structure aids apply to LaTeX files.
struct EditorAids: OptionSet, Hashable {
    let rawValue: Int
    /// A number beside each line (one per line, however many rows it wraps to).
    static let lineNumbers = EditorAids(rawValue: 1 << 0)
    /// A little air after blank lines, so paragraphs stand apart.
    static let paragraphSpacing = EditorAids(rawValue: 1 << 1)
    /// Room and a hairline above each \part, \chapter, \section and \subsection.
    static let sectionLines = EditorAids(rawValue: 1 << 2)
    /// A thin bar beside every environment, one column per level of nesting (the one around the
    /// caret stronger).
    static let environmentGuides = EditorAids(rawValue: 1 << 3)

    struct Item: Identifiable {
        let aid: EditorAids, label: String, key: String
        var id: String { key }
    }
    /// Each aid with its name and its stored setting (also a launch argument, e.g. -editorLineNumbers NO).
    static let items = [
        Item(aid: .lineNumbers, label: "Line Numbers", key: "editorLineNumbers"),
        Item(aid: .paragraphSpacing, label: "Paragraph Spacing", key: "editorParagraphSpacing"),
        Item(aid: .sectionLines, label: "Section Lines", key: "editorSectionLines"),
        Item(aid: .environmentGuides, label: "Environment Guides", key: "editorEnvironmentGuides"),
    ]
}

// MARK: - Stored settings

enum EditorDefaults {
    static let theme = "editorTheme"
    /// An `EditorColors` scheme: seaside, coral, picnic, fern, blossom or sage.
    static let colors = "editorColors"
    static let font = "editorFont"
    static let fontSize = "editorFontSize"
    /// The editor's side margins, in points (see `EditorMargin`).
    static let margin = "editorMargin"
    /// An `EditorBackground`: opaque, frosted, light or clear.
    static let background = "editorBackground"
    /// A `PaneLayout`: split, editor, pdf or windows.
    static let layout = "editorLayout"

    /// Earlier builds kept an on/off switch and a 0…1 amount; fold them into `background` once.
    /// Only the saved settings are read and written, never values passed as launch arguments.
    static func migrate(_ d: UserDefaults = .standard) {
        let old = ["editorTranslucent", "editorTransparency"]
        guard let id = Bundle.main.bundleIdentifier, var saved = d.persistentDomain(forName: id),
              old.contains(where: { saved[$0] != nil }) else { return }
        if saved[background] == nil {
            let on = saved[old[0]] as? Bool ?? true
            let t = saved[old[1]] as? Double ?? 0.5
            let level: EditorBackground = !on ? .opaque : t < 0.35 ? .frosted : t < 0.7 ? .light : .clear
            saved[background] = level.rawValue
        }
        old.forEach { saved[$0] = nil }
        d.setPersistentDomain(saved, forName: id)
    }
}

/// Title bar with no backing of its own and no separator line or shadow under it, so the area
/// under the traffic lights is exactly the editor's background at every transparency.
/// (Every window's toolbar, which sets the bar's height, is `TitlebarToolbar`.)
struct TitlebarClear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarSeparatorStyle = .none        // no line or shadow under the toolbar
        }
    }
}

/// Dims the panes' content under the title bar, as macOS 26's soft scroll edge does: text and
/// pages scrolled up there stay faintly visible (about a fifth) but sit well back from the traffic
/// lights, toolbar buttons and title. Only the content is dimmed, so it recedes into the pane
/// background: darker in a dark theme, lighter in a light one, and see-through wherever the
/// background is. The title bar thus matches every theme and transparency with no band or edge of
/// its own. The dimming eases back to full strength over the bar's last few points, so the band
/// reads as the whole bar, with its controls in the middle, and nothing at rest below it is dimmed.
struct TitlebarFade: ViewModifier {
    /// How much of the content shows under the controls.
    static let underBar = 0.22
    /// The points at the bar's bottom over which the dimming eases off.
    static let ease: CGFloat = 4
    @State private var bar: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .black.opacity(Self.underBar), location: 0),
                                           .init(color: .black.opacity(Self.underBar),
                                                 location: bar > Self.ease ? 1 - Self.ease / bar : 0),
                                           .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: bar)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .background(TitlebarHeight(height: $bar))
    }
}

extension NSScrollView {
    /// Make room for the window's title bar: content still scrolls up under the bar, but at rest
    /// the top of the document sits just below it instead of snapping back under it. The top
    /// inset is exactly the part of `area` (the view this scroll view fills) that the bar covers,
    /// so it holds for any window size, full screen, page size or zoom; call it on every layout.
    /// A view resting at the top stays at the top. (AppKit's automatic insets don't apply here:
    /// the panes run under a see-through title bar.)
    func fitUnderTitlebar(_ area: NSView) {
        guard let w = area.window else { return }
        let covered = max(0, area.convert(area.bounds, to: nil).maxY - w.contentLayoutRect.maxY)
        guard automaticallyAdjustsContentInsets || abs(contentInsets.top - covered) > 0.5 else { return }
        let wasAtTop = isAtTop
        automaticallyAdjustsContentInsets = false
        var insets = contentInsets
        insets.top = covered
        contentInsets = insets
        if wasAtTop { scrollToTop() }
    }

    /// Resting at the top, to within a point on screen (the clip view's units are the document's,
    /// scaled by any zoom).
    var isAtTop: Bool {
        let pointsPerUnit = contentView.bounds.height > 0 ? contentView.frame.height / contentView.bounds.height : 1
        return abs(contentView.bounds.origin.y - topRest.y) * pointsPerUnit < 1
    }

    /// Where the clip view settles at the very top, after the elastic edge lets go.
    var topRest: NSPoint {
        var b = contentView.bounds
        b.origin.y = contentView.isFlipped ? -1e7 : 1e7
        return contentView.constrainBoundsRect(b).origin
    }

    func scrollToTop() {
        contentView.scroll(to: topRest)
        reflectScrolledClipView(contentView)
    }
}

/// Reports the height of the window's title bar (with its toolbar), and keeps it current as
/// the window resizes or enters and leaves full screen.
struct TitlebarHeight: NSViewRepresentable {
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) {
        v.report = { h in if abs(h - height) > 0.5 { height = h } }
        v.measure()
    }

    final class Probe: NSView {
        var report: ((CGFloat) -> Void)?
        private var tokens: [NSObjectProtocol] = []
        /// The bar also changes without the window resizing: when its toolbar changes.
        private var layoutRect: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            layoutRect = nil
            guard let w = window else { return }
            layoutRect = w.observe(\.contentLayoutRect) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.measure() }
            }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                tokens.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) {
                    [weak self] _ in self?.measure()
                })
            }
            measure()
        }

        func measure() {
            DispatchQueue.main.async { [weak self] in        // never change state during a view update
                guard let self, let w = self.window else { return }
                self.report?(max(0, w.frame.height - w.contentLayoutRect.height))
            }
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Blur of whatever lies behind a non-opaque window, at a chosen radius.
///
/// AppKit's materials have a fixed blur, and fading them to show more of the desktop also fades
/// the blur. The window server can blur the backdrop at any radius; AppKit exposes no call for
/// it, so this uses the window server's own function (as iTerm2 does), looked up at run time.
/// If it is missing, `available` is false and the editor falls back to a standard material.
enum WindowBlur {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetRadius = @convention(c) (Int32, Int, Int32) -> Int32
    private static let fns: (MainConnection, SetRadius)? = {
        guard let h = dlopen(nil, RTLD_NOW),
              let a = dlsym(h, "CGSMainConnectionID"),
              let b = dlsym(h, "CGSSetWindowBackgroundBlurRadius") else { return nil }
        return (unsafeBitCast(a, to: MainConnection.self), unsafeBitCast(b, to: SetRadius.self))
    }()
    static var available: Bool { fns != nil }
    static func set(_ w: NSWindow, radius: Int) {
        guard let (conn, set) = fns, w.windowNumber > 0 else { return }
        _ = set(conn(), w.windowNumber, Int32(radius))
    }
}

/// Makes the hosting window non-opaque while the look is see-through, so views that draw nothing
/// (or are partly transparent) show the desktop behind the window, blurred by the look's radius.
struct WindowClearBackground: NSViewRepresentable {
    var look: Look
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let clear = look.isClear, radius = WindowBlur.available ? look.blurRadius : 0
        DispatchQueue.main.async {                       // the window is attached after creation
            guard let w = v.window else { return }
            w.isOpaque = !clear
            w.backgroundColor = clear ? .clear : .windowBackgroundColor
            WindowBlur.set(w, radius: radius)
        }
    }
}

/// The one surface behind both panes: the theme's colour, part see-through over the blurred
/// desktop when the look is clear. Without the window server's blur, a standard material
/// stands in for it.
struct PaneBackground: View {
    var look: Look

    var body: some View {
        let colour = Color(nsColor: look.palette.background)
        if let t = look.transparency {
            if WindowBlur.available {
                colour.opacity(look.paneOpacity)
            } else {
                ZStack {
                    // Fading the material lets the plain desktop through; the theme colour grows as
                    // the frosting fades, so faint colours keep some contrast over a busy wallpaper.
                    MaterialBackground(dark: look.palette.isDark, opacity: 1 - 0.85 * t)
                    colour.opacity(0.08 + 0.3 * t)
                }
            }
        } else {
            colour
        }
    }
}

/// A standard macOS material (NSVisualEffectView) for the content layer. Apple's guidelines keep
/// Liquid Glass for controls and navigation; content such as the editor uses these instead.
struct MaterialBackground: NSViewRepresentable {
    // .sidebar is the most see-through of the standard materials; .underWindowBackground,
    // tried first, renders nearly opaque grey on macOS 26.
    var material: NSVisualEffectView.Material = .sidebar
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    var dark: Bool
    /// Below 1, the unblurred desktop shows through the material (needs a non-opaque window).
    var opacity: CGFloat = 1

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active                // the same in background windows as in the key window
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // match the theme's text colours
        v.alphaValue = opacity
    }
}

extension View {
    /// No toolbar backing (macOS 15+): content shows through, and on macOS 26 the toolbar's
    /// controls float on Liquid Glass over it with the system's scroll edge effect. In full
    /// screen the toolbar strip, which macOS draws solid, slides in only on hover.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                .windowToolbarFullScreenVisibility(.onHover)
        } else {
            self
        }
    }

    /// No scroll edge effect under the toolbar (macOS 26+), for a view that never scrolls: the
    /// system otherwise draws the effect's lighter band whenever the pointer is over the toolbar.
    @ViewBuilder func withoutTopScrollEdge() -> some View {
        if #available(macOS 26.0, *) { self.scrollEdgeEffectHidden(true, for: .top) } else { self }
    }

    /// Liquid Glass on macOS 26 and later, else the regular material, for floating controls.
    @ViewBuilder func floatingGlass<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}

/// Settings window (⌘,), in the standard tabs: the look every window starts with. A window's own
/// settings menu (in its title bar) changes that window only; what it never changed follows these.
struct SettingsView: View {
    private var settings = LookSettings()
    @AppStorage(EditorDefaults.font) private var font = EditorFontChoice.ibmPlexMono.rawValue
    @AppStorage(EditorDefaults.fontSize) private var fontSize = 14.0
    @AppStorage(OverleafProjectsView.folderKey) private var overleafFolder = OverleafProjectsView.defaultFolder

    var body: some View {
        TabView {
            tab("General", "gearshape") {
                Picker("View", selection: settings.layout) {
                    ForEach(PaneLayout.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Overleaf projects") {
                    HStack {
                        Text((overleafFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change…") { OverleafProjectsView.chooseFolder().map { overleafFolder = $0 } }
                    }
                }
            }
            tab("Appearance", "paintpalette") {
                ThemePicker(settings: settings)
                ColorsPicker(settings: settings)
                BackgroundPicker(settings: settings, explained: true)
                Picker("Font", selection: $font) {
                    ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { f in
                        Text(f.family).font(Font(f.font(size: 13) as CTFont)).tag(f.rawValue)
                    }
                }
                HStack {
                    Slider(value: $fontSize, in: 10...24, step: 1) { Text("Size") }
                    Text("\(Int(fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                preview
            }
            tab("Editor", "text.alignleft") {
                MarginPicker(settings: settings)
                Section {
                    AidToggles(prefs: settings.prefs)
                } footer: {
                    Text("Display only: none of these changes the file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 460)
        .background(SettingsWindowStyle())
    }

    /// The window as the system's own settings windows have it (Safari's, Mail's): a preferences
    /// toolbar, whose tabs light up one at a time, rather than the unified style, which puts the
    /// tabs on one glass background that lights up whole under the pointer. It opens with nothing
    /// focused, so no tab carries a focus ring: with keyboard navigation on, AppKit otherwise
    /// focuses the first tab, and its accent-coloured ring stays on it whichever tab is shown.
    /// Tab and the arrow keys still move focus.
    private struct SettingsWindowStyle: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { Hook() }
        func updateNSView(_ v: NSView, context: Context) {}
        final class Hook: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                DispatchQueue.main.async { [weak self] in
                    guard let w = self?.window else { return }
                    w.toolbarStyle = .preference
                    // Unbordered, a tab lights up only when chosen, not under the pointer.
                    w.toolbar?.items.forEach { $0.isBordered = false }
                    w.makeFirstResponder(nil)
                }
            }
        }
    }

    /// One tab: a grouped form, with the note on how windows follow these settings.
    private func tab<C: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> C) -> some View {
        Form {
            content()
            Text("Every window uses these unless you change a setting in the window itself (the sliders button in its title bar); then that window keeps its own.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .withoutTopScrollEdge()
        .fixedSize(horizontal: false, vertical: true)
        .tabItem { Label(title, systemImage: symbol) }
    }

    private var preview: some View {
        let choice = EditorFontChoice(rawValue: font) ?? .ibmPlexMono
        let palette = settings.look.palette
        return Text(#"\begin{equation} \hat H\,\psi = E\,\psi \end{equation} % preview"#)
            .font(Font(choice.font(size: fontSize) as CTFont))
            .foregroundStyle(Color(nsColor: palette.text))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: palette.background), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The look's controls, the same in Settings, the title bar's menu and the View menu. Each is a
/// view that observes the prefs it shows itself, so its value (a menu item's tick) is current
/// wherever the setting was last changed, in whichever menu or window. Only Settings explains
/// why a background isn't in effect; the menus stay plain lists.
struct ThemePicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Theme", selection: settings.theme) {
            ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0) }
        }
    }
}

struct ColorsPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Colors", selection: settings.colors) {
            ForEach(EditorColors.allCases) { Text($0.label).tag($0) }
        }
    }
}

struct BackgroundPicker: View {
    var settings: LookSettings
    var explained = false
    var body: some View {
        Picker("Background", selection: settings.background) {
            ForEach(EditorBackground.allCases) { Text($0.label).tag($0) }
        }
        .disabled(settings.look.overridden)
        if explained, let note = settings.overrideNote {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The fonts installed, each named by its family.
struct FontPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Font", selection: settings.font) {
            ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { Text($0.family).tag($0) }
        }
    }
}

struct MarginPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Margins", selection: settings.margin) {
            ForEach(EditorMargin.allCases) { Text($0.label).tag($0.rawValue) }
        }
    }
}

/// A switch for each editor aid.
struct AidToggles: View {
    @ObservedObject var prefs: LookPrefs
    var body: some View {
        ForEach(EditorAids.items) { item in
            Toggle(item.label, isOn: Binding(get: { prefs.aids.contains(item.aid) }, set: { on in
                if on { prefs.aids.insert(item.aid) } else { prefs.aids.remove(item.aid) }
            }))
        }
    }
}

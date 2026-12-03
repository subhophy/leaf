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
        case .light:  return "Light (Paper)"
        case .dark:   return "Dark (Graphite)"
        }
    }

    func palette(for scheme: ColorScheme) -> EditorPalette {
        switch self {
        case .light: return .paper
        case .dark: return .graphite
        case .system: return scheme == .dark ? .graphite : .paper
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

    static let paper = EditorPalette(
        name: "paper", isDark: false,
        background: hex(0xFBFAF7), text: hex(0x2B2B2B), command: hex(0x3E5BA9),
        environment: hex(0x1F7A6D), math: hex(0xB0571E), brace: hex(0x8C8C8C),
        comment: hex(0xA3A3A3), heading: hex(0x111111),
        selection: hex(0xB9D3F5), cursor: hex(0x2B2B2B))

    static let graphite = EditorPalette(
        name: "graphite", isDark: true,
        background: hex(0x1E1F22), text: hex(0xD7D7D2), command: hex(0x8FA8F0),
        environment: hex(0x6CC7B5), math: hex(0xE5A46A), brace: hex(0x7C7F86),
        comment: hex(0x6B6F76), heading: hex(0xF2F2EE),
        selection: hex(0x34445E), cursor: hex(0xE8E8E3))

    /// Over a see-through background the faint colours (comments, braces) lose contrast:
    /// pull them 40% of the way toward the text colour.
    func forGlass() -> EditorPalette {
        func mix(_ c: NSColor) -> NSColor { c.blended(withFraction: 0.4, of: text) ?? c }
        return EditorPalette(name: name + "-glass", isDark: isDark, background: background, text: text,
                             command: command, environment: environment, math: math, brace: mix(brace),
                             comment: mix(comment), heading: heading, selection: selection, cursor: cursor)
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

// MARK: - Stored settings

enum EditorDefaults {
    static let theme = "editorTheme"
    static let font = "editorFont"
    static let fontSize = "editorFontSize"
    /// Editor background: the theme's colour over a standard macOS material (true) or opaque.
    static let translucent = "editorTranslucent"
    /// 0 = frosted material only … 1 = almost clear: how much of the desktop shows unblurred.
    static let transparency = "editorTransparency"
}

/// Title bar with no backing of its own and no system scroll-edge treatment, so the area under
/// the traffic lights is exactly the editor's background at every transparency.
struct TitlebarClear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
        }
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

/// Makes the hosting window non-opaque while `clear` is on, so views that draw nothing (or are
/// partly transparent) show the desktop behind the window, blurred by `blur` points.
struct WindowClearBackground: NSViewRepresentable {
    var clear: Bool
    var blur: Int = 0
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async {                       // the window is attached after creation
            guard let w = v.window else { return }
            w.isOpaque = !clear
            w.backgroundColor = clear ? .clear : .windowBackgroundColor
            WindowBlur.set(w, radius: clear ? blur : 0)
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
        v.state = .followsWindowActiveState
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
    /// controls float on Liquid Glass over it with the system's scroll edge effect.
    @ViewBuilder func transparentToolbar() -> some View {
        if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self
        }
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

/// Settings window (⌘,).
struct SettingsView: View {
    @AppStorage(EditorDefaults.theme) private var theme = EditorThemeChoice.system.rawValue
    @AppStorage(EditorDefaults.font) private var font = EditorFontChoice.ibmPlexMono.rawValue
    @AppStorage(EditorDefaults.fontSize) private var fontSize = 14.0
    @AppStorage(EditorDefaults.translucent) private var translucent = true
    @AppStorage(EditorDefaults.transparency) private var transparency = 0.5
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Form {
            Toggle("Translucent background", isOn: $translucent)
            Slider(value: $transparency, in: 0...1) { Text("Transparency") }
                .disabled(!translucent)
            Picker("Theme", selection: $theme) {
                ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0.rawValue) }
            }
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
        .formStyle(.grouped)
        .frame(width: 460)
    }

    private var preview: some View {
        let choice = EditorFontChoice(rawValue: font) ?? .ibmPlexMono
        let palette = (EditorThemeChoice(rawValue: theme) ?? .system).palette(for: scheme)
        return Text(#"\begin{equation} \hat H\,\psi = E\,\psi \end{equation} % preview"#)
            .font(Font(choice.font(size: fontSize) as CTFont))
            .foregroundStyle(Color(nsColor: palette.text))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: palette.background), in: RoundedRectangle(cornerRadius: 6))
    }
}

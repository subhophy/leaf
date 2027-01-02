import AppKit
import CoreText
import SwiftUI

/// Settings window (⌘,), in the standard tabs: Leaf's look, the same one that the View menu and
/// every window's palette menu change (see `LookPrefs`), and the view a project first opens in.
struct SettingsView: View {
    private var settings = LookSettings()
    @AppStorage(OverleafProjectsView.folderKey) private var overleafFolder = OverleafProjectsView.defaultFolder

    var body: some View {
        TabView {
            tab("General", "gearshape") {
                Section {
                    Picker("View", selection: settings.$prefs.layout) {
                        ForEach(PaneLayout.allCases) { Text($0.label).tag($0) }
                    }
                } footer: {
                    Text("A project opens in this view until you choose another in its window, which it then keeps.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Overleaf projects") {
                    HStack {
                        Text((overleafFolder as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change…") { OverleafProjectsView.chooseFolder().map { overleafFolder = $0 } }
                    }
                }
                DefaultAppRow()
            }
            tab("Appearance", "paintpalette") {
                ThemePicker(settings: settings)
                ColorTiles(settings: settings)
                BackgroundPicker(settings: settings, explained: true)
                FontPicker(settings: settings)
                FontWeightPicker(settings: settings)
                HStack {
                    Slider(value: settings.$prefs.fontSize, in: 10...24, step: 1) { Text("Size") }
                    Text("\(Int(settings.prefs.fontSize)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                preview
            }
            tab("Editor", "text.alignleft") {
                MarginPicker(settings: settings)
                Section {
                    AidToggles(prefs: settings.prefs)
                } footer: {
                    Text("None of these changes the file, except when you take a suggestion.")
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
    /// Tab and the arrow keys still move focus. A taller tab grows down from the title bar, so the
    /// window moves up when it would reach below the screen.
    private struct SettingsWindowStyle: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { Hook() }
        func updateNSView(_ v: NSView, context: Context) {}
        final class Hook: NSView {
            private let observers = Observers()
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                observers.removeAll()
                observers.observe(NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                    guard let w = self?.window, let room = w.screen?.visibleFrame, w.frame.minY < room.minY else { return }
                    w.setFrameOrigin(NSPoint(x: w.frame.minX, y: min(room.minY, room.maxY - w.frame.height)))
                }
                DispatchQueue.main.async { [weak self] in
                    guard let w = self?.window else { return }
                    w.toolbarStyle = .preference
                    // One shade from top to bottom: macOS 26 otherwise lays a lighter backing
                    // under the tabs whenever the pointer is over them.
                    w.titlebarAppearsTransparent = true
                    w.titlebarSeparatorStyle = .none
                    w.makeFirstResponder(nil)
                }
            }
        }
    }

    /// One tab: a grouped form.
    private func tab<C: View>(_ title: String, _ symbol: String, @ViewBuilder _ content: () -> C) -> some View {
        Form { content() }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .tabItem { Label(title, systemImage: symbol) }
    }

    /// A little of everything the colours tell apart: a heading, commands, an environment,
    /// braces, maths and a comment.
    private static let sample = #"""
        \section{Spectrum}
        \begin{equation} \hat H\,\psi = E\,\psi \end{equation}
        % the energy levels
        """#

    private var preview: some View {
        let palette = settings.look.palette
        let theme = SyntaxHighlighter.Theme(font: settings.prefs.font, weight: settings.prefs.fontWeight, size: settings.prefs.fontSize) { palette[keyPath: $0] }
        return Text(SyntaxHighlighter.painted(Self.sample, theme: theme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: palette.background), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// The look's controls, the same in Settings (which shows the colours larger), the title bar's menu
/// and the View menu. Each is a view that observes the prefs it shows itself, so its value (a menu
/// item's tick) is current wherever the setting was last changed, in whichever menu or window. Only
/// Settings explains why a background isn't in effect.
struct ThemePicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Theme", selection: settings.$prefs.theme) {
            ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0) }
        }
    }
}

/// The colour schemes in a menu, each a band in its own colours (`ColorBand`). Settings has the
/// room to show them larger (`ColorTiles`).
struct ColorsPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Colors", selection: settings.$prefs.colors) {
            ForEach(EditorColors.allCases) { colors in
                Label { Text(colors.label) } icon: { Image(nsImage: ColorSwatch(settings.palette(of: colors))) }
                    .tag(colors)
            }
        }
    }
}

struct BackgroundPicker: View {
    var settings: LookSettings
    var explained = false
    var body: some View {
        Picker("Background", selection: settings.$prefs.background) {
            ForEach(EditorBackground.allCases) { Text($0.label).tag($0) }
        }
        .disabled(settings.look.overridden)
        if explained, let note = settings.overrideNote {
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The fonts there are, each named in itself.
struct FontPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Font", selection: settings.$prefs.font) {
            ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) {
                Text($0.family).font(Font($0.font(size: 13) as CTFont)).tag($0)
            }
        }
    }
}

/// The weights the chosen font has for text, each named in itself.
struct FontWeightPicker: View {
    var settings: LookSettings
    var body: some View {
        let font = settings.prefs.font
        Picker("Weight", selection: settings.$prefs.fontWeight) {
            ForEach(font.textWeights) {
                Text($0.label).font(Font(font.font(size: 13, weight: $0) as CTFont)).tag($0)
            }
        }
        .disabled(font.textWeights.count < 2)
    }
}

struct MarginPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Margins", selection: settings.$prefs.margin) {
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
        Toggle("Comments Beside Text", isOn: $prefs.reviewsBeside)
    }
}

import AppKit
import CoreText
import SwiftUI

/// Settings window (⌘,), in the standard tabs: the look every window starts with. A window's own
/// settings menu (in its title bar) changes that window only; what it never changed follows these.
struct SettingsView: View {
    private var settings = LookSettings()
    @AppStorage(OverleafProjectsView.folderKey) private var overleafFolder = OverleafProjectsView.defaultFolder

    var body: some View {
        TabView {
            tab("General", "gearshape") {
                Picker("View", selection: settings.$prefs.layout) {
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
                Picker("Font", selection: settings.$prefs.font) {
                    ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { f in
                        Text(f.family).font(Font(f.font(size: 13) as CTFont)).tag(f)
                    }
                }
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
                    Text("Display only: none of these changes the file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            tab("Issues", "exclamationmark.bubble", perWindow: false) { IssueHelperSettings() }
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
                    // One shade from top to bottom: macOS 26 otherwise lays a lighter backing
                    // under the tabs whenever the pointer is over them.
                    w.titlebarAppearsTransparent = true
                    w.titlebarSeparatorStyle = .none
                    w.makeFirstResponder(nil)
                }
            }
        }
    }

    /// One tab: a grouped form, with the note on how windows follow these settings where they do.
    private func tab<C: View>(_ title: String, _ symbol: String, perWindow: Bool = true,
                              @ViewBuilder _ content: () -> C) -> some View {
        Form {
            content()
            if perWindow {
                Text("Every window uses these unless you change a setting in the window itself (the sliders button in its title bar); then that window keeps its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .tabItem { Label(title, systemImage: symbol) }
    }

    private var preview: some View {
        let palette = settings.look.palette
        return Text(#"\begin{equation} \hat H\,\psi = E\,\psi \end{equation} % preview"#)
            .font(Font(settings.prefs.font.font(size: settings.prefs.fontSize) as CTFont))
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
        Picker("Theme", selection: settings.$prefs.theme) {
            ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0) }
        }
    }
}

struct ColorsPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Colors", selection: settings.$prefs.colors) {
            ForEach(EditorColors.allCases) { Text($0.label).tag($0) }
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

/// The fonts installed, each named by its family.
struct FontPicker: View {
    var settings: LookSettings
    var body: some View {
        Picker("Font", selection: settings.$prefs.font) {
            ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { Text($0.family).tag($0) }
        }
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
    }
}

/// Who explains compile issues, with the API key and model of a cloud one. The key goes to the
/// Keychain as it is typed, never to a file.
struct IssueHelperSettings: View {
    @AppStorage(IssueHelper.key) private var helper: IssueHelper = .appleIntelligence
    @State private var apiKey = ""
    @State private var model = ""

    var body: some View {
        Section {
            Picker("Explain issues with", selection: $helper) {
                ForEach(IssueHelper.allCases) { Text($0.label).tag($0) }
            }
            if let company = helper.company {
                SecureField("\(company) API key", text: $apiKey)
                    .onChange(of: apiKey) { _, key in
                        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        if key != helper.apiKey ?? "" { Keychain.save(key, account: helper.keyAccount) }
                    }
                TextField("Model", text: $model, prompt: Text(helper.defaultModel))
                    .onChange(of: model) { _, m in UserDefaults.standard.set(m, forKey: helper.modelKey) }
            }
        } footer: {
            Text(helper.company.map { "Leaf sends \($0) the issue's message, TeX's help and the nine lines around it, "
                    + "with your own API key, when you open an issue. Nothing else leaves this Mac." }
                 ?? "Everything stays on this Mac. Without Apple Intelligence, an issue shows TeX's own help.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: helper) {
            apiKey = helper.apiKey ?? ""
            model = UserDefaults.standard.string(forKey: helper.modelKey) ?? ""
        }
    }
}

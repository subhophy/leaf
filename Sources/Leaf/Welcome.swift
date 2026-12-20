import AppKit
import SwiftUI

/// The window with no project yet: Leaf's icon on green frosted glass, ways to start, and the
/// recent projects. Connecting to Overleaf is separate from opening anything. Once Leaf is
/// connected, each recent project can be kept in sync with Overleaf or kept on this Mac only.
struct WelcomeView: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject private var recent = RecentProjects.shared
    @ObservedObject private var account = OverleafAccount.shared
    @Environment(\.colorScheme) private var scheme

    /// The area under the title bar.
    static let size = CGSize(width: 860, height: 520)

    /// Fern, the green scheme, lends the glass its tint and the accent its ink.
    private var fern: EditorPalette { EditorColors.fern.palette(dark: scheme == .dark) }

    var body: some View {
        HStack(spacing: 0) {
            start.frame(width: 340)
            recents
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            ZStack {
                MaterialBackground(dark: scheme == .dark)
                Color(nsColor: fern.background).opacity(0.62)
            }
            .ignoresSafeArea()
        }
        .tint(Color(nsColor: fern.cursor))
        .focusEffectDisabled()                          // no ring in the system accent on the first button
        .navigationTitle("")
        .background(TitlebarClear())
    }

    private var start: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
                .padding(.top, 14)
            Text("Leaf").font(.system(size: 34, weight: .light)).padding(.top, 10)
            Text("Works offline · syncs with Overleaf").foregroundStyle(.secondary)
            VStack(spacing: 8) {
                action("New Project…", "plus", "⌘N", prominent: true) { ProjectStore.newProject(from: store) }
                action("New File…", "doc.badge.plus", "⌥⌘N") { store.newFile() }
                action("Open Project…", "folder", "⌘O") { store.chooseFolder() }
                if account.connected {
                    action("Open from Overleaf…", "icloud.and.arrow.down", "⇧⌘O") { store.showOverleafPicker = true }
                }
            }
            .padding(.top, 30)
            Spacer()
            OverleafAccountButton().padding(.bottom, 22)
        }
        .padding(.horizontal, 30)
    }

    /// The menu bar has the same commands with the same keys; these only show them.
    private func action(_ title: String, _ symbol: String, _ keys: String, prominent: Bool = false,
                        _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20, height: 16)    // one width and height for every symbol
                Text(title)
                Spacer()
                Text(keys).opacity(0.6)                                  // the title's own ink, fainter
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .modifier(Prominent(on: prominent))
    }

    private struct Prominent: ViewModifier {
        var on: Bool
        func body(content: Content) -> some View {
            if on { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12)
            if recent.urls.isEmpty {
                Text("Projects you open appear here.")
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(recent.urls, id: \.self) { url in
                            RecentRow(url: url, connected: account.connected, store: store)
                        }
                    }
                }
            }
        }
        .padding(EdgeInsets(top: 14, leading: 8, bottom: 22, trailing: 22))
    }
}

/// One recent project: click to open; its Overleaf state at the end, a menu once connected.
private struct RecentRow: View {
    let url: URL
    let connected: Bool
    /// The welcome window's store, which takes the project when it opens.
    let store: ProjectStore
    @State private var onOverleaf: Bool
    @State private var hovered = false

    init(url: URL, connected: Bool, store: ProjectStore) {
        self.url = url
        self.connected = connected
        self.store = store
        _onOverleaf = State(initialValue: Projects.isOnOverleaf(url))
    }

    private func open() { Projects.open(url, from: store) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text").font(.system(size: 22, weight: .light)).foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).fontWeight(.medium)
                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            place
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(.tint.opacity(hovered ? 0.14 : 0)))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture { open() }
        .contextMenu {
            Button("Open") { open() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            Button("Remove from Recents") { RecentProjects.shared.remove(url) }
        }
    }

    private func label(_ synced: Bool) -> some View {
        Label(synced ? "On Overleaf" : "On this Mac", systemImage: synced ? "checkmark.icloud" : "laptopcomputer")
            .font(.caption)
            .foregroundStyle(synced ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
    }

    /// The project's place; a menu to change it once Leaf is connected (one control either way,
    /// so the label looks the same).
    private var place: some View {
        Menu {
            Picker("", selection: Binding(get: { onOverleaf }, set: { on in
                if Projects.setOnOverleaf(on, url, from: store) { onOverleaf = on }
            })) {
                Text("Keep in Sync with Overleaf").tag(true)
                Text("Only on This Mac").tag(false)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            label(onOverleaf)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(connected ? .visible : .hidden)
        .disabled(!connected)
        .controlSize(.small)
        .fixedSize()
        .help(connected ? "Turning sync off never deletes anything on Overleaf." : "Connect to Overleaf to change this.")
    }
}

/// Whether Leaf is signed in to Overleaf: one account for the whole app, kept apart from any
/// project. Signing out leaves every project's link in place; they sync again after signing in.
/// The answer is kept in the settings too, so showing it never reads the Keychain (which can ask
/// for your password); the Keychain is asked only once, when nothing is kept yet.
@MainActor
final class OverleafAccount: ObservableObject {
    static let shared = OverleafAccount()
    private static let key = "overleafConnected"
    @Published private(set) var connected: Bool { didSet { UserDefaults.standard.set(connected, forKey: Self.key) } }

    private init() {
        connected = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? Self.hasSession
        UserDefaults.standard.set(connected, forKey: Self.key)
    }

    private static var hasSession: Bool { !(Keychain.load(account: ProjectConfig.cookieAccount) ?? "").isEmpty }

    /// After a sign-in, or a session pasted in Sync Settings.
    func refresh() {
        connected = Self.hasSession
        sessionChanged()
    }

    func disconnect() {
        Keychain.delete(account: ProjectConfig.cookieAccount)
        BrowserLogin.forget()
        connected = false
        sessionChanged()
    }

    /// Open Overleaf projects take up the new session (or stop syncing without one) at once.
    private func sessionChanged() {
        for store in Projects.stores where store.config.kind == .overleaf { store.sync.reconfigure() }
    }
}

/// "Connect to Overleaf…" with the sign-in choices, or the connected state with Disconnect.
struct OverleafAccountButton: View {
    @ObservedObject private var account = OverleafAccount.shared
    @State private var signingIn = false

    var body: some View {
        if account.connected {
            Menu {
                Button("Disconnect") { account.disconnect() }
            } label: {
                Label("Overleaf connected", systemImage: "checkmark.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Your projects stay linked to Overleaf when you disconnect, and sync again once you reconnect.")
        } else {
            Button("Connect to Overleaf…", systemImage: "icloud") { signingIn = true }
                .buttonStyle(.bordered)
                .popover(isPresented: $signingIn) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Connect to Overleaf").font(.headline)
                        Text("Leaf keeps only Overleaf's session cookie, in your Keychain. This is unofficial: "
                             + "Overleaf does not support it and may change it.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        SignInButtons { if $0 { signingIn = false } }
                    }
                    .padding(16)
                    .frame(width: 340)
                }
        }
    }
}

extension Projects {
    /// Whether the project in `url` is linked to an Overleaf project.
    static func isOnOverleaf(_ url: URL) -> Bool {
        let config = store(for: url)?.config ?? ProjectConfig.load(root: url)
        return config.kind == .overleaf && config.link != nil
    }

    /// Keep the project in `url` in sync with Overleaf, or on this Mac only. Off keeps the
    /// project's Overleaf id, so turning it on again links it back; a project never on Overleaf
    /// opens and is put there (`putOnOverleaf`, which asks first). Nothing on Overleaf is ever
    /// deleted. Returns whether the change is already made.
    @discardableResult
    static func setOnOverleaf(_ on: Bool, _ url: URL, from window: ProjectStore?) -> Bool {
        let open = store(for: url)
        var config = open?.config ?? ProjectConfig.load(root: url)
        if on, (config.overleafProjectId ?? "").isEmpty {
            Projects.open(url, from: window) { $0.putOnOverleaf() }
            return false
        }
        config.kind = on ? .overleaf : .none
        if let open {
            open.config = config
            open.persistConfig()
        } else {
            config.save(root: url)
        }
        return true
    }
}

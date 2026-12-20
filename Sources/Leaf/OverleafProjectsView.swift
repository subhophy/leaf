import SwiftUI

/// "Open from Overleaf…": sign in if needed, pick a project, download it into ~/Overleaf.
struct OverleafProjectsView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    enum Phase: Equatable { case signedOut, loading, list, downloading(String), failed(String) }
    @State private var phase: Phase = .loading
    @State private var projects: [OverleafProject] = []
    @State private var query = ""
    @State private var selection: OverleafProject.ID?
    @AppStorage(Self.folderKey) private var parentPath = Self.defaultFolder
    /// Where downloaded projects go (also in Settings ▸ General).
    static let folderKey = "overleafParentFolder"
    static let defaultFolder = NSHomeDirectory() + "/Overleaf"

    private var filtered: [OverleafProject] {
        query.isEmpty ? projects : projects.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open from Overleaf").font(.title3.weight(.medium))
            content
            Divider()
            HStack {
                Text("Saves to \((parentPath as NSString).abbreviatingWithTildeInPath)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Button("Change…") { Self.chooseFolder().map { parentPath = $0 } }.controlSize(.small)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") { openSelected() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || phase != .list)
            }
        }
        .padding(22)
        .frame(width: 520, height: 460)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .signedOut:
            SignInButtons { ok in if ok { Task { await load() } } }
            Spacer()
        case .loading:
            ProgressView("Loading your projects…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .downloading(let name):
            ProgressView("Downloading “\(name)”…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let msg):
            VStack(alignment: .leading, spacing: 10) {
                Label(msg, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Try Again") { Task { await load() } }
                    SignInButtons { ok in if ok { Task { await load() } } }
                }
            }
            Spacer()
        case .list:
            TextField("Search", text: $query).textFieldStyle(.roundedBorder)
            List(filtered, selection: $selection) { p in
                HStack {
                    Image(systemName: "leaf").foregroundStyle(.secondary)
                    Text(p.name).lineLimit(1)
                    Spacer()
                    if let d = p.lastUpdated {
                        Text(d.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .tag(p.id)
            }
            .listStyle(.inset)
        }
    }

    private func load() async {
        guard let cookie = Keychain.load(account: ProjectConfig.cookieAccount) else { phase = .signedOut; return }
        phase = .loading
        do {
            projects = try await OverleafWebBackend.listProjects(cookie: cookie)
            phase = .list
        } catch SyncError.authExpired {
            phase = .signedOut
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func openSelected() {
        guard let p = projects.first(where: { $0.id == selection }) else { return }
        phase = .downloading(p.name)
        Task {
            do {
                try await store.openFromOverleaf(p, into: URL(fileURLWithPath: parentPath))
                dismiss()
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// The two ways to sign in: Google through a real browser (when one is installed), or Overleaf's
/// login page inside Leaf for email/password and other providers.
struct SignInButtons: View {
    var onDone: (Bool) -> Void
    /// Every sign-in also updates the app's Overleaf account state.
    private func done(_ ok: Bool) {
        OverleafAccount.shared.refresh()
        onDone(ok)
    }
    @State private var waitingForBrowser = false

    var body: some View {
        HStack {
            if let browser = BrowserLogin.availableBrowser {
                Button {
                    waitingForBrowser = true
                    BrowserLogin.start { ok in waitingForBrowser = false; done(ok) }
                } label: {
                    if waitingForBrowser { ProgressView().controlSize(.small) }
                    Text(waitingForBrowser ? "Finish signing in in \(browser.name)…" : "Sign In with Google…")
                }
                .disabled(waitingForBrowser)
                .help("Opens a private \(browser.name) window; Leaf keeps only Overleaf's session cookie")
            }
            Button("Sign In with Email…") { OverleafLogin.present(completion: done) }
        }
    }
}

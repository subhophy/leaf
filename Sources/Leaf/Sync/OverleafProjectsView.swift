import SwiftUI

/// "Open from Overleaf…": sign in if needed, pick a project, download it into ~/Overleaf.
struct OverleafProjectsView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss

    enum Phase: Equatable { case signedOut, loading, list, git, downloading(String), failed(String) }
    @State private var phase: Phase = .loading
    @State private var projects: [OverleafProject] = []
    @State private var query = ""
    @State private var selection: OverleafProject.ID?
    // By Git, which can't list the projects.
    @State private var gitLink = ""
    @State private var gitName = ""
    @State private var token = ""
    @State private var gitTrouble: String?
    @FocusState private var inGitLink: Bool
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
                if phase == .git { Button("Use Sign-In…") { Task { await load() } } }
                else if !isBusy { Button("Use Git…") { phase = .git }.help("For projects whose owner has a paid Overleaf plan") }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Open") { if phase == .git { openByGit() } else { openSelected() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(phase == .git ? gitLink.isEmpty || gitName.isEmpty : selection == nil || phase != .list)
            }
        }
        .padding(22)
        .frame(width: 520, height: 460)
        .task { await load() }
    }

    private var isBusy: Bool {
        switch phase { case .loading, .downloading: return true; default: return false }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .signedOut:
            SignInButtons { ok in if ok { Task { await load() } } }
            Spacer()
        case .git:
            Form {
                TextField("Project link", text: $gitLink, prompt: Text("The project's address on Overleaf"))
                    .focused($inGitLink)
                    .onAppear { DispatchQueue.main.async { inGitLink = true } }     // once it is in the window
                TextField("Folder name", text: $gitName, prompt: Text("A name for its folder on this Mac"))
                GitTokenField(token: $token)
            }
            .textFieldStyle(.roundedBorder)
            if let gitTrouble {
                Label(gitTrouble, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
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
        guard let cookie = OverleafSession.load() else { phase = .signedOut; return }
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

    private func openByGit() {
        let before = OverleafGitToken.load()
        GitTokenField.save(token)
        let project = OverleafProject(id: ProjectConfig.projectId(from: gitLink), name: gitName, lastUpdated: nil)
        phase = .downloading(gitName)
        Task {
            do {
                try await store.openFromOverleaf(project, into: URL(fileURLWithPath: parentPath), byGit: true)
                dismiss()
            } catch {
                if case SyncError.authExpired = error {     // a refused token doesn't replace one that works
                    OverleafGitToken.save(before ?? "")
                    OverleafAccount.shared.refresh()
                }
                gitTrouble = error.localizedDescription
                phase = .git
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

/// The two ways to sign in, both in Leaf's sign-in window (`OverleafLogin`): Google, whose own
/// pages show in a small browser window over it, or Overleaf's email and password.
struct SignInButtons: View {
    var onDone: (Bool) -> Void
    /// Every sign-in also updates the app's Overleaf account state.
    private func done(_ ok: Bool) {
        OverleafAccount.shared.refresh()
        onDone(ok)
    }

    var body: some View {
        HStack {
            Button("Sign In with Google…") { OverleafLogin.present(provider: "google", completion: done) }
                .help("Google's page opens in a small browser window of Leaf's own; Leaf keeps only Overleaf's session cookie")
            Button("Sign In with Email…") { OverleafLogin.present(completion: done) }
        }
    }
}

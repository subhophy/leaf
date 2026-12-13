import SwiftUI

/// Small status pill in the toolbar: a coloured dot plus a word or two.
struct SyncBadge: View {
    @EnvironmentObject var store: ProjectStore
    var onOpenSettings: () -> Void

    var body: some View {
        SyncBadgeContent(sync: store.sync, onOpenSettings: onOpenSettings,
                         onResolve: { store.showConflicts = true },
                         onPutOnOverleaf: store.canPutOnOverleaf ? { store.putOnOverleaf() } : nil)
    }
}

private struct SyncBadgeContent: View {
    @ObservedObject var sync: SyncEngine
    var onOpenSettings: () -> Void
    var onResolve: () -> Void
    var onPutOnOverleaf: (() -> Void)?
    @Environment(\.titlebarFloating) private var floating

    /// The dot sits beside the menu, not in its label: a menu's label shows only text and images.
    /// The whole badge is one control: a click on the dot opens the menu too (see `TitlebarHost`).
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // Centred on the label's lowercase letters, as a bullet is.
            Circle().fill(color).frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0.height / 2 + TitlebarHover.statusFont.xHeight / 2 }
            menu
        }
        .padding(.horizontal, TitlebarHover.textInset)
        .modifier(TitlebarHover())
        .help(help)
        // It belongs to the title: where the title fades out over pages (`TitleFade`), so does it.
        .opacity(floating ? 0 : 1)
        .allowsHitTesting(!floating)
    }

    private var menu: some View {
        Menu {
            Button("Sync Now") { Task { await sync.sync() } }
                .disabled(sync.state == .notConfigured)
            if case .conflict = sync.state {
                Button("Resolve Conflicts…", action: onResolve)
            }
            Divider()
            if let onPutOnOverleaf { Button("Put on Overleaf…", action: onPutOnOverleaf) }
            Button("Sync Settings…", action: onOpenSettings)
            if let d = sync.lastSynced {
                Divider()
                Text("Last synced \(d.formatted(date: .omitted, time: .shortened))")
            }
            ForEach(sync.notes, id: \.self) { Text($0) }
        } label: {
            Text(label).font(Font(TitlebarHover.statusFont))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var label: String {
        switch sync.state {
        case .notConfigured: return "Local"
        case .idle: return "Synced"
        case .pending(let n): return "\(n) pending"
        case .syncing: return "Syncing…"
        case .offline(let n): return n == 0 ? "Offline" : "Offline · \(n) queued"
        case .conflict(let p): return "\(p.count) conflict\(p.count == 1 ? "" : "s")"
        case .error: return "Sync error"
        }
    }

    private var color: Color {
        switch sync.state {
        case .notConfigured: return .secondary
        case .idle: return .green
        case .pending, .syncing: return .blue
        case .offline: return .orange
        case .conflict, .error: return .red
        }
    }

    private var help: String {
        switch sync.state {
        case .conflict(let p):
            return "Edited both here and on Overleaf: \(p.joined(separator: ", ")). "
                + "Choose Resolve Conflicts… to compare and pick a version. Until then these files aren't synced."
        case .error(let m): return m
        case .notConfigured: return "This project is only on this Mac. Sync Settings… links it to Overleaf."
        default: return "Edits are saved locally and sent when you're online."
        }
    }
}

struct SyncSettingsView: View {
    @EnvironmentObject var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ProjectConfig.Kind = .none
    @State private var projectRef = ""
    @State private var mirror = ""
    @State private var cookie = ""
    @State private var rootFolderId = ""
    @State private var signedIn = Keychain.load(account: ProjectConfig.cookieAccount) != nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sync").font(.title3.weight(.medium))
            Picker("Online copy", selection: $kind) {
                Text("None (local only)").tag(ProjectConfig.Kind.none)
                Text("Overleaf").tag(ProjectConfig.Kind.overleaf)
                Text("Another folder (testing)").tag(ProjectConfig.Kind.folder)
            }
            .pickerStyle(.radioGroup)

            switch kind {
            case .overleaf:
                TextField("Overleaf project URL or id", text: $projectRef)
                HStack {
                    SignInButtons { ok in if ok { signedIn = true } }
                    if signedIn { Label("Signed in", systemImage: "checkmark").foregroundStyle(.secondary) }
                }
                DisclosureGroup("Advanced") {
                    SecureField("Paste overleaf_session2 cookie instead", text: $cookie)
                    TextField("Root folder id (blank = find automatically)", text: $rootFolderId)
                }
                Text("Unofficial: this talks to Overleaf the way its own web editor does. Overleaf does not "
                     + "support it, may change it, and its usage policy may not allow it. Only the session "
                     + "cookie is kept, in your Keychain. Sync runs after saves, on reconnect, and on Sync Now; "
                     + "never in the background.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .folder:
                TextField("Folder path, e.g. ~/Desktop/mirror", text: $mirror)
            case .none:
                EmptyView()
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    store.config.kind = kind
                    store.config.overleafProjectId = projectRef.isEmpty ? nil : ProjectConfig.projectId(from: projectRef)
                    store.config.mirrorFolder = mirror.isEmpty ? nil : mirror
                    store.config.rootFolderId = rootFolderId.isEmpty ? nil : rootFolderId
                    if !cookie.isEmpty {
                        Keychain.save(cookie.trimmingCharacters(in: .whitespacesAndNewlines),
                                      account: ProjectConfig.cookieAccount)
                    }
                    store.persistConfig()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            kind = store.config.kind
            projectRef = store.config.overleafProjectId ?? ""
            mirror = store.config.mirrorFolder ?? ""
            rootFolderId = store.config.rootFolderId ?? ""
        }
    }
}

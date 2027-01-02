import SwiftUI

/// The status after the file's name in the title bar: a coloured dot and one word for where your
/// edits are, from typed to on Overleaf. How many files wait is in its menu.
struct SyncBadge: View {
    @EnvironmentObject var store: ProjectStore
    var onOpenSettings: () -> Void

    var body: some View {
        SyncBadgeContent(sync: store.sync, live: store.sync.live, unsaved: store.dirty, usesGit: store.config.usesGit == true, onOpenSettings: onOpenSettings,
                         onResolve: { store.showConflicts = true },
                         onUneditable: { store.askAboutCharacters(in: [$0]) },
                         onPutOnOverleaf: store.canPutOnOverleaf ? { store.putOnOverleaf() } : nil)
    }
}

private struct SyncBadgeContent: View {
    @ObservedObject var sync: SyncEngine
    @ObservedObject var live: LiveSession
    /// The open file has edits not saved yet: "Edited", as saved ones are until they are sent.
    var unsaved: Bool
    var usesGit: Bool
    var onOpenSettings: () -> Void
    var onResolve: () -> Void
    var onUneditable: (String) -> Void
    var onPutOnOverleaf: (() -> Void)?

    private enum Status: String {
        case live = "Live", synced = "Synced", edited = "Edited", syncing = "Syncing", offline = "Offline"
        case signedOut = "Signed out", conflict = "Conflict", choice = "Waiting", error = "Sync error", local = "Local"

        var color: Color {
            switch self {
            case .local: return .secondary
            case .live, .synced: return .green
            case .edited, .syncing: return .blue
            case .offline, .signedOut, .choice: return .orange
            case .conflict, .error: return .red
            }
        }

        /// The room for the word: its own, except that the three that follow one another at every save
        /// share the widest one's, so nothing in the title bar moves while you type.
        @MainActor var width: CGFloat? { Self.saving.contains(self) ? Self.widest : nil }
        private static let saving = [synced, edited, syncing]
        @MainActor private static let widest = saving
            .map { ($0.rawValue as NSString).size(withAttributes: [.font: TitlebarHover.statusFont]).width.rounded(.up) }.max()
    }

    private var status: Status {
        if case .live = live.state, sync.state == .idle || sync.state == .syncing { return .live }
        switch sync.state {
        case .notConfigured: return .local
        case .idle: return unsaved || live.isWaiting ? .edited : .synced
        case .pending: return .edited
        case .syncing: return .syncing
        case .signedOut: return .signedOut
        case .offline: return .offline
        case .conflict: return .conflict
        case .choice: return .choice
        case .error: return .error
        }
    }

    /// Short of room, the dot alone.
    var body: some View {
        TitlebarFit(steps: 1) {
            badge(worded: true).titlebarForms(0...0)
            badge(worded: false).titlebarForms(1...1)
        }
    }

    /// The dot sits beside the menu, not in its label: a menu's label shows only text and images.
    /// The whole badge is one control: a click on the dot opens the menu too (see `TitlebarHost`).
    /// It is as wide as what it shows, so the pill has the same room at both ends.
    private func badge(worded: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: worded ? 6 : 0) {
            // Centred on the label's lowercase letters, as a bullet is; a ring while syncing.
            Circle().strokeBorder(status.color, lineWidth: status == .syncing ? 1.5 : 3.5).frame(width: 7, height: 7)
                .alignmentGuide(.firstTextBaseline) { $0.height / 2 + TitlebarHover.statusFont.xHeight / 2 }
            menu(worded ? status.rawValue : " ")            // (a menu with no label is no control)
                .frame(minWidth: worded ? status.width : nil, alignment: .leading)
                .frame(width: worded ? nil : 0)
                .accessibilityLabel(status.rawValue)
        }
        .padding(.horizontal, TitlebarHover.room)
        .modifier(TitlebarHover(minWidth: 0))           // as wide as its ink, also as the dot alone
        .modifier(TitlebarGlass(pill: false))           // on the title's pill
        .help(help)
    }

    private func menu(_ label: String) -> some View {
        Menu {
            Button("Sync Now") { Task { await sync.sync() } }
                .disabled(sync.state == .notConfigured)
            if case .conflict = sync.state {
                Button("Resolve Conflicts…", action: onResolve)
            }
            ForEach(sync.uneditable, id: \.self) { path in
                Button("Choose How to Send “\((path as NSString).lastPathComponent)”…") { onUneditable(path) }
            }
            if case .signedOut = sync.state { Button(usesGit ? "Renew the Git Token…" : "Sign In to Overleaf…", action: onOpenSettings) }
            if case .error(let why) = sync.state { Text(why) }
            Divider()
            if let onPutOnOverleaf { Button("Put on Overleaf…", action: onPutOnOverleaf) }
            Button("Sync Settings…", action: onOpenSettings)
            if waiting > 0 || sync.lastSynced != nil || !live.coauthors.isEmpty { Divider() }
            if !live.coauthors.isEmpty { Text("Also here: \(others)") }
            if waiting > 0 { Text("\(waiting) file\(waiting == 1 ? "" : "s") waiting to sync") }
            if let d = sync.lastSynced { Text("Last synced \(d.formatted(date: .omitted, time: .shortened))") }
            ForEach(sync.notes, id: \.self) { Text($0) }
        } label: {
            Text(label).font(Font(TitlebarHover.statusFont))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)       // a control of its own, which a click on the dot presses (plain has none)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, -3)       // less the bezel's room around the text: the badge pads it evenly
    }

    /// Who else has the project open.
    private var others: String {
        Set(live.coauthors.map { $0.name.isEmpty ? "someone" : $0.name }).sorted().joined(separator: ", ")
    }

    /// How many files wait to go up.
    private var waiting: Int {
        switch sync.state {
        case .pending(let n), .offline(let n): return n
        default: return 0
        }
    }

    private var help: String {
        if status == .live { return "What you type goes to Overleaf at once, and what others type there appears here." }
        switch sync.state {
        case .conflict(let p):
            return "Edited both here and on Overleaf: \(p.joined(separator: ", ")). "
                + "Choose Resolve Conflicts… to compare and pick a version. Until then these files aren't synced."
        case .error(let m): return m
        case .choice: return "Overleaf's editor can't hold some characters in \(sync.uneditable.joined(separator: ", ")). Click to choose how to send \(sync.uneditable.count == 1 ? "it" : "them")."
        case .signedOut: return "Leaf isn't signed in to Overleaf, or its Git token has ended. Your edits are saved here and go up once that is renewed."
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
    @State private var usesGit = false
    @State private var token = ""
    @State private var cookie = ""
    @State private var rootFolderId = ""
    @AppStorage(LiveSession.setting) private var isLive = true
    @ObservedObject private var account = OverleafAccount.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sync").font(.title3.weight(.medium))
            Picker("Online copy", selection: $kind) {
                Text("None (local only)").tag(ProjectConfig.Kind.none)
                Text("Overleaf").tag(ProjectConfig.Kind.overleaf)
            }
            .pickerStyle(.radioGroup)

            if kind == .overleaf {
                TextField("Overleaf project URL or id", text: $projectRef)
                Picker("Connect by", selection: $usesGit) {
                    Text("Sign-in (recommended)").tag(false)
                    Text("Git (paid plans, untried)").tag(true)
                }
                .pickerStyle(.segmented)
            }
            if kind == .overleaf, usesGit {
                GitTokenField(token: $token)
            } else if kind == .overleaf {
                HStack {
                    SignInButtons { _ in }
                    if account.connected { Label("Signed in", systemImage: "checkmark").foregroundStyle(.secondary) }
                }
                Toggle("Edit live with others", isOn: $isLive)
                DisclosureGroup("Advanced") {
                    VStack {
                        SecureField("Paste overleaf_session2 cookie instead", text: $cookie)
                        TextField("Root folder id (blank = find automatically)", text: $rootFolderId)
                    }
                    .padding(4)             // the group cuts off what reaches its edges
                }
                Text("Works on every plan, and is the only way to edit live. "
                     + "Unofficial: Leaf talks to Overleaf the way its own web editor does. Overleaf does not "
                     + "support it, may change it, and its usage policy may not allow it. Only the session "
                     + "cookie is kept, in a private file on this Mac. While a project is open, Leaf "
                     + "stays connected to edit live with others; turned off, it only syncs after saves.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if !cookie.isEmpty {
                        OverleafSession.save(cookie.trimmingCharacters(in: .whitespacesAndNewlines))
                        account.refresh()
                    }
                    GitTokenField.save(token)
                    store.relink {
                        $0.kind = kind
                        $0.usesGit = usesGit ? true : nil
                        $0.overleafProjectId = projectRef.isEmpty ? nil : ProjectConfig.projectId(from: projectRef)
                        $0.rootFolderId = rootFolderId.isEmpty ? nil : rootFolderId
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .onAppear {
            kind = store.config.kind == .overleaf ? .overleaf : .none
            projectRef = store.config.overleafProjectId ?? ""
            rootFolderId = store.config.rootFolderId ?? ""
            usesGit = store.config.usesGit == true
        }
    }
}

/// The token for Overleaf's Git integration, and what syncing by it means.
struct GitTokenField: View {
    @Binding var token: String
    private let isSaved = OverleafGitToken.load() != nil

    var body: some View {
        Group {                             // rows of their own, so that in a form they line up with the others
            LabeledContent("Git token") {
                HStack {
                    SecureField("Git token", text: $token, prompt: Text(isSaved ? "Saved. Paste a new one to replace it" : "Paste a Git token"))
                        .labelsHidden()
                    Link("Get a Token…", destination: OverleafGitToken.page)
                }
            }
            Text("Overleaf's own Git integration, for projects whose owner has a paid plan. It has not yet been tried on a real paid "
                 + "account, so keep a copy of your work. Edits go up at most every "
                 + "half minute, and nothing is live. Overleaf warns that comments and tracked changes in a file can "
                 + "move or get lost when Git changes it. The token is kept in a private file on this Mac, and Overleaf ends it after a year.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Keep a token that was pasted; every project that syncs by Git takes it up.
    @MainActor static func save(_ token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        OverleafGitToken.save(token)
        OverleafAccount.shared.refresh()
    }
}

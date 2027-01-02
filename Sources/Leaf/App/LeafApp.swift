import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        BundledFonts.register()          // before any view asks for IBM Plex & co.
        Bench.restoreSettings()          // if a scripted run was cut short, undo its setting changes
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launched via `swift run` (no .app bundle): become a normal foreground app. As an app, macOS brings
        // Leaf to the front itself, unless it was asked not to (`open -g`).
        if Bundle.main.bundleIdentifier == nil {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        PaperGrain.prepare()
        Bench.startIfRequested()
        DispatchQueue.main.async { Projects.startWithoutWindow() }
    }
    /// Files opened with Leaf in Finder, or dropped on its icon.
    func application(_ application: NSApplication, open urls: [URL]) { Projects.open(files: urls) }
    /// As other Mac apps: closing the last window leaves Leaf running (the Dock icon or File ▸ Open
    /// brings a window back).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Text that waits for a choice has no place on disk yet: ask before it is lost.
        for store in Projects.stores where !store.saveNow(quietly: true) {
            store.focus()
            if store.overlap != nil { store.showConflicts = true; return .terminateCancel }
            guard store.giveUpText(canCancel: true) else { return .terminateCancel }
        }
        Projects.quitting = true             // the windows still open are the ones to reopen next time
        // Say goodbye to Overleaf, for a second at most. Waiting with `.terminateLater` instead would never end
        // when Leaf is told to quit from a task on the main thread.
        let goodbyes = DispatchGroup()
        for channel in Projects.stores.compactMap({ $0.sync.live.disconnect() }) {
            goodbyes.enter()
            Task.detached { await channel.close()?.value; goodbyes.leave() }
        }
        _ = goodbyes.wait(timeout: .now() + 1)
        return .terminateNow
    }
}

@main
struct LeafApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Leaf reopens its windows itself, one per project (see `Projects`), so macOS's own window
        // restoration is off. Marking each window unrestorable only took effect once it was on
        // screen: after a force quit, macOS could restore a state with no window at all.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // One window per project, each with its own store. Opening a project gives it a new window.
        WindowGroup(for: URL.self) { $url in
            ProjectWindow(url: $url)
        }
        .handlesExternalEvents(matching: [])           // `Projects` opens files; SwiftUI would add a window for each
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentSize)              // the welcome has one size; projects any
        .windowToolbarStyle(.unified)
        .commands { LeafCommands() }

        // A project's PDF in its own window (View ▸ Separate Windows).
        WindowGroup(id: PDFWindow.id, for: URL.self) { $url in
            PDFWindow(url: url)
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 720, height: 800)
        .windowToolbarStyle(.unified)

        Settings { SettingsView() }
    }
}

/// A window and its project. The window's value is the project folder, so SwiftUI and `Projects`
/// agree on which window shows which project.
struct ProjectWindow: View {
    @Binding var url: URL?
    @StateObject private var store = ProjectStore()

    var body: some View {
        ContentView(look: store.look)
            .environmentObject(store)
            .focusedSceneObject(store)                      // the menus act on the front window
            .onAppear { Projects.windowAppeared(store, url: url) }
            .onChange(of: url) { _, new in if let new { Projects.show(new, in: store) } }
            .onChange(of: store.root) { _, new in if let new, url != new { url = new } }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                store.saveNow(quietly: true)
                store.keepPlaces()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                store.sync.cameToFront()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
                store.sync.cameToFront()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                store.saveNow()
                store.keepPlaces()
            }
    }
}

/// The menu bar. Project commands act on the front window's project.
struct LeafCommands: Commands {
    @FocusedObject private var store: ProjectStore?
    @FocusedValue(\.sidebarColumns) private var sidebarColumns
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var recent = RecentProjects.shared
    @AppStorage(FocusMode.key) private var focus = false
    @AppStorage(TodoPins.key) private var todoPins = true
    /// The front window's look (its own view; the rest is Leaf's, see `LookPrefs`); the defaults
    /// when no project window is in front.
    private var look: LookPrefs { store?.look ?? .defaults }

    var body: some Commands {
        // The app's own way to open windows. Taken from here, not from a window, so that holding
        // on to it never keeps a closed window's project alive.
        let _ = Projects.useOpener(openWindow)
        CommandGroup(replacing: .sidebar) {                 // View ▸ Show/Hide Sidebar, as its button does
            Button(SidebarToggle.name(sidebarColumns)) { sidebarColumns.map(SidebarToggle.toggle) }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(sidebarColumns == nil)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { ProjectStore.newProject(from: store) }.keyboardShortcut("n")
            Button("New File…") { store?.newFile() }.keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(store == nil)
            Button("Add Files…") { store?.addFiles() }.disabled(store?.root == nil)
            Divider()
            Button("Open Project…") { ProjectStore.chooseFolder(from: store) }.keyboardShortcut("o")
            Menu("Open Recent") {
                ForEach(recent.urls, id: \.self) { url in
                    Button(url.lastPathComponent) { Projects.open(url, from: store) }
                }
                Divider()
                Button("Clear Menu") { recent.clear() }.disabled(recent.urls.isEmpty)
            }
            Button("Open from Overleaf…") { store?.showOverleafPicker = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Put on Overleaf…") { store?.putOnOverleaf() }
                .disabled(!(store?.canPutOnOverleaf ?? false))
            Button("Sync Now") { if let store { Task { await store.sync.sync() } } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(store?.root == nil || store?.sync.state == .notConfigured)
            Divider()
            // Here, not in the `.saveItem` group: an app without document windows has no such
            // group, and SwiftUI drops what is put there.
            Button("Save") { store?.saveNow() }.keyboardShortcut("s").disabled(store?.root == nil)
            Divider()
            Button("Export PDF…", systemImage: PDFActions.exportSymbol) { store?.exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store?.typesetPDF == nil)
            Button("Export Project…", systemImage: "archivebox") { store?.exportProject() }
                .disabled(store?.root == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { look.fontSize += 1 }.keyboardShortcut("+")
            Button("Smaller Text") { look.fontSize -= 1 }.keyboardShortcut("-")
            Button("Actual Size") { look.fontSize = LookPrefs.standardFontSize }
                .keyboardShortcut("0")
            Divider()
            AidToggles(prefs: look)
            Divider()
            Menu("Appearance") { AppearanceItems(look: look) }
            Button("Toggle Light/Dark Editor") {
                look.theme = look.theme == .dark ? .light : .dark
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
            // The PDF's zoom; ⌘+ and ⌘− size the editor's text.
            Button("Zoom In PDF", systemImage: "plus.magnifyingglass") { store?.zoomedPDF.zoom(in: true) }
                .keyboardShortcut("+", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil && store?.shownFile == nil)
            Button("Zoom Out PDF", systemImage: "minus.magnifyingglass") { store?.zoomedPDF.zoom(in: false) }
                .keyboardShortcut("-", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil && store?.shownFile == nil)
            Button("Fit PDF to Width", systemImage: PDFActions.symbol(of: .width)) { store?.zoomedPDF.zoom(to: .width) }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil && store?.shownFile == nil)
            Button("Fit PDF to Page", systemImage: PDFActions.symbol(of: .page)) { store?.zoomedPDF.zoom(to: .page) }
                .keyboardShortcut("9", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil && store?.shownFile == nil)
            Button("Go to Page…") { store?.zoomedPDF.askForPage() }
                .keyboardShortcut("g", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil && store?.shownFile == nil)
            Button("Present PDF", systemImage: PDFActions.presentSymbol) { store?.presentPDF() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil)
            Divider()
            LayoutItems(store: store, look: look)
            Divider()
            Toggle("Focus Mode", isOn: $focus).keyboardShortcut("f", modifiers: [.command, .shift])
            // No divider after the last item: the system separates command groups itself (here
            // from Show/Hide Sidebar and Enter Full Screen), and its own separator and a trailing
            // one were only sometimes merged into one line.
        }
        // Edit ▸ Find, wired explicitly to the text view's find bar (NSTextFinder). SwiftUI
        // doesn't reliably add these items itself, and without a menu item ⌘F does nothing.
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                findItem("Find…", .showFindInterface, "f")
                findItem("Find and Replace…", .showReplaceInterface, "f", [.command, .option])
                findItem("Find Next", .nextMatch, "g")
                findItem("Find Previous", .previousMatch, "g", [.command, .shift])
                findItem("Use Selection for Find", .setSearchString, "e")
                Divider()
                findItem("Hide Find Bar", .hideFindInterface, nil)
            }
            Divider()
            Button("Toggle Comment") {
                NSApp.sendAction(#selector(LeafTextView.toggleComment(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("/")
            Button("Promote to Macro…") {
                NSApp.sendAction(#selector(LeafTextView.promoteToMacro(_:)), to: nil, from: nil)
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            Button("Insert To-Do") { NSApp.sendAction(#selector(LeafTextView.insertTodo(_:)), to: nil, from: nil) }
                .keyboardShortcut("t", modifiers: [.command, .control])
            Button("Insert Missing Figure") { NSApp.sendAction(#selector(LeafTextView.insertMissingFigure(_:)), to: nil, from: nil) }
                .disabled(store?.todos.setup.loads(.todonotes) != true)
            ReviewItems(reviewing: store?.sync.live.reviewing)
            Divider()
            Button("Fold") { NSApp.sendAction(#selector(LeafTextView.fold(_:)), to: nil, from: nil) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Unfold") { NSApp.sendAction(#selector(LeafTextView.unfold(_:)), to: nil, from: nil) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Unfold All") { NSApp.sendAction(#selector(LeafTextView.unfoldAll(_:)), to: nil, from: nil) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
        }
        CommandGroup(replacing: .help) {
            Link("Leaf Help", destination: URL(string: "https://github.com/subhophy/leaf/blob/main/docs/guide.md")!)
                .keyboardShortcut("?")
            Link("Report a Problem…", destination: URL(string: "https://github.com/subhophy/leaf/issues")!)
        }
        CommandMenu("Typeset") {
            Button("Typeset") { store?.compile() }.keyboardShortcut("b").disabled(store?.mainFile == nil)
            Button("Show Log") { store?.showLog = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(store?.root == nil)
            Button("Next Issue") { store?.revealIssue(step: 1) }.keyboardShortcut("'")
                .disabled(store?.hasIssuesOrTodos != true)
            Button("Previous Issue") { store?.revealIssue(step: -1) }.keyboardShortcut("'", modifiers: [.command, .shift])
                .disabled(store?.hasIssuesOrTodos != true)
            Divider()
            Toggle("Show To-Dos in PDF", isOn: Binding(get: { store?.todos.setup.showsAny ?? false },
                                                       set: { store?.setTodosShown($0) }))
                .disabled(store?.todos.setup.canSwitch != true)
            Toggle("Pins for To-Dos Not in PDF", isOn: $todoPins)
            Divider()
            Picker("Engine", selection: Binding(get: { store?.engine ?? .pdflatex }, set: { store?.engine = $0 })) {
                ForEach(TeXEngine.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(store?.root == nil)
        }
        CommandMenu("Maintenance") {
            Button("Code Cleanup…") { store?.showCleanup = true }.disabled(store?.mainFile == nil)
            Divider()
            Button("Check Bibliography…") { store?.checkBibliography() }.disabled(store?.mainFile == nil)
            Button("Look Up Reference Online…") { store?.lookUpReference() }.disabled(store?.livePath == nil)
            Button("Write Out Bibliography…") { store?.writeOutBibliography() }
                .disabled(store?.mainFile == nil || store?.isWritingBibliography == true)
        }
    }

    /// A menu item that sends an NSTextFinder action to the focused text view.
    private func findItem(_ title: String, _ action: NSTextFinder.Action, _ key: Character?,
                          _ modifiers: EventModifiers = .command) -> some View {
        let b = Button(title) {
            NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil,
                             from: TextFinderSender(tag: action.rawValue))
        }
        return Group {
            if let key { b.keyboardShortcut(KeyEquivalent(key), modifiers: modifiers) } else { b }
        }
    }
}

/// NSTextView reads the find action from the sender's `tag`, as it would from an NSMenuItem.
final class TextFinderSender: NSObject {
    @objc let tag: Int
    init(tag: Int) { self.tag = tag }
}

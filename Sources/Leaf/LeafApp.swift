import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let observers = Observers()
    /// The popover being opened, whose first control must not take focus.
    private weak var opening: NSPopover?

    func applicationWillFinishLaunching(_ notification: Notification) {
        BundledFonts.register()          // before any view asks for IBM Plex & co.
        Bench.restoreSettings()          // if a scripted run was cut short, undo its setting changes
        // Leaf's popovers are read, not typed into, so like the system's own they open with nothing
        // focused rather than a focus ring on their first control; Tab still moves into them. With
        // keyboard navigation on, AppKit focuses that control as the popover's window becomes key,
        // before its first frame, so focus is cleared at that moment (and once more when SwiftUI
        // has settled) rather than after the opening animation. A text field keeps the caret.
        observers.observe(NSPopover.willShowNotification, queue: nil) { [weak self] n in
            MainActor.assumeIsolated { self?.opening = n.object as? NSPopover }
        }
        observers.observe(NSWindow.didBecomeKeyNotification, queue: nil) { [weak self] n in
            MainActor.assumeIsolated { self?.unfocusOpening(in: n.object as? NSWindow) }
        }
        observers.observe(NSPopover.didShowNotification, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.unfocusOpening(in: nil)
                self?.opening = nil
            }
        }
    }

    /// Clears the focus of the popover being opened, if `window` (when given) is its window.
    @MainActor private func unfocusOpening(in window: NSWindow?) {
        guard let popoverWindow = opening?.contentViewController?.view.window,
              window == nil || window === popoverWindow,
              !(popoverWindow.firstResponder is NSText) else { return }
        popoverWindow.makeFirstResponder(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched via `swift run` (no .app bundle): become a normal foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Bench.startIfRequested()
    }
    /// As other Mac apps: closing the last window leaves Leaf running (the Dock icon or File ▸ Open
    /// brings a window back).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Projects.quitting = true             // the windows still open are the ones to reopen next time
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
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands { LeafCommands() }

        // A project's PDF in its own window (View ▸ Separate Windows).
        WindowGroup(id: PDFWindow.id, for: URL.self) { $url in
            PDFWindow(url: url)
        }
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
                store.saveNow()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                store.saveNow()
            }
    }
}

/// The menu bar. Project commands act on the front window's project.
struct LeafCommands: Commands {
    @FocusedObject private var store: ProjectStore?
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var recent = RecentProjects.shared
    /// The front window's look; the defaults when no project window is in front.
    private var look: LookPrefs { store?.look ?? .defaults }

    var body: some Commands {
        // The app's own way to open windows. Taken from here, not from a window, so that holding
        // on to it never keeps a closed window's project alive.
        let _ = Projects.useOpener(openWindow)
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { ProjectStore.newProject(from: store) }.keyboardShortcut("n")
            Button("New File…") { store?.newFile() }.keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(store?.root == nil)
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
            Divider()
            Button("Export PDF…", systemImage: PDFActions.exportSymbol) { store?.exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store?.typesetPDF == nil)
            Button("Export Project…", systemImage: "archivebox") { store?.exportProject() }
                .disabled(store?.root == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { store?.saveNow() }.keyboardShortcut("s")
        }
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { look.fontSize += 1 }.keyboardShortcut("+")
            Button("Smaller Text") { look.fontSize -= 1 }.keyboardShortcut("-")
            Button("Actual Size") { look.fontSize = 14 }.keyboardShortcut("0")
            Divider()
            AidToggles(prefs: look)
            Divider()
            Button("Toggle Light/Dark Editor") {
                look.theme = look.theme == .dark ? .light : .dark
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            Divider()
            // The PDF's zoom; ⌘+ and ⌘− size the editor's text.
            Button("Zoom In PDF", systemImage: "plus.magnifyingglass") { store?.shownPDF.zoom(in: true) }
                .keyboardShortcut("+", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil)
            Button("Zoom Out PDF", systemImage: "minus.magnifyingglass") { store?.shownPDF.zoom(in: false) }
                .keyboardShortcut("-", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil)
            Button("Fit PDF to Width", systemImage: PDFActions.fitSymbol) { store?.shownPDF.fitToWidth() }
                .keyboardShortcut("0", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil)
            Button("Present PDF", systemImage: PDFActions.presentSymbol) { store?.presentPDF() }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(store?.pdfURL == nil)
            Divider()
            LayoutItems(store: store, look: look)
            Divider()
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
            Divider()
            Button("Fold") { NSApp.sendAction(#selector(LeafTextView.fold(_:)), to: nil, from: nil) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Unfold") { NSApp.sendAction(#selector(LeafTextView.unfold(_:)), to: nil, from: nil) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Unfold All") { NSApp.sendAction(#selector(LeafTextView.unfoldAll(_:)), to: nil, from: nil) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
        }
        CommandMenu("Typeset") {
            Button("Typeset") { store?.compile() }.keyboardShortcut("b").disabled(store?.root == nil)
            Button("Show Log") { store?.showLog = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(store?.root == nil)
            Button("Next Issue") { store?.revealIssue(step: 1) }.keyboardShortcut("'")
                .disabled(store?.issues.isEmpty != false)
            Button("Previous Issue") { store?.revealIssue(step: -1) }.keyboardShortcut("'", modifiers: [.command, .shift])
                .disabled(store?.issues.isEmpty != false)
            Divider()
            Button("Sync Now") { if let store { Task { await store.sync.sync() } } }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(store?.root == nil)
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

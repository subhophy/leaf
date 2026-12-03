import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        BundledFonts.register()          // before any view asks for IBM Plex & co.
        EditorDefaults.migrate()
        Bench.restoreSettings()          // if a scripted run was cut short, undo its setting changes
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched via `swift run` (no .app bundle): become a normal foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Bench.startIfRequested()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct LeafApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = ProjectStore()
    @AppStorage(EditorDefaults.fontSize) private var fontSize = 14.0
    @AppStorage(EditorDefaults.theme) private var themeRaw = EditorThemeChoice.system.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                    store.saveNow()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    store.saveNow()
                }
        }
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project…") { store.newProject() }.keyboardShortcut("n")
                Button("New File…") { store.newFile() }.keyboardShortcut("n", modifiers: [.command, .option])
                    .disabled(store.root == nil)
                Divider()
                Button("Open Project…") { store.chooseFolder() }.keyboardShortcut("o")
                Button("Open from Overleaf…") { store.showOverleafPicker = true }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Put on Overleaf…") { store.putOnOverleaf() }
                    .disabled(!store.canPutOnOverleaf)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { store.saveNow() }.keyboardShortcut("s")
            }
            CommandGroup(after: .toolbar) {
                Button("Bigger Text") { fontSize = min(fontSize + 1, 24) }.keyboardShortcut("+")
                Button("Smaller Text") { fontSize = max(fontSize - 1, 10) }.keyboardShortcut("-")
                Button("Actual Size") { fontSize = 14 }.keyboardShortcut("0")
                Button("Toggle Light/Dark Editor") {
                    themeRaw = (themeRaw == EditorThemeChoice.dark.rawValue ? EditorThemeChoice.light : .dark).rawValue
                }
                .keyboardShortcut("t", modifiers: [.command, .option])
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
            }
            CommandMenu("Typeset") {
                Button("Typeset") { store.compile() }.keyboardShortcut("b")
                Button("Show Log") { store.showLog = true }.keyboardShortcut("l", modifiers: [.command, .shift])
                Divider()
                Button("Sync Now") { Task { await store.sync.sync() } }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
    
        Settings { SettingsView() }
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

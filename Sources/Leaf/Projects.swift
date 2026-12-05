import AppKit
import SwiftUI

/// The open project windows. Each window holds one project with its own store (editor, PDF,
/// typesetting and sync), so windows never disturb each other. A project folder is open in at
/// most one window: opening it again brings that window to the front, which also means two
/// windows never sync the same folder. The open windows come back when Leaf starts again.
@MainActor
enum Projects {
    /// Opens a new window for a project: SwiftUI's `openWindow`, handed over by the menu bar.
    private(set) static var openWindow: ((URL) -> Void)?

    private static var pdfOpener: ((URL) -> Void)?

    static func useOpener(_ action: OpenWindowAction) {
        openWindow = { action(value: $0) }
        pdfOpener = { action(id: PDFWindow.id, value: $0) }
    }

    /// Opens the PDF window of the project in `url` (Separate Windows), or brings it forward.
    static func openPDFWindow(for url: URL) { pdfOpener?(url) }

    private final class Entry { weak var store: ProjectStore?; init(_ s: ProjectStore) { store = s } }
    /// Open projects by folder, in the order they were opened.
    private static var entries: [(key: String, entry: Entry)] = []
    /// Work to do once a window has opened a project (e.g. put the caret on a line).
    private static var afterOpen: [String: (ProjectStore) -> Void] = [:]
    private static var launched = false
    /// Set when Leaf quits: windows closing then stay in the list to reopen next time.
    static var quitting = false

    /// `-LeafOpenProject <folder>` (scripted runs, screenshots) opens just that folder and leaves
    /// the remembered windows alone.
    nonisolated static let scripted = UserDefaults.standard.string(forKey: "LeafOpenProject") != nil
    /// `-LeafWindowsFile <file.plist>` keeps the list of open windows in that file instead of the
    /// settings, so a test can check reopening without touching the real list.
    nonisolated private static let windowsFile = UserDefaults.standard.string(forKey: "LeafWindowsFile")
        .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    /// Whether this run may change what is remembered for next time (the last project, window frames).
    nonisolated static var remembersLast: Bool { !scripted && windowsFile == nil }

    private static func savedWindows() -> [String] {
        guard let windowsFile else { return UserDefaults.standard.stringArray(forKey: "openProjects") ?? [] }
        guard let d = try? Data(contentsOf: windowsFile) else { return [] }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String] ?? []
    }

    private static func saveWindows(_ paths: [String]) {
        guard let windowsFile else { return UserDefaults.standard.set(paths, forKey: "openProjects") }
        if let d = try? PropertyListSerialization.data(fromPropertyList: paths, format: .xml, options: 0) {
            try? d.write(to: windowsFile, options: .atomic)
        }
    }

    static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    static func store(for url: URL) -> ProjectStore? {
        let k = key(url)
        return entries.first { $0.key == k }?.entry.store
    }

    /// The stores of all open project windows.
    static var stores: [ProjectStore] { entries.compactMap(\.entry.store) }

    // MARK: Opening

    /// Open `url` because the person asked to (Open, New Project, Open from Overleaf). A folder
    /// that's already open comes to the front; a window with no project yet takes it; otherwise
    /// it gets a new window, and the windows already open stay as they are.
    static func open(_ url: URL, from store: ProjectStore?, then action: ((ProjectStore) -> Void)? = nil) {
        if let open = self.store(for: url) {
            open.focus()
            action?(open)
            return
        }
        if let action { afterOpen[key(url)] = action }
        if let store, store.root == nil {
            show(url, in: store)
        } else {
            openWindow?(url)
        }
    }

    /// A window shows `url` (it was opened for it, restored, or took it while empty).
    static func show(_ url: URL, in store: ProjectStore) {
        if let other = self.store(for: url), other !== store {
            other.focus()                                   // already open elsewhere: never twice
            if store.root == nil { DispatchQueue.main.async { store.window?.close() } }
            return
        }
        if store.root.map(key) != key(url) { store.open(url) }
        afterOpen.removeValue(forKey: key(url))?(store)
    }

    /// The first window to appear opens the projects that were open when Leaf last quit, taking
    /// the first itself if it has none.
    static func windowAppeared(_ store: ProjectStore, url: URL?) {
        if let url { show(url, in: store) }
        guard !launched else { return }
        launched = true
        var list = launchList()
        if let url { list.removeAll { key($0) == key(url) } }
        if url == nil, !list.isEmpty { show(list.removeFirst(), in: store) }
        DispatchQueue.main.async { for u in list { openWindow?(u) } }     // once the menu bar is up
    }

    private static func launchList() -> [URL] {
        let d = UserDefaults.standard, fm = FileManager.default
        if let path = d.string(forKey: "LeafOpenProject") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            afterOpen[key(url)] = { s in
                if d.bool(forKey: "LeafTypesetOnOpen") { s.compile() }
                if d.integer(forKey: "LeafJumpToLine") > 0 { s.jumpToLine = d.integer(forKey: "LeafJumpToLine") }
            }
            return [url]
        }
        func isFolder(_ u: URL) -> Bool {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue
        }
        let saved = savedWindows().map { URL(fileURLWithPath: $0) }.filter(isFolder)
        if !saved.isEmpty { return saved }
        return RecentProjects.shared.urls.first.map { [$0] } ?? []
    }

    // MARK: Bookkeeping

    static func didOpen(_ store: ProjectStore, _ url: URL, replacing old: URL?) {
        entries.removeAll { $0.entry.store == nil || $0.entry.store === store }
        entries.append((key(url), Entry(store)))
        if remembersLast { RecentProjects.shared.add(url) }
        persist()
    }

    static func didClose(_ store: ProjectStore) {
        entries.removeAll { $0.entry.store == nil || $0.entry.store === store }
        persist()
    }

    private static func persist() {
        guard !scripted, !quitting else { return }
        saveWindows(entries.map(\.key))
    }
}

/// File ▸ Open Recent: the projects opened last, newest first (at most 10), that still exist.
@MainActor
final class RecentProjects: ObservableObject {
    static let shared = RecentProjects()
    private static let key = "recentProjects"

    @Published private(set) var urls: [URL]

    private init() {
        let d = UserDefaults.standard
        // Earlier builds kept only the last project.
        let paths = d.stringArray(forKey: Self.key) ?? d.url(forKey: "lastProject").map { [$0.path] } ?? []
        urls = paths.map { URL(fileURLWithPath: $0) }.filter {
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &dir) && dir.boolValue
        }
    }

    func add(_ url: URL) { save(Array(([url] + urls.filter { Projects.key($0) != Projects.key(url) }).prefix(10))) }
    func clear() { save([]) }

    private func save(_ new: [URL]) {
        urls = new
        UserDefaults.standard.set(new.map(\.path), forKey: Self.key)
    }
}

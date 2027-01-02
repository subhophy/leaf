import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Whether a double-click in Finder opens `.tex` files in Leaf. Leaf suggests it once, and Settings can do it later.
@MainActor
final class DefaultApp: ObservableObject {
    static let shared = DefaultApp()
    private static let askedKey = "suggestedDefaultApp"

    /// The app that opens them now; nil if none does.
    @Published private(set) var current: URL?
    private let observers = Observers()

    /// The ending of the files this copy of Leaf offers to be the default app for: the first that its Info.plist ranks
    /// so. None for Leaf Experimental, for `swift run`, or while macOS runs a download from a passing place.
    let ending: String? = {
        guard !Bundle.main.bundlePath.contains("/AppTranslocation/") else { return nil }
        let kinds = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        return kinds.first { $0["LSHandlerRank"] as? String == "Default" }
            .flatMap { ($0["CFBundleTypeExtensions"] as? [String])?.first }
    }()
    private var type: UTType? { ending.flatMap { UTType(filenameExtension: $0) } }

    var isLeaf: Bool { current.flatMap(Bundle.init(url:))?.bundleIdentifier == Bundle.main.bundleIdentifier }
    var currentName: String? { current.map { FileManager.default.displayName(atPath: $0.path) } }

    private init() {
        refresh()
        observers.observe(NSApplication.didBecomeActiveNotification) { [weak self] _ in self?.refresh() }   // Finder can change it too
    }

    private func refresh() { current = type.flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } }

    func makeLeaf() {
        guard let type else { return }
        Task {
            do { try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) }
            catch CocoaError.userCancelled {}           // macOS asked as well, and the answer was no
            catch { NSAlert(error: error).runModal() }
            refresh()
        }
    }

    /// Suggest it, on a project's window, unless Leaf has before.
    func suggest(on store: ProjectStore) {
        guard let ending, Projects.remembersLast, !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))     // the project first
            refresh()
            guard !isLeaf, let window = store.window, window.isVisible, window.attachedSheet == nil,
                  !UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
            UserDefaults.standard.set(true, forKey: Self.askedKey)
            let ask = NSAlert()
            ask.messageText = "Open .\(ending) files with Leaf?"
            ask.informativeText = "A double-click in Finder will then open them here"
                + (currentName.map { ", not in \($0)" } ?? "") + ". You can change this later in Leaf's settings."
            ask.addButton(withTitle: "Use Leaf")
            ask.addButton(withTitle: "Not Now")
            if await ask.beginSheetModal(for: window) == .alertFirstButtonReturn { makeLeaf() }
        }
    }
}

/// Settings: which app opens `.tex` files, and a button to make it Leaf.
struct DefaultAppRow: View {
    @ObservedObject private var app = DefaultApp.shared
    var body: some View {
        if let ending = app.ending {
            LabeledContent("Open .\(ending) files with") {
                HStack {
                    Text(app.currentName ?? "No app").foregroundStyle(.secondary)
                    if !app.isLeaf { Button("Use Leaf") { app.makeLeaf() } }
                }
            }
        }
    }
}

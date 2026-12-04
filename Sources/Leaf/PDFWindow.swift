import AppKit
import SwiftUI

/// The PDF in a window of its own, for the Separate Windows layout: the project's PDF on the same
/// background and look as its editor window, under a plain title bar. ⌘-click jumps to the source
/// in the editor window, and the menus act on the project from here too. Closing this window keeps
/// the layout: typesetting (⌘B) or choosing Separate Windows again brings it back. Closing the
/// project window closes this one.
struct PDFWindow: View {
    static let id = "pdf"
    /// The project folder, as for project windows.
    let url: URL?

    var body: some View {
        if let url, let store = Projects.store(for: url) {
            PDFWindowContent(store: store)
        } else {
            // The project is no longer open (e.g. a window SwiftUI brought back on its own).
            Color.clear.frame(width: 1, height: 1).background(CloseOnAppear())
        }
    }
}

private struct PDFWindowContent: View {
    @ObservedObject var store: ProjectStore
    private var settings: LookSettings
    @State private var bar: CGFloat = 0

    init(store: ProjectStore) {
        _store = ObservedObject(wrappedValue: store)
        settings = LookSettings(prefs: store.look)
    }

    var body: some View {
        let look = settings.look
        PDFPreview(url: store.pdfURL, revision: store.pdfRevision, highlight: store.pdfHighlight,
                   underTitlebar: true,
                   onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2); store.focus() })
            .padding(.bottom, 6)
            .overlay {
                if store.pdfURL == nil { Text("Press ⌘B to typeset").foregroundStyle(.tertiary) }
            }
            .ignoresSafeArea(.container, edges: .top)
            .modifier(TitlebarFade())
            // The title bar moves the window, as the editor's does.
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: max(bar, 28))
                    .background(TitlebarDragArea())
                    .ignoresSafeArea(.container, edges: .top)
            }
            .background { PaneBackground(look: look).ignoresSafeArea() }
            .frame(minWidth: 360, minHeight: 400)
            .background(WindowClearBackground(look: look))
            .background(PDFWindowHooks(store: store))
            // As on the project window: without it SwiftUI keeps this title bar solid.
            .transparentToolbar()
            .background(TitlebarClear())
            .background(TitlebarHeight(height: $bar))
            .preferredColorScheme(look.colorScheme)
            .navigationTitle(store.pdfURL?.lastPathComponent ?? store.root?.lastPathComponent ?? "PDF")
            .focusedSceneObject(store)                      // ⌘B and the other menus act on the project
    }
}

/// Ties the window to its project: the store knows it (to close it with the project window or
/// when the layout changes, and to bring it back on typesetting after it was closed), and it
/// keeps its place per project.
private struct PDFWindowHooks: NSViewRepresentable {
    let store: ProjectStore

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ v: NSView, context: Context) {
        let store = self.store, c = context.coordinator
        DispatchQueue.main.async {
            guard let w = v.window, c.window !== w else { return }
            c.window = w
            w.isRestorable = false                      // Leaf reopens it itself, from the layout
            store.pdfWindow = w
            // Leaf opened the window, or brought it back from the Dock: typing goes on in the
            // editor, with the PDF window in front of it, in view. (AppKit makes a new or
            // restored window key first, so the keyboard goes back once it has.)
            let shown = { [weak store, weak w] in
                guard let store, store.refocusEditorAfterPDFWindow else { return }
                store.refocusEditorAfterPDFWindow = false
                DispatchQueue.main.async {
                    w?.orderFront(nil)
                    store.window?.makeKey()
                }
            }
            shown()
            if let root = store.root, Projects.remembersLast {
                let name = "PDF " + Projects.key(root)
                if !w.setFrameUsingName(name) {
                    // Beside the project window, the height of it.
                    if let main = store.window {
                        let f = main.frame
                        w.setFrame(NSRect(x: f.maxX + 8, y: f.minY, width: min(720, f.width * 0.6), height: f.height),
                                   display: true)
                    }
                }
                w.setFrameAutosaveName(name)
            }
            let nc = NotificationCenter.default
            c.tokens = [
                nc.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak store, weak w] _ in
                    MainActor.assumeIsolated {
                        guard let store, let w else { return }
                        if store.pdfWindow === w { store.pdfWindow = nil }
                    }
                },
                nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: w, queue: .main) { _ in
                    MainActor.assumeIsolated { shown() }
                },
            ]
        }
    }

    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) {
        coordinator.tokens.forEach(NotificationCenter.default.removeObserver)
        coordinator.tokens = []
    }

    final class Coordinator {
        weak var window: NSWindow?
        var tokens: [NSObjectProtocol] = []
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Closes its window as soon as it appears.
private struct CloseOnAppear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { v.window?.close() }
    }
}

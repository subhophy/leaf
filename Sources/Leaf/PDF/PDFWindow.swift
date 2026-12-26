import AppKit
import SwiftUI

/// The PDF in a window of its own, for the Separate Windows layout: the project's PDF on the same
/// background and look as its editor window, with the same title bar controls as the PDF beside
/// the editor, and the view switcher. ⌘-click jumps to the source in the editor window, and the menus act on the project
/// from here too. Closing this window keeps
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
    @AppStorage(FocusMode.key) private var focus = false

    init(store: ProjectStore) {
        _store = ObservedObject(wrappedValue: store)
        settings = LookSettings(prefs: store.look)
    }

    var body: some View {
        let look = settings.look
        PDFPane(store: store, controls: store.windowPDF, colors: settings.prefs.colors,
                ground: look.palette.pdfGround, shadesPages: look.panesLikePaper,
                onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2); store.focus() })
            .modifier(StatusNotice(store: store))
            .modifier(WindowEdge(look: look, grounds: [look.palette.pdfGround]))
            .overlay(alignment: .top) { TitlebarDragBand(height: bar) }
            // The same title bar controls as the PDF beside the editor.
            .overlay(alignment: .top) {
                if !focus {
                    TitlebarStrip(height: bar) { PDFTitlebarControls(pdf: store.windowPDF).environmentObject(store) }
                }
            }
            // The view switcher too, the one control in both windows: either window can join
            // the panes again.
            .overlay(alignment: .top) {
                if !focus {
                    TitlebarHost(.centre) { LayoutSwitcher(look: settings.prefs) }
                        .frame(height: TitlebarHover.band(bar))
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            // The title over the pages, on its pill.
            .background(TitlebarBacking())
            .background { PaneBackground(look: look).ignoresSafeArea() }
            .frame(minWidth: 360, minHeight: 400)
            .background(WindowClearBackground(look: look))
            .background(PDFWindowHooks(store: store))
            // As on the project window: without it SwiftUI keeps this title bar solid.
            .transparentToolbar()
            .toolbar { TitlebarToolbar() }
            .background(TitlebarClear())
            .background(TitlebarHeight(height: $bar))
            .preferredColorScheme(look.colorScheme)
            .windowColors(of: look)
            .navigationTitle(store.pdfURL?.lastPathComponent ?? store.root?.lastPathComponent ?? "PDF")
            .windowTitle(shown: !focus)                     // no title bar on the PDF (see `PDFPane`)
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
        DispatchQueue.main.async { [weak store] in
            guard let store, let w = v.window, c.window !== w else { return }
            c.window = w
            store.pdfWindow = w
            // Beside its project, never a tab: project windows may be tabs of one another (View ▸
            // Show Tab Bar, Window ▸ Merge All Windows), their PDFs stay windows of their own.
            w.tabbingMode = .disallowed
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
                if !w.takeFrame(savedAs: name), let main = store.window {
                    // Beside the project window, the height of it: on its right where there is room,
                    // else on its left, else as far right as the screen allows (over it).
                    let f = main.frame, width = min(720, f.width * 0.6)
                    let area = (main.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
                    let x = f.maxX + 8 + width <= area.maxX ? f.maxX + 8
                        : f.minX - 8 - width >= area.minX ? f.minX - 8 - width
                        : max(area.minX, area.maxX - width)
                    w.setFrame(NSRect(x: x, y: f.minY, width: width, height: f.height), display: true)
                }
            }
            c.observers.removeAll()
            w.saveFrame(c.observers) { [weak store] in
                Projects.remembersLast ? store?.root.map { "PDF " + Projects.key($0) } : nil
            }
            c.observers.observe(NSWindow.willCloseNotification, object: w) { [weak store, weak w] _ in
                guard let store, let w else { return }
                if store.pdfWindow === w { store.pdfWindow = nil }
            }
            c.observers.observe(NSWindow.didDeminiaturizeNotification, object: w) { _ in
                shown()
            }
        }
    }

    static func dismantleNSView(_ v: NSView, coordinator: Coordinator) { coordinator.observers.removeAll() }

    final class Coordinator {
        weak var window: NSWindow?
        let observers = Observers()
    }
}

/// Closes its window as soon as it appears.
private struct CloseOnAppear: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { v.window?.close() }
    }
}

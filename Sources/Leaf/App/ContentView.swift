import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: ProjectStore
    @State private var showSyncSettings = false
    /// Each window shows or hides its sidebar on its own; a new window starts as the last one was left.
    @State private var columns: NavigationSplitViewVisibility
    /// The sidebar as it was when PDF Only was chosen, to show it again after.
    @State private var sidebarBeforePDF: NavigationSplitViewVisibility?
    /// The sidebar the split view shows: `columns`, or none in PDF Only, always changed with an
    /// animation (see `workspace`).
    @State private var shownColumns: NavigationSplitViewVisibility
    /// Whether the sidebar is on its way (the system takes 0.2 s, once it has laid the window out).
    @State private var sidebarMoves = false
    /// The title bar's height, toolbar included.
    @State private var bar: CGFloat = 0
    /// This window's look (Leaf's, with its project's view), see `LookPrefs`.
    private var settings: LookSettings

    init(look: LookPrefs) {
        settings = LookSettings(prefs: look)
        let columns: NavigationSplitViewVisibility =
            UserDefaults.standard.object(forKey: "sidebarShown") as? Bool == false ? .detailOnly : .all
        _columns = State(initialValue: columns)
        _shownColumns = State(initialValue: look.layout == .pdf ? .detailOnly : columns)
    }

    var body: some View {
        Group {
            if store.root == nil { WelcomeView() } else { workspace.frame(minWidth: leastWidth, minHeight: 560) }
        }
        .windowColors(of: settings.look)
        .background(WindowClearBackground(look: settings.look))
        // In PDF Only no file is named in the title bar (no icon or path menu), as on the PDF's window.
        .background(WindowHooks(store: store, document: settings.prefs.layout == .pdf ? nil : store.shownFile ?? store.selection ?? store.root))
        // With the toolbar see-through, the title, toolbar items and sidebar sit over the editor,
        // so the window takes the editor theme's light or dark appearance and the system colours
        // (title text, glass, vibrancy) adapt to it. "Match System" leaves it to macOS.
        .preferredColorScheme(settings.look.colorScheme)
        .sheet(isPresented: $showSyncSettings) { SyncSettingsView().environmentObject(store) }
        .sheet(isPresented: $store.showOverleafPicker) { OverleafProjectsView().environmentObject(store) }
    }

    /// The window's least width. As the sidebar comes, the system keeps the panes beside it at least this wide,
    /// past the window's end if need be, so it is lower meanwhile: 900 less the widest sidebar, and some.
    private var leastWidth: CGFloat { sidebarMoves ? 400 : 900 }

    /// The sidebar as it should be: none in PDF Only.
    private var sidebar: NavigationSplitViewVisibility { settings.prefs.layout == .pdf ? .detailOnly : columns }

    /// Brings the sidebar to that, once it has done moving: turned round on its way, the system has it jump to its
    /// end, and forget its width.
    private func showSidebar() {
        guard shownColumns != sidebar, !sidebarMoves else { return }
        sidebarMoves = true
        withAnimation(PaneSlide.animation) { shownColumns = sidebar }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { sidebarMoves = false; showSidebar() }
    }

    private var workspace: some View {
        let look = settings.look
        let layout = settings.prefs.layout
        // PDF Only looks like the PDF's own window (see `PDFWindow`): no sidebar or sidebar
        // button, the PDF's name as the title and the PDF's controls in the title bar. The
        // sidebar is only kept out meanwhile: leaving PDF Only shows it again if it was shown.
        let pdfOnly = layout == .pdf
        return NavigationSplitView(columnVisibility: $shownColumns) {
            Sidebar(outline: store.outline, palette: look.palette)
                .background {      // a textured paper, lighter, up under the traffic lights too
                    if look.palette.grain {
                        PaperSurface(palette: look.palette, opaque: false, strength: 0.5).ignoresSafeArea()
                    }
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 480)
        } detail: {
            // Both panes always exist; the layout only hides one (see `SplitPane`), so switching
            // keeps the caret, scroll and undo in the editor and the page and zoom in the PDF. As
            // the panes change, the page zooms with its pane, as in Preview; the text rewraps once.
            SplitPane(showLeft: layout.showsEditor, showRight: layout.showsPDF, sidebar: sidebar != .detailOnly,
                      live: [false, true]) {
                EditorView(text: store.text, revision: store.textRevision, document: store.selection,
                           onEdit: store.edited,
                           places: store.places,
                           connect: store.connect,
                           jumpToLine: $store.jumpToLine,
                           palette: look.palette,
                           font: settings.prefs.font,
                           fontWeight: settings.prefs.fontWeight,
                           fontSize: CGFloat(settings.prefs.fontSize),
                           margin: CGFloat(settings.prefs.margin),
                           aids: settings.prefs.aids,
                           translucent: look.isClear,
                           onCommandClick: { store.forwardSearch(line: $0) },
                           onCaret: store.outline.caretMoved,
                           issues: store.issues(in: store.selection),
                           shownIssue: $store.shownIssue,
                           issueCard: { issue, line, close in
                               AnyView(IssueCard(issue: issue, line: line, find: store.fixes, applyElsewhere: store.apply, close: close)
                                           .environment(\.signals, look.palette.signals))
                           },
                           todos: store.todos(in: store.selection),
                           todoSetup: store.todos.setup,
                           shownTodo: $store.shownTodo,
                           todoCard: { todo, close in
                               AnyView(TodoCard(todo: todo, list: store.todos,
                                                setShown: { close(); store.setShown(todo, $0) },
                                                resolve: { close(); store.resolve(todo) })
                                           .environment(\.signals, look.palette.signals))
                           },
                           reviewing: store.sync.live.reviewing,
                           reviewsBeside: settings.prefs.reviewsBeside,
                           edits: $store.todoEdits,
                           names: store.names,
                           root: store.root,
                           mainFile: store.mainFile)
                .opacity(store.shownFile == nil ? 1 : 0)
                .overlay {
                    if let file = store.shownFile {
                        FileView(url: file, revision: store.shownFileRevision, places: store.places, controls: store.filePDF,
                                 pageShade: look.pageShade, besidePDF: layout.showsEditor && layout.showsPDF)
                    }
                }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it,
                // sharp (the scroll view makes room for it at the top, so nothing starts hidden),
                // and the bar's controls float over it on glass, as over pages.
                .ignoresSafeArea(.container, edges: .top)
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                PDFPane(store: store, controls: store.panePDF, colors: settings.prefs.colors, pageShade: look.pageShade,
                        besideEditor: layout.showsEditor && layout.showsPDF,
                        onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2) })
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            .modifier(StatusNotice(store: store))
            .modifier(WindowEdge(look: look))
            // The view switcher, over the panes it switches: centred over the first (the editor, in
            // Editor and PDF), never across the edge between them (`TitlebarHost`), so it moves
            // with the sidebar and the divider.
            .overlay(alignment: .top) {
                TitlebarHost(.centre, of: ObjectIdentifier(settings.prefs)) { LayoutSwitcher(look: settings.prefs) }
                    .frame(height: TitlebarHover.band(bar))
                    .ignoresSafeArea(.container, edges: .top)
            }
            // The window's controls end its title bar, over the last pane, the PDF's zoom and page over its middle.
            .overlay(alignment: .top) {
                TitlebarStrip(placement: .middle, height: bar, inputs: [layout, ObjectIdentifier(store)] as [AnyHashable]) {
                    PDFNavigation(pdf: store.panePDF, shown: layout.showsPDF).environmentObject(store)
                }
            }
            .overlay(alignment: .top) {
                TitlebarStrip(height: bar, inputs: [layout, ObjectIdentifier(store)] as [AnyHashable]) {
                    WindowTitlebarControls(layout: layout).environmentObject(store)
                }
            }
            .overlay(alignment: .top) {
                TitlebarStrip(placement: .end, height: bar, inputs: ObjectIdentifier(store)) {
                    TypesetControls().environmentObject(store)
                }
            }
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a line on it.
            .background { PaneBackground(look: look).ignoresSafeArea() }
        }
        // One title bar for the window: the sync status and the appearance menu after the file's
        // name, the view switcher over the panes (above), and the actions at the end (in the panes).
        .overlay(alignment: .top) { TitlebarDragBand(height: bar) }
        .overlay(alignment: .top) {
            // The title and the status are over the first pane, on one pill, and the sidebar
            // button on its own (`TitlebarBacking`).
            TitlebarHost(.afterTitle, of: ObjectIdentifier(store)) {
                SyncBadge(onOpenSettings: { showSyncSettings = true }).environmentObject(store)
            }
            .background(TitlebarBacking())
            .frame(height: TitlebarHover.band(bar))
            .ignoresSafeArea(.container, edges: .top)
        }
        // The appearance menu after them, on its own pill.
        .overlay(alignment: .top) {
            TitlebarHost(.besideTitle, of: [ObjectIdentifier(settings.prefs), ObjectIdentifier(store)]) { AppearanceMenu(look: settings.prefs, reviewing: store.sync.live.reviewing) }
                .frame(height: TitlebarHover.band(bar))
                .ignoresSafeArea(.container, edges: .top)
        }
        .transparentToolbar()
        // The sidebar button: Leaf's own, on a pill like the other title bar controls (the system's
        // has Liquid Glass, and is taken off in `Sidebar`), and none in PDF Only.
        .toolbar { TitlebarToolbar(columns: pdfOnly ? nil : $columns) }
        .focusedSceneValue(\.sidebarColumns, pdfOnly ? nil : $columns)
        .background(TitlebarClear())
        .background(TitlebarHeight(height: $bar))
        .navigationTitle(pdfOnly ? (store.pdfURL?.lastPathComponent ?? store.root?.lastPathComponent ?? "PDF")
                                 : ((store.shownFile ?? store.selection)?.lastPathComponent ?? store.root?.lastPathComponent ?? "Leaf"))
        .onChange(of: columns) { _, c in UserDefaults.standard.set(c != .detailOnly, forKey: "sidebarShown") }
        // The sidebar comes and goes only with an animation, whatever changed it (a view without
        // one, say): unanimated, AppKit widens the window by the sidebar instead of narrowing the
        // panes. What the split view itself changes (a drag) is the window's own choice.
        .onChange(of: sidebar) { showSidebar() }
        .onChange(of: shownColumns) { _, s in if !pdfOnly { columns = s } }
        // Separate Windows: the PDF gets its own window, which comes and goes with the layout.
        .onChange(of: layout, initial: true) { _, l in
            if l == .windows {
                // The one kept from before at once; a new one once the panes have moved: making it takes longer than a
                // frame, and held them up. (They start after this very update, which takes a while of its own.)
                DispatchQueue.main.async {
                    DispatchQueue.main.asyncAfter(deadline: .now() + (store.pdfWindow == nil ? PaneSlide.duration : 0)) {
                        if store.look.layout == .windows { store.openPDFWindow() }
                    }
                }
            } else {
                store.hidePDFWindow()
            }
            if l == .pdf {
                if sidebarBeforePDF == nil { sidebarBeforePDF = columns }
            } else if let c = sidebarBeforePDF {
                // The split view may still report the sidebar it hid for PDF Only, as its animation
                // ends; once the window has settled, show the sidebar as it was.
                columns = c
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    guard settings.prefs.layout != .pdf, let c = sidebarBeforePDF else { return }
                    sidebarBeforePDF = nil
                    if columns != c { columns = c }
                }
            }
        }
        .sheet(isPresented: $store.showLog) { LogView(log: store.log) }
        .sheet(isPresented: $store.showCleanup) { CleanupSheet(cleanup: store.cleanup).environmentObject(store) }
        .sheet(isPresented: $store.showBibliography) { BibliographySheet().environmentObject(store) }
        .sheet(item: $store.lookup) { LookupSheet(query: $0).environmentObject(store) }
        .sheet(isPresented: $store.showConflicts) { ConflictSheet(sync: store.sync).environmentObject(store) }
    }
}

extension FocusedValues {
    /// The front window's sidebar columns; nil where it has no sidebar (PDF Only).
    var sidebarColumns: Binding<NavigationSplitViewVisibility>? {
        get { self[SidebarColumnsKey.self] }
        set { self[SidebarColumnsKey.self] = newValue }
    }
    private struct SidebarColumnsKey: FocusedValueKey { typealias Value = Binding<NavigationSplitViewVisibility> }
}

/// What a project window shows. Split is the default.
/// In order from the editor alone to the PDF on its own, then apart: the title bar's slider
/// (`LayoutSwitcher`), the View menu and their shortcuts all follow it.
enum PaneLayout: String, CaseIterable, Identifiable {
    case editor, split, pdf, windows
    var id: String { rawValue }
    var label: String {
        switch self {
        case .split: return "Editor and PDF"
        case .editor: return "Editor Only"
        case .pdf: return "PDF Only"
        case .windows: return "Separate Windows"
        }
    }
    /// The project window shows the editor (in Separate Windows, the PDF has its own window).
    var showsEditor: Bool { self != .pdf }
    var showsPDF: Bool { self == .split || self == .pdf }
    /// Its place in the menu, from 1: its shortcut is ⌥⌘ and that number.
    var number: Int { Self.allCases.firstIndex(of: self)! + 1 }
    var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: [.command, .option]) }
    /// Its icon on the title bar's slider (`LayoutSwitcher`).
    var symbol: String {
        switch self {
        case .editor: return "doc.plaintext"
        case .split: return "rectangle.split.2x1"
        case .pdf: return "doc.richtext"
        case .windows: return "rectangle.on.rectangle"
        }
    }
}

/// The views to choose from, with their shortcuts: the same items in the View menu and in the
/// title bar's menu. A checkmark on the window's view; choosing Separate Windows again brings
/// back a PDF window that was closed.
struct LayoutItems: View {
    var store: ProjectStore?
    @ObservedObject var look: LookPrefs

    var body: some View {
        ForEach(PaneLayout.allCases) { layout in
            Toggle(layout.label, isOn: Binding(get: { store != nil && look.layout == layout }, set: { on in
                if look.layout == layout { if layout == .windows { store?.openPDFWindow() } }
                else if on { look.layout = layout }
            }))
            .keyboardShortcut(layout.shortcut)
            .disabled(store?.root == nil)
        }
    }
}

/// The look's choices (Theme, Colors, Background, Font, Weight): the title bar's appearance menu, and
/// View ▸ Appearance, so that they are there in Focus Mode too.
struct AppearanceItems: View {
    @ObservedObject var look: LookPrefs

    var body: some View {
        let settings = LookSettings(prefs: look)
        ThemePicker(settings: settings)
        ColorsPicker(settings: settings)
        BackgroundPicker(settings: settings)
        FontPicker(settings: settings)
        FontWeightPicker(settings: settings)
    }
}

/// The title bar's appearance menu, with the one for Track Changes before it where there is one, after the title and the status, on the editor's side: it changes
/// Leaf's look, as Settings and the View menu do (see `LookPrefs`). In PDF Only it keeps that place.
/// Short of room, it leaves the bar (`TitlebarFit`); the View menu has the same choices.
struct AppearanceMenu: View {
    let look: LookPrefs
    let reviewing: Reviewing

    var body: some View {
        TitlebarFit(steps: 1) {
            TitlebarGroup {
                TrackingMenu(reviewing: reviewing)
                TitlebarMenu(help: "Appearance") { AppearanceItems(look: look) } label: {
                    TitlebarSymbol(name: "paintpalette")
                }
            }
            .titlebarForms(0...0)
        }
    }
}

/// A project's PDF, as a pane: beside the editor, or alone (PDF Only, or its own window,
/// `PDFWindow`). Its pages run up to the window's top edge, the title bar's controls floating
/// over them (`TitlebarStrip`).
struct PDFPane: View {
    @ObservedObject var store: ProjectStore
    /// This view's zoom and page, for its title bar controls.
    let controls: PDFControls
    /// Leaf's colours, for the to-do pins.
    let colors: EditorColors
    /// See `LeafPDFView.pageShade`.
    var pageShade: PageShades.Tone?
    /// The PDF shares its window with the editor (see `LeafPDFView.holdsFit`).
    var besideEditor = false
    var onCommandClick: (Int, Double, Double) -> Void
    @AppStorage(TodoPins.key) private var showsPins = true

    var body: some View {
        PDFPreview(url: store.pdfURL, revision: store.pdfRevision, places: store.places, highlight: store.pdfHighlight,
                   controls: controls, holdsFit: besideEditor, pageShade: pageShade,
                   onCommandClick: onCommandClick,
                   pins: showsPins ? store.todoPins : [], pinColor: colors.pin, onPin: { id in store.todos.item(id).map(store.reveal) })
            .overlay {
                if store.pdfURL == nil { Text("Press ⌘B to typeset").foregroundStyle(.tertiary) }
            }
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// A short notice from the project (`ProjectStore.statusMessage`) at the bottom of the window,
/// over whichever panes it shows: every window of the project shows it, so it is seen in any view.
struct StatusNotice: ViewModifier {
    @ObservedObject var store: ProjectStore

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let msg = store.statusMessage {
                    Text(msg).font(.callout)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .floatingGlass(in: Capsule())
                        .padding(12)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: store.statusMessage)
    }
}

/// A file the editor doesn't edit, in its place: an image or a PDF, in the typeset PDF's view.
struct FileView: View {
    let url: URL
    let revision: Int
    let places: Places
    @ObservedObject var controls: PDFControls
    /// See `LeafPDFView.pageShade`.
    var pageShade: PageShades.Tone?
    /// The file shares the window with the PDF, and holds its fit as the PDF does there.
    var besidePDF = false

    var body: some View {
        PDFPreview(url: url, revision: revision, places: places, controls: controls, holdsFit: besidePDF, pageShade: pageShade)
            .overlay { if controls.pageCount == 0 { Text("No preview").foregroundStyle(.tertiary) } }
    }
}

/// The PDF's groups on a title bar: after zoom and page, which stand over the PDF's middle (`PDFNavigation`), Export and
/// Present. Short of room, Export and Present, then zoom and page go into the » menu (`TitlebarFit`).
struct PDFControlGroups: View {
    static let steps = 2
    @EnvironmentObject var store: ProjectStore
    let pdf: PDFControls
    var shown = true
    @Environment(\.titlebarStep) private var step

    var body: some View {
        TitlebarDivider().titlebarForms(shown ? 0...1 : nil)
        TitlebarGroup { PDFActions() }.titlebarForms(shown ? 0...0 : nil)
        TitlebarOverflow {
            if step == 2 { PDFNavigation.items(pdf: pdf); Divider() }
            PDFActions.items(store: store)
        }
        .titlebarForms(shown ? 1...2 : nil)
    }
}

// MARK: - Log

struct LogView: View {
    let log: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(log.isEmpty ? "No log yet." : log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            Divider()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(10)
        }
        .frame(width: 720, height: 480)
    }
}

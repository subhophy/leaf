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
    /// The title bar's height, toolbar included.
    @State private var bar: CGFloat = 0
    @AppStorage(FocusMode.key) private var focus = false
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
            if store.root == nil { WelcomeView() } else { workspace.frame(minWidth: 900, minHeight: 560) }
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

    private var workspace: some View {
        let look = settings.look
        let layout = settings.prefs.layout
        // PDF Only looks like the PDF's own window (see `PDFWindow`): no sidebar or sidebar
        // button, the PDF's name as the title and the PDF's controls in the title bar. The
        // sidebar is only kept out meanwhile: leaving PDF Only shows it again if it was shown.
        let pdfOnly = layout == .pdf
        // The window's controls end its title bar, over the last pane that has one: the PDF,
        // unless Focus Mode takes its title bar off (see `PDFPane`), else the editor. Focus Mode
        // keeps only the sidebar button and the editor's own controls (Typeset): no title or
        // sync status.
        let controlsOverPDF = layout.showsPDF && !focus
        let titled = !focus
        let sidebar: NavigationSplitViewVisibility = pdfOnly ? .detailOnly : columns
        return NavigationSplitView(columnVisibility: $shownColumns) {
            Sidebar(outline: store.outline, palette: look.palette)
                .background {      // a scheme's own sidebar colour, and a textured paper, lighter,
                    ZStack {       // reaching up under the traffic lights like the sidebar itself
                        if let tint = look.palette.sidebar {
                            Color(nsColor: tint).opacity(look.isClear ? look.paneOpacity : 1)
                        }
                        if look.palette.grain { PaperSurface(palette: look.palette, opaque: false, strength: 0.5) }
                    }
                    .ignoresSafeArea()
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
                           jumpToLine: $store.jumpToLine,
                           palette: look.palette,
                           font: settings.prefs.font,
                           fontSize: CGFloat(settings.prefs.fontSize),
                           margin: CGFloat(settings.prefs.margin),
                           aids: settings.prefs.aids,
                           translucent: look.isClear,
                           onCommandClick: { store.forwardSearch(line: $0) },
                           onCaret: store.outline.caretMoved,
                           issues: store.issues(in: store.selection),
                           shownIssue: $store.shownIssue,
                           issueCard: { issue, line, close in
                               AnyView(IssueCard(issue: issue, line: line, find: store.fixes, close: close)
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
                           edits: $store.todoEdits,
                           names: store.names,
                           root: store.root,
                           mainFile: store.mainFile)
                .opacity(store.shownFile == nil ? 1 : 0)
                .overlay {
                    if let file = store.shownFile {
                        FileView(url: file, revision: store.shownFileRevision, controls: store.filePDF,
                                 ground: look.palette.pdfGround, besidePDF: layout.showsEditor && layout.showsPDF)
                    }
                }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it,
                // sharp (the scroll view makes room for it at the top, so nothing starts hidden),
                // and the bar's controls float over it on glass, as over pages.
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .top) {
                    if layout.showsEditor && !controlsOverPDF {
                        windowControls(layout)
                    }
                }
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                PDFPane(store: store, controls: store.panePDF, colors: settings.prefs.colors,
                        ground: look.palette.pdfGround, besideEditor: layout.showsEditor && layout.showsPDF,
                        onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2) }) {
                    if layout.showsPDF { windowControls(layout) }
                }
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            .modifier(StatusNotice(store: store))
            .modifier(WindowEdge(look: look))
            // The view switcher, over the panes it switches: centred over the first (the editor, in
            // Editor and PDF), never across the edge between them (`TitlebarHost`), so it moves
            // with the sidebar and the divider.
            .overlay(alignment: .top) {
                if !focus {
                    TitlebarHost(.centre) { LayoutSwitcher(look: settings.prefs) }
                        .frame(height: TitlebarHover.band(bar))
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a line on it.
            .background { PaneBackground(look: look).ignoresSafeArea() }
        }
        // One title bar for the window: the sync status after the file's name, the view switcher
        // over the panes (above), and the actions at the end (in the panes).
        .overlay(alignment: .top) { TitlebarDragBand(height: bar) }
        .overlay(alignment: .top) {
            // The title and the status are over the first pane, on one pill, and the sidebar
            // button on its own (`TitlebarBacking`).
            TitlebarHost(.afterTitle) {
                if titled { SyncBadge(onOpenSettings: { showSyncSettings = true }).environmentObject(store) }
            }
            .background(TitlebarBacking())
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
        .navigationSubtitle(!pdfOnly && store.shownFile == nil && store.dirty ? "Edited" : "")
        .windowTitle(shown: titled)
        .onChange(of: columns) { _, c in UserDefaults.standard.set(c != .detailOnly, forKey: "sidebarShown") }
        // The sidebar comes and goes only with an animation, whatever changed it (a view without
        // one, say): unanimated, AppKit widens the window by the sidebar instead of narrowing the
        // panes. What the split view itself changes (a drag) is the window's own choice.
        .onChange(of: sidebar) { _, s in
            if shownColumns != s { withAnimation(PaneSlide.animation) { shownColumns = s } }
        }
        .onChange(of: shownColumns) { _, s in if !pdfOnly { columns = s } }
        // Separate Windows: the PDF gets its own window, opened now and closed with the layout.
        .onChange(of: layout, initial: true) { _, l in
            if l == .windows { store.openPDFWindow() } else { store.closePDFWindow() }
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
        .sheet(isPresented: $store.showConflicts) { ConflictSheet(sync: store.sync).environmentObject(store) }
    }

    /// The window's title bar actions, at the end of the pane that ends the title bar.
    private func windowControls(_ layout: PaneLayout) -> some View {
        TitlebarStrip(height: bar) {
            WindowTitlebarControls(settings: settings, layout: layout).environmentObject(store)
        }
    }
}

/// Every Leaf window's toolbar: one item, the sidebar button where the window has a sidebar
/// (`columns`), else an invisible placeholder. The toolbar gives every title bar the same
/// (unified) height, and keeping its one item through every change of view means SwiftUI never
/// takes its toolbar off or puts it back; nothing but SwiftUI may set a window's toolbar.
/// The button is Leaf's own, on a pill like the other title bar controls (the system's has Liquid
/// Glass, and is taken off in `Sidebar`).
struct TitlebarToolbar: ToolbarContent {
    var columns: Binding<NavigationSplitViewVisibility>?

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            // The button comes back at once, in place: not carried along by the animation of the
            // change that brings it (PDF Only to another view, with the sidebar sliding in).
            Group {
                if let columns {
                    SidebarButton(columns: columns)
                } else {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
            .transaction { $0.animation = nil }
        }
    }
}

/// The sidebar button, on its own pill, with room after it so the title's pill never touches
/// it (`TitlebarBacking.Room`).
private struct SidebarButton: View {
    let columns: Binding<NavigationSplitViewVisibility>
    @StateObject private var room = TitlebarBacking.Room()

    var body: some View {
        TitlebarGroup(pill: false) {                  // on `TitlebarBacking`'s
            Button { SidebarToggle.toggle(columns) } label: {
                TitlebarSymbol(name: "sidebar.left")
            }
            .titlebarHelp(SidebarToggle.name(columns))
        }
        .background(TitlebarBacking.Mark(room: room))
        .padding(.trailing, room.after)
    }
}

/// Showing or hiding a window's sidebar, from its button or the View menu alike: always through
/// its columns, with the panes' own motion, so the split view knows from the start where the
/// panes end (`PaneSlide`) and the title bar's controls head straight there.
enum SidebarToggle {
    static func toggle(_ columns: Binding<NavigationSplitViewVisibility>) {
        withAnimation(PaneSlide.animation) { columns.wrappedValue = columns.wrappedValue == .detailOnly ? .all : .detailOnly }
    }

    static func name(_ columns: Binding<NavigationSplitViewVisibility>?) -> String {
        columns?.wrappedValue == .detailOnly ? "Show Sidebar" : "Hide Sidebar"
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

/// View ▸ Appearance: the title bar's palette menu (Theme, Colors, Background, Font), so that it
/// is there in Focus Mode too.
struct AppearanceItems: View {
    @ObservedObject var look: LookPrefs

    var body: some View {
        let settings = LookSettings(prefs: look)
        Menu("Appearance") {
            ThemePicker(settings: settings)
            ColorsPicker(settings: settings)
            BackgroundPicker(settings: settings)
            FontPicker(settings: settings)
        }
    }
}

/// The switcher in the middle of the title bar: a slider of the four views (Editor Only,
/// Editor and PDF, PDF Only, Separate Windows), the window's view lit by a thumb that slides to
/// the one chosen, or dragged along it. Short of room, the slider leaves the bar (`TitlebarFit`); the View menu has every view.
struct LayoutSwitcher: View {
    @ObservedObject var look: LookPrefs
    /// Where a drag holds the thumb (its leading edge), while the thumb is dragged.
    @State private var dragged: CGFloat?

    private static let cell = TitlebarHover.size.width
    private static let views = PaneLayout.allCases

    /// Where the thumb rests on `layout`.
    private static func rest(_ layout: PaneLayout) -> CGFloat { CGFloat(layout.number - 1) * cell }

    /// Where the thumb is (its leading edge).
    private var thumb: CGFloat { dragged ?? Self.rest(look.layout) }

    /// The view nearest the thumb.
    private var nearest: PaneLayout {
        Self.views[min(max(Int((thumb / Self.cell).rounded()), 0), Self.views.count - 1)]
    }

    var body: some View {
        TitlebarFit(steps: 1) { step in
            if step == 0 {
                HStack(spacing: 0) {
                    ForEach(PaneLayout.allCases) { segment($0) }
                }
                // One thumb, always under the icons, moved (not swapped) to the view chosen, or
                // following the pointer while dragged.
                .background(alignment: .leading) {
                    Thumb().padding(.leading, thumb)
                }
                // Dragged, the thumb follows the pointer (from where it was, if the drag began on
                // it; else centred under it) and the view changes where it is let go, as a
                // switch's does. A click still goes to the icon under it.
                .simultaneousGesture(DragGesture(minimumDistance: 4)
                    .onChanged { drag in
                        let rest = Self.rest(look.layout)
                        let x = (rest...rest + Self.cell).contains(drag.startLocation.x)
                            ? rest + drag.translation.width : drag.location.x - Self.cell / 2
                        dragged = min(max(x, 0), Self.rest(.windows))
                    }
                    .onEnded { _ in
                        let chosen = nearest
                        withAnimation(Self.slide) {
                            dragged = nil
                            look.layout = chosen
                        }
                    })
                .modifier(TitlebarGlass(fadesInk: false))      // the icons fade one by one, off the thumb
                .animation(Self.slide, value: look.layout)
            }
        }
    }

    private static let slide = Animation.snappy(duration: 0.25)

    private func segment(_ layout: PaneLayout) -> some View {
        Button { look.layout = layout } label: {
            // All four are outlined sheets (`TitlebarHover.outlineScale`), in the bar's ink (faded
            // in an inactive window); in the thumb's ink just where the thumb lies under it,
            // wherever the thumb is.
            let icon = TitlebarSymbol(name: layout.symbol)
                .frame(width: Self.cell, height: TitlebarHover.size.height)
            icon.modifier(TitlebarInk.Fade()).overlay {
                icon.modifier(Thumb.Ink())
                    .mask(alignment: .leading) { Thumb(shape: true).offset(x: thumb - Self.rest(layout)) }
            }
        }
        .buttonStyle(TitlebarButtonStyle())
        .titlebarHelp("\(layout.label) (⌥⌘\(layout.number))")
        .accessibilityLabel(layout.label)
        .accessibilityAddTraits(look.layout == layout ? .isSelected : [])
    }

    /// The thumb's inset in the slider's pill.
    private static let thumbInset: CGFloat = 3

    /// The thumb: the theme's accent (over a page, its light twin's, `TitlebarTone`), the icons
    /// white over it. In an inactive window, as macOS drops the accent there, the bar's faded ink
    /// (`TitlebarInk.fade`), the icon over it in the window's ground: never faded itself, so the
    /// view chosen stays as clear as in a key window. One cell wide, inset in it.
    private struct Thumb: View {
        /// Just its shape, opaque (to mask the icons over it by), whatever its colour.
        var shape = false
        @Environment(\.signals) private var signals
        @Environment(\.controlActiveState) private var state
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            Capsule()
                .fill(shape ? .black : state == .inactive ? Color.primary.opacity(TitlebarInk.fade(scheme)) : Color(nsColor: signals.accent))
                .padding(LayoutSwitcher.thumbInset)
                .frame(width: LayoutSwitcher.cell, height: TitlebarHover.size.height)
        }

        /// The ink of an icon over the thumb.
        struct Ink: ViewModifier {
            @Environment(\.controlActiveState) private var state
            func body(content: Content) -> some View {
                content.foregroundStyle(state == .inactive ? Color(nsColor: .windowBackgroundColor) : .white)
            }
        }
    }
}

/// A project's PDF, as a pane: beside the editor, or alone (PDF Only, or its own window,
/// `PDFWindow`). At rest its pages start below its part of the title bar, with `titlebar`
/// (controls in a `TitlebarStrip`) on it. Scrolled, the pages run up to the window's top edge,
/// all shown, and the controls float over them on glass (`TitlebarStrip.floating`), back on the
/// plain bar once the pages are at the top again. In Focus Mode the PDF has no title bar: its
/// pages reach the window's top edge, and nothing is drawn over them.
struct PDFPane<Titlebar: View>: View {
    @ObservedObject var store: ProjectStore
    /// This view's zoom and page, for its title bar controls.
    let controls: PDFControls
    /// Leaf's colours, for the to-do pins.
    let colors: EditorColors
    /// What the pages lie on, when not the window's paper (`EditorPalette.pdfGround`).
    var ground: NSColor?
    /// The PDF shares its window with the editor (see `LeafPDFView.holdsFit`).
    var besideEditor = false
    var onCommandClick: (Int, Double, Double) -> Void
    @ViewBuilder var titlebar: Titlebar
    @AppStorage(FocusMode.key) private var focus = false
    @AppStorage(TodoPins.key) private var showsPins = true

    var body: some View {
        PDFPreview(url: store.pdfURL, revision: store.pdfRevision, highlight: store.pdfHighlight,
                   controls: controls, underTitlebar: !focus, holdsFit: besideEditor, onCommandClick: onCommandClick,
                   pins: showsPins ? store.todoPins : [], pinColor: colors.pin, onPin: { id in store.todos.item(id).map(store.reveal) })
            .background { if let ground { Color(nsColor: ground) } }
            .overlay {
                if store.pdfURL == nil { Text("Press ⌘B to typeset").foregroundStyle(.tertiary) }
            }
            .ignoresSafeArea(.container, edges: .top)
            .overlay(alignment: .top) {
                if !focus { titlebar }
            }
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
    @ObservedObject var controls: PDFControls
    /// What the pages lie on, as the PDF's do (`PDFPane.ground`).
    var ground: NSColor?
    /// The file shares the window with the PDF, and holds its fit as the PDF does there.
    var besidePDF = false

    var body: some View {
        PDFPreview(url: url, revision: revision, controls: controls, holdsFit: besidePDF)
            .background { if let ground { Color(nsColor: ground) } }
            .overlay { if controls.pageCount == 0 { Text("No preview").foregroundStyle(.tertiary) } }
    }
}

/// Focus Mode (View menu): the editor's title bar keeps only the title, its sync status, and
/// Typeset with its issues; the sidebar button, the view switcher and the window's controls step
/// aside, and the PDF has no title bar at all (see `PDFPane`), in every view. Everything they do
/// stays in the menu bar.
enum FocusMode {
    static let key = "titlebarFocus"
}

/// The project window's title bar actions, at its end: the PDF's zoom, page, Export and Present
/// (when the window shows the PDF), the appearance, then Typeset (only Typeset in `FocusMode`).
/// The appearance menu changes Leaf's look, as Settings and the View menu do (see `LookPrefs`);
/// the rest is in the menu bar and Settings. Short of room, the appearance, then Export and
/// Present, then zoom and page go into the » menu (`TitlebarFit`); Typeset stays.
struct WindowTitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    var settings: LookSettings
    var layout: PaneLayout
    @AppStorage(FocusMode.key) private var focus = false

    var body: some View {
        TitlebarFit(steps: focus ? 0 : 3) { gone in
            let navigation = layout.showsPDF && !focus && gone < 3,
                actions = !focus && gone < 2, appearance = !focus && gone < 1
            if navigation {
                PDFNavigation(pdf: store.panePDF)
                TitlebarDivider()
            }
            if actions {
                TitlebarGroup {
                    // The PDF's own controls only where the PDF is: in Separate Windows they are
                    // in its window (and the File and View menus), not repeated here.
                    if layout.showsPDF { PDFActions() }
                    if appearance {
                        TitlebarMenu(help: "Appearance") { appearanceItems } label: {
                            TitlebarSymbol(name: "paintpalette")
                        }
                    }
                }
                TitlebarDivider()
            }
            if !focus && gone > 0 {
                TitlebarOverflow {
                    if !navigation && layout.showsPDF { PDFNavigation.items(pdf: store.panePDF); Divider() }
                    if !actions && layout.showsPDF { PDFActions.items(store: store); Divider() }
                    Menu("Appearance") { appearanceItems }
                }
                TitlebarDivider()
            }
            typeset
        }
    }

    @ViewBuilder private var appearanceItems: some View {
        ThemePicker(settings: settings)
        ColorsPicker(settings: settings)
        BackgroundPicker(settings: settings)
        FontPicker(settings: settings)
    }

    private var typeset: some View {
        TitlebarGroup {
            IssuesButton()
            typesetButton
        }
    }

    private var typesetButton: some View {
        Button { store.compile() } label: {
            // Same size typesetting or not, so nothing beside it shifts.
            ZStack {
                TitlebarSymbol(name: "play.fill").opacity(store.isCompiling ? 0 : 1)
                if store.isCompiling { ProgressView().controlSize(.small).scaleEffect(0.6) }
            }
        }
        .buttonStyle(TitlebarButtonStyle())
        .titlebarHelp("Typeset (⌘B)")
        .disabled(store.mainFile == nil)
    }
}

/// The PDF's controls in the PDF's own window: zoom and page, then Export and Present. Short of
/// room, Export and Present, then zoom and page go into the » menu (`TitlebarFit`).
struct PDFTitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls

    var body: some View {
        TitlebarFit(steps: 2) { gone in
            if gone < 2 { PDFNavigation(pdf: pdf) }
            if gone == 0 {
                TitlebarDivider()
                TitlebarGroup { PDFActions() }
            } else {
                if gone == 2 { TitlebarDivider() }
                TitlebarOverflow {
                    if gone == 2 { PDFNavigation.items(pdf: pdf); Divider() }
                    PDFActions.items(store: store)
                }
            }
        }
    }
}

/// Zoom out, zoom to fit and zoom in, then the page in view (a field to go to another).
struct PDFNavigation: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls

    var body: some View {
        TitlebarGroup {
            Group {
                PDFActions.button("minus.magnifyingglass", "Zoom Out (⌥⌘−)") { pdf.zoom(in: false) }
                PDFActions.button(PDFActions.fitSymbol, "Zoom to Fit (⌥⌘0)") { pdf.zoomToFit() }
                PDFActions.button("plus.magnifyingglass", "Zoom In (⌥⌘+)") { pdf.zoom(in: true) }
            }
            .disabled(store.pdfURL == nil)
            if pdf.pageCount > 0 { PageField(pdf: pdf) }
        }
    }

    /// The same, as menu items (a row's » menu).
    @ViewBuilder static func items(pdf: PDFControls) -> some View {
        Group {
            Button("Zoom In", systemImage: "plus.magnifyingglass") { pdf.zoom(in: true) }
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { pdf.zoom(in: false) }
            Button("Zoom to Fit", systemImage: PDFActions.fitSymbol) { pdf.zoomToFit() }
            Button("Go to Page…") { pdf.askForPage() }
        }
        .disabled(pdf.pageCount == 0)
    }
}

/// Export (the PDF or the whole project) and Present PDF.
struct PDFActions: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        TitlebarMenu(help: "Export") {
            Button("Export PDF…") { store.exportPDF() }.disabled(store.typesetPDF == nil)
            Button("Export Project…") { store.exportProject() }
        } label: { TitlebarSymbol(name: Self.exportSymbol) }
        .disabled(store.root == nil)
        Self.button(Self.presentSymbol, "Present PDF (⌥⌘P)") { store.presentPDF() }
            .disabled(store.pdfURL == nil)
    }

    static let exportSymbol = "arrow.down.doc"
    static let presentSymbol = "rectangle.inset.filled.and.person.filled"
    static let fitSymbol = "arrow.left.and.right"

    static func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { TitlebarSymbol(name: symbol) }
            .buttonStyle(TitlebarButtonStyle())
            .titlebarHelp(help)
    }

    /// The same, as menu items (a row's » menu).
    @ViewBuilder static func items(store: ProjectStore) -> some View {
        Button("Export PDF…", systemImage: exportSymbol) { store.exportPDF() }.disabled(store.typesetPDF == nil)
        Button("Export Project…", systemImage: "archivebox") { store.exportProject() }.disabled(store.root == nil)
        Button("Present PDF", systemImage: presentSymbol) { store.presentPDF() }.disabled(store.pdfURL == nil)
    }
}

/// The page in view, as in Preview: its number is a field, and typing a number there (Return)
/// goes to that page; Escape or clicking away puts back the page in view.
private struct PageField: View {
    @ObservedObject var pdf: PDFControls
    @State private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        // One unit, "22 of 44": "of" close to the box, and as far from the total as the number
        // sits inside its box. An icon's room after the zoom icon, a text's inset at the pill's end.
        HStack(spacing: Self.gap) {
            TextField("Page", text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .focused($editing)
                .frame(width: CGFloat(max(2, String(pdf.pageCount).count)) * 9 + 4)
                .padding(.vertical, 3)
                .padding(.horizontal, Self.pad)
                .background(.primary.opacity(editing ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 6))
                .onSubmit {
                    if let n = Int(text.trimmingCharacters(in: .whitespaces)) {
                        pdf.show(pageIndex: min(max(n, 1), pdf.pageCount) - 1)
                    }
                    editing = false
                }
                .onExitCommand { editing = false }
                .help("Go to page")
            HStack(spacing: Self.pad) {
                Text("of")
                Text("\(pdf.pageCount)")
            }
        }
        .font(.body.monospacedDigit())
        .padding(.leading, TitlebarHover.room)
        .padding(.trailing, TitlebarHover.textInset)
        .onAppear { text = "\(pdf.page)" }
        .onChange(of: pdf.page) { _, p in if !editing { text = "\(p)" } }
        .onChange(of: editing) { _, on in
            // Clicked into, the number is selected, so typing replaces it (as in Preview).
            if on { DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) } }
            else { text = "\(pdf.page)" }
        }
    }

    /// The number's room inside its box, and the total's from "of".
    private static let pad: CGFloat = 7
    /// The label's from the box.
    private static let gap: CGFloat = 5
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

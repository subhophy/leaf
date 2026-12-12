import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: ProjectStore
    @State private var showSyncSettings = false
    /// Each window shows or hides its sidebar on its own; a new window starts as the last one was left.
    @State private var columns: NavigationSplitViewVisibility =
        UserDefaults.standard.object(forKey: "sidebarShown") as? Bool == false ? .detailOnly : .all
    /// The sidebar as it was when PDF Only was chosen, to show it again after.
    @State private var sidebarBeforePDF: NavigationSplitViewVisibility?
    /// The title bar's height, toolbar included.
    @State private var bar: CGFloat = 0
    @AppStorage(FocusMode.key) private var focus = false
    /// This window's own look (its project's), see `LookPrefs`.
    private var settings: LookSettings

    init(look: LookPrefs) { settings = LookSettings(prefs: look) }

    var body: some View {
        Group {
            if store.root == nil { EmptyStateView() } else { workspace }
        }
        .frame(minWidth: 900, minHeight: 560)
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
        // unless Focus Mode takes its title bar off (see `PDFPane`), else the editor. A window
        // with no pane that has a title bar shows no title either.
        let controlsOverPDF = layout.showsPDF && !focus
        let titled = layout.showsEditor || !focus
        let sidebar = Binding(get: { pdfOnly ? .detailOnly : columns },
                              set: { if !pdfOnly { columns = $0 } })
        return NavigationSplitView(columnVisibility: sidebar) {
            Sidebar(outline: store.outline)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 480)
        } detail: {
            // Both panes always exist; the layout only hides one (see `SplitPane`), so switching
            // keeps the caret, scroll and undo in the editor and the page and zoom in the PDF.
            SplitPane(showLeft: layout.showsEditor, showRight: layout.showsPDF) {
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
                               AnyView(IssueCard(issue: issue, line: line, find: store.fixes,
                                                 showLog: { close(); store.showLog = true }, close: close))
                           },
                           names: store.names)
                .opacity(store.shownFile == nil ? 1 : 0)
                .overlay { if let file = store.shownFile { FileView(url: file, revision: store.shownFileRevision, controls: store.filePDF) } }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it (the
                // scroll view makes room for it at the top, so nothing starts hidden), hidden there
                // so the title and controls stay clear.
                .ignoresSafeArea(.container, edges: .top)
                .modifier(TitlebarEdge())
                .overlay(alignment: .top) {
                    if layout.showsEditor && !controlsOverPDF { windowControls(layout) }
                }
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                PDFPane(store: store, controls: store.panePDF,
                        onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2) }) {
                    if layout.showsPDF { windowControls(layout) }
                }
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
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            // The view switcher, centred over the panes it switches: it moves with the sidebar.
            .overlay(alignment: .top) {
                if !focus {
                    TitlebarHost(.centre) { LayoutSwitcher(store: store, look: settings.prefs) }
                        .frame(height: max(bar, 28))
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
            if titled {
                TitlebarHost(.afterTitle) {
                    SyncBadge(onOpenSettings: { showSyncSettings = true }).environmentObject(store)
                }
                .frame(height: max(bar, 28))
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .transparentToolbar()
        // The sidebar button: Leaf's own, plain like the other title bar controls (the system's
        // has Liquid Glass, and is taken off in `Sidebar`), and none in PDF Only or Focus Mode.
        .toolbar { TitlebarToolbar(columns: pdfOnly || focus ? nil : $columns) }
        .background(TitlebarClear())
        .background(TitlebarHeight(height: $bar))
        .navigationTitle(pdfOnly ? (store.pdfURL?.lastPathComponent ?? store.root?.lastPathComponent ?? "PDF")
                                 : ((store.shownFile ?? store.selection)?.lastPathComponent ?? store.root?.lastPathComponent ?? "Leaf"))
        .navigationSubtitle(!pdfOnly && store.shownFile == nil && store.dirty ? "Edited" : "")
        .windowTitle(shown: titled)
        .onChange(of: columns) { _, c in UserDefaults.standard.set(c != .detailOnly, forKey: "sidebarShown") }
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
/// The button is Leaf's own, plain like the other title bar controls (the system's has Liquid
/// Glass, and is taken off in `Sidebar`).
struct TitlebarToolbar: ToolbarContent {
    var columns: Binding<NavigationSplitViewVisibility>?

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let columns {
                Button { withAnimation { columns.wrappedValue = columns.wrappedValue == .detailOnly ? .all : .detailOnly } } label: {
                    TitlebarSymbol(name: "sidebar.left", scale: TitlebarHover.outlineScale)
                }
                .help(columns.wrappedValue == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
            } else {
                Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
            }
        }
    }
}

/// What a project window shows. Split is the default.
enum PaneLayout: String, CaseIterable, Identifiable {
    case split, editor, pdf, windows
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

/// View ▸ Appearance: the title bar's palette menu (Theme, Colors, Background, Font) for the
/// front window, so that it is there in Focus Mode too.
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

/// The switcher in the middle of the title bar: Editor Only, Editor and PDF, PDF Only, as a
/// row of glyphs with the window's view filled; every glyph has `TitlebarInk`'s colour.
/// (Separate Windows, in the View menu, selects none of them.) Short of room, it is one glyph,
/// the window's view, with the views in a menu; then it leaves the bar (`TitlebarFit`).
struct LayoutSwitcher: View {
    var store: ProjectStore?
    @ObservedObject var look: LookPrefs

    private static let shown = [PaneLayout.editor, .split, .pdf]

    var body: some View {
        TitlebarFit(steps: 2) { step in
            switch step {
            case 0:
                TitlebarGroup {
                    ForEach(Self.shown) { layout in
                        Button { look.layout = layout } label: {
                            LayoutGlyph(layout: layout, filled: look.layout == layout).frame(width: Self.cell.width, height: Self.cell.height)
                        }
                        .buttonStyle(TitlebarButtonStyle())
                        .help("\(layout.label) (⌥⌘\(layout.number))")
                    }
                }
                .animation(.snappy(duration: 0.25), value: look.layout)
            case 1:
                TitlebarMenu(help: "View") { LayoutItems(store: store, look: look) } label: {
                    let layout = Self.shown.contains(look.layout) ? look.layout : .editor
                    Image(nsImage: LayoutGlyph.image(layout, filled: layout == look.layout)).renderingMode(.template)
                        .frame(width: Self.cell.width, height: Self.cell.height)
                }
            default:
                EmptyView()
            }
        }
    }

    private static let cell = CGSize(width: TitlebarHover.size.width + 10, height: TitlebarHover.size.height)
}

/// Leaf's own glyphs for the views, one family: a sheet with the LaTeX source's braces, a sheet
/// of typeset lines, and a sheet split between the two. The window's view is `filled`, as an SF
/// Symbol's fill variant: a solid sheet with its marks cut out.
struct LayoutGlyph: View {
    let layout: PaneLayout
    var filled = false

    /// One sheet's size, a little larger than the solid icons (`TitlebarHover.outlineScale`). The
    /// split glyph is two sheets sharing a side, so each half keeps the same room around its
    /// contents as a single sheet. The shared side is one point, a touch finer than the
    /// border: a line inside the sheet reads heavier than its outline.
    private static let sheetSize = CGSize(width: (TitlebarHover.glyph.width * TitlebarHover.outlineScale * 2).rounded() / 2,
                                          height: (TitlebarHover.glyph.height * TitlebarHover.outlineScale * 2).rounded() / 2)
    private static let k = sheetSize.height / 15
    private static let stroke = 1.3 * k, divider: CGFloat = 1

    /// The shapes are a mask for one fill: drawn each in the translucent label colour, the
    /// split's divider and the border would stack where they meet, brighter than the other icons.
    var body: some View {
        shapes.hidden()
            .overlay { Rectangle().mask { shapes } }
            .accessibilityLabel(layout.label)
    }

    private var shapes: some View {
        let sheet = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        let marks = HStack(spacing: 0) {
            if layout != .pdf { braces.frame(maxWidth: .infinity) }
            if layout == .split { Rectangle().frame(width: Self.divider) }
            if layout != .editor { lines.frame(maxWidth: .infinity) }
        }
        .padding(.horizontal, Self.stroke)                // each half centred inside the border
        return ZStack {
            if filled {
                sheet.fill()
                marks.blendMode(.destinationOut)
            } else {
                marks
                sheet.strokeBorder(lineWidth: Self.stroke)
            }
        }
        .compositingGroup()
        .frame(width: layout == .split ? 2 * Self.sheetSize.width - Self.divider : Self.sheetSize.width,
               height: Self.sheetSize.height)
        .clipShape(sheet)
    }

    private var braces: some View {
        Image(systemName: "curlybraces").font(.system(size: 8 * Self.k, weight: .bold))   // a symbol: centred on its own box
    }

    /// The glyph as a template image, for a menu's label (which AppKit draws from an image).
    @MainActor static func image(_ layout: PaneLayout, filled: Bool) -> NSImage {
        let key = "\(layout.rawValue)\(filled)"
        if let i = images[key] { return i }
        let renderer = ImageRenderer(content: LayoutGlyph(layout: layout, filled: filled).foregroundStyle(.black))
        renderer.scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = true
        images[key] = image
        return image
    }
    @MainActor private static var images: [String: NSImage] = [:]

    private var lines: some View {
        VStack(alignment: .leading, spacing: 2 * Self.k) {
            ForEach(0..<3) { Capsule().frame(width: ($0 == 2 ? 4.5 : 7) * Self.k, height: Self.stroke) }
        }
    }
}

/// A project's PDF, as a pane: beside the editor, or alone (PDF Only, or its own window,
/// `PDFWindow`). Its pages scroll up under its part of the title bar, with `titlebar` (controls
/// in a `TitlebarStrip`) on it, as the text does, hidden there. In Focus Mode the PDF has no
/// title bar: its pages reach the window's top edge, all shown, and nothing is drawn over them.
struct PDFPane<Titlebar: View>: View {
    @ObservedObject var store: ProjectStore
    /// This view's zoom and page, for its title bar controls.
    let controls: PDFControls
    var onCommandClick: (Int, Double, Double) -> Void
    @ViewBuilder var titlebar: Titlebar
    @AppStorage(FocusMode.key) private var focus = false

    var body: some View {
        PDFPreview(url: store.pdfURL, revision: store.pdfRevision, highlight: store.pdfHighlight,
                   controls: controls, underTitlebar: !focus, onCommandClick: onCommandClick)
            // Keep pages off the window's bottom edge: there the system draws a light rim
            // that shows on the frosted surface but not on white paper, which made the edge
            // look notched where a page met it. Pages now end on the same glass as the rest.
            .padding(.bottom, 6)
            .overlay {
                if store.pdfURL == nil { Text("Press ⌘B to typeset").foregroundStyle(.tertiary) }
            }
            .ignoresSafeArea(.container, edges: .top)
            .modifier(TitlebarEdge(underBar: !focus))
            .overlay(alignment: .top) { if !focus { titlebar } }
    }
}

/// A file the editor doesn't edit, in its place: an image or a PDF, in the typeset PDF's view.
struct FileView: View {
    let url: URL
    let revision: Int
    @ObservedObject var controls: PDFControls

    var body: some View {
        PDFPreview(url: url, revision: revision, controls: controls)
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

/// The project window's title bar actions, at its end: the PDF's zoom and page (when the window
/// shows the PDF), Export and Present, the window's appearance, then Typeset (only Typeset in
/// `FocusMode`). The appearance menu changes this window's look only (see `LookPrefs`); the rest
/// is in the menu bar and Settings. Short of room, the appearance, then Export and Present, then
/// zoom and page go into the » menu (`TitlebarFit`); Typeset stays.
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
                    PDFActions()
                    if appearance {
                        TitlebarMenu(help: "Appearance of this window") { appearanceItems } label: {
                            TitlebarSymbol(name: "paintpalette")
                        }
                    }
                }
                TitlebarDivider()
            }
            if !focus && gone > 0 {
                TitlebarOverflow {
                    if !navigation && layout.showsPDF { PDFNavigation.items(pdf: store.panePDF); Divider() }
                    if !actions { PDFActions.items(store: store); Divider() }
                    Menu("Appearance of This Window") { appearanceItems }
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

    @ViewBuilder private var typeset: some View {
        IssuesButton()
        Button { store.compile() } label: {
            // Same size typesetting or not, so nothing beside it shifts.
            ZStack {
                TitlebarSymbol(name: "play.fill", scale: TitlebarHover.filledScale).opacity(store.isCompiling ? 0 : 1)
                if store.isCompiling { ProgressView().controlSize(.small).scaleEffect(0.6) }
            }
        }
        .buttonStyle(TitlebarButtonStyle())
        .help("Typeset (⌘B)")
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

/// Zoom out, fit to width and zoom in, then the page in view (a field to go to another).
struct PDFNavigation: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls

    var body: some View {
        TitlebarGroup {
            PDFActions.button("minus.magnifyingglass", "Zoom Out (⌥⌘−)") { pdf.zoom(in: false) }
            PDFActions.button(PDFActions.fitSymbol, "Fit to Width (⌥⌘0)") { pdf.fitToWidth() }
            PDFActions.button("plus.magnifyingglass", "Zoom In (⌥⌘+)") { pdf.zoom(in: true) }
        }
        .disabled(store.pdfURL == nil)
        if pdf.pageCount > 0 { PageField(pdf: pdf) }
    }

    /// The same, as menu items (a row's » menu).
    @ViewBuilder static func items(pdf: PDFControls) -> some View {
        Group {
            Button("Zoom In", systemImage: "plus.magnifyingglass") { pdf.zoom(in: true) }
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { pdf.zoom(in: false) }
            Button("Fit to Width", systemImage: PDFActions.fitSymbol) { pdf.fitToWidth() }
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
            .help(help)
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
        HStack(spacing: 5) {
            TextField("Page", text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .focused($editing)
                .frame(width: CGFloat(max(2, String(pdf.pageCount).count)) * 9 + 4)
                .padding(.vertical, 3)
                .padding(.horizontal, 6)
                .background(.primary.opacity(editing ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 6))
                .onSubmit {
                    if let n = Int(text.trimmingCharacters(in: .whitespaces)) {
                        pdf.show(pageIndex: min(max(n, 1), pdf.pageCount) - 1)
                    }
                    editing = false
                }
                .onExitCommand { editing = false }
                .help("Go to page")
            Text("of \(pdf.pageCount)")
        }
        .font(.body.monospacedDigit())
        .onAppear { text = "\(pdf.page)" }
        .onChange(of: pdf.page) { _, p in if !editing { text = "\(p)" } }
        .onChange(of: editing) { _, on in if !on { text = "\(pdf.page)" } }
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

// MARK: - Empty state

struct EmptyStateView: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "leaf")
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(.secondary)
            Text("Leaf").font(.system(size: 28, weight: .light))
            Text("Open a folder with your LaTeX project.\nEverything works offline.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Open Folder…") { store.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Open from Overleaf…") { store.showOverleafPicker = true }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

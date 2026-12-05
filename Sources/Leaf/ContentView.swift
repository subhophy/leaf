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
        .background(WindowHooks(store: store, document: settings.prefs.layout == .pdf ? nil : store.selection ?? store.root))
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
        let sidebar = Binding(get: { pdfOnly ? .detailOnly : columns },
                              set: { if !pdfOnly { columns = $0 } })
        return NavigationSplitView(columnVisibility: sidebar) {
            FileSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            // Both panes always exist; the layout only hides one (see `SplitPane`), so switching
            // keeps the caret, scroll and undo in the editor and the page and zoom in the PDF.
            SplitPane(showLeft: layout.showsEditor, showRight: layout.showsPDF) {
                VStack(spacing: 0) {
                    EditorView(text: store.text, revision: store.textRevision, document: store.selection,
                               onEdit: store.edited,
                               jumpToLine: $store.jumpToLine,
                               palette: look.palette,
                               font: settings.prefs.font,
                               fontSize: CGFloat(settings.prefs.fontSize),
                               margin: CGFloat(settings.prefs.margin),
                               aids: settings.prefs.aids,
                               translucent: look.isClear,
                               onCommandClick: { store.forwardSearch(line: $0) })
                    if !store.issues.isEmpty { IssuesBar() }
                }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it (the
                // scroll view makes room for it at the top, so nothing starts hidden), dimmed there
                // so the title and controls stay clear.
                .ignoresSafeArea(.container, edges: .top)
                .modifier(TitlebarFade())
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                // The PDF's side of the title bar, over pages that scroll under it as the text does.
                PDFPreview(url: store.pdfURL, revision: store.pdfRevision, highlight: store.pdfHighlight,
                           controls: store.panePDF,
                           onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2) })
                    // Keep pages off the window's bottom edge: there the system draws a light rim
                    // that shows on the frosted surface but not on white paper, which made the edge
                    // look notched where a page met it. Pages now end on the same glass as the rest.
                    .padding(.bottom, 6)
                    .overlay {
                        if store.pdfURL == nil {
                            Text("Press ⌘B to typeset").foregroundStyle(.tertiary)
                        }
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
                    .ignoresSafeArea(.container, edges: .top)
                    .modifier(TitlebarFade())
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a line on it.
            .background { PaneBackground(look: look).ignoresSafeArea() }
        }
        // One title bar for the window: the sync status after the file's name, the view switcher
        // in the middle, and the actions at the end.
        .overlay(alignment: .top) {
            TitlebarStrip(height: bar) {
                WindowTitlebarControls(settings: settings, layout: layout).environmentObject(store)
            }
        }
        .overlay(alignment: .top) {
            ZStack {
                TitlebarHost(.afterTitle) {
                    SyncBadge(onOpenSettings: { showSyncSettings = true }).environmentObject(store)
                }
                TitlebarHost(.centre) { LayoutSwitcher(look: settings.prefs) }
            }
            .frame(height: max(bar, 28))
            .ignoresSafeArea(.container, edges: .top)
        }
        .transparentToolbar()
        // The sidebar button: Leaf's own, plain like the other title bar controls (the system's
        // has Liquid Glass, and is taken off in `FileSidebar`), and none in PDF Only.
        .toolbar { TitlebarToolbar(columns: pdfOnly ? nil : $columns) }
        .background(TitlebarClear())
        .background(TitlebarHeight(height: $bar))
        .navigationTitle(pdfOnly ? (store.pdfURL?.lastPathComponent ?? store.root?.lastPathComponent ?? "PDF")
                                 : (store.selection?.lastPathComponent ?? store.root?.lastPathComponent ?? "Leaf"))
        .navigationSubtitle(!pdfOnly && store.dirty ? "Edited" : "")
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
}

/// Shows or hides the sidebar, as the system's Show Sidebar button, but plain: no glass behind it.
/// Every Leaf window's toolbar: one item, the sidebar button where the window has a sidebar
/// (`columns`), else an invisible placeholder. The toolbar gives every title bar the same
/// (unified) height, and keeping its one item through every change of view means SwiftUI never
/// takes its toolbar off or puts it back; nothing but SwiftUI may set a window's toolbar.
/// The button is Leaf's own, plain like the other title bar controls (the system's has Liquid
/// Glass, and is taken off in `FileSidebar`).
struct TitlebarToolbar: ToolbarContent {
    var columns: Binding<NavigationSplitViewVisibility>?

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if let columns {
                Button { withAnimation { columns.wrappedValue = columns.wrappedValue == .detailOnly ? .all : .detailOnly } } label: {
                    TitlebarSymbol(name: "sidebar.left")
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
    /// ⌥⌘1 – ⌥⌘4, in menu order.
    var shortcut: KeyboardShortcut {
        KeyboardShortcut(KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1))),
                         modifiers: [.command, .option])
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

/// The switcher in the middle of the title bar: Editor Only, Editor and PDF, PDF Only, as a
/// segmented capsule with the window's view on a pill; every glyph has `TitlebarInk`'s colour.
/// (Separate Windows, in the View menu, selects none of them.)
struct LayoutSwitcher: View {
    @ObservedObject var look: LookPrefs
    @Namespace private var pill

    var body: some View {
        TitlebarGroup {
            ForEach([PaneLayout.editor, .split, .pdf]) { layout in
                let on = look.layout == layout
                Button { look.layout = layout } label: {
                    LayoutGlyph(layout: layout)
                        .frame(width: TitlebarHover.size.width + 10, height: TitlebarHover.size.height)
                        .background {
                            if on {
                                Capsule().fill(.primary.opacity(0.1))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(TitlebarButtonStyle())
                .help("\(layout.label) (⌥⌘\(PaneLayout.allCases.firstIndex(of: layout)! + 1))")
            }
        }
        .animation(.snappy(duration: 0.25), value: look.layout)
    }
}

/// Leaf's own glyphs for the views, one family: a sheet with the LaTeX source's braces, a sheet
/// of typeset lines, and a sheet split between the two.
struct LayoutGlyph: View {
    let layout: PaneLayout

    /// One sheet's size, a little larger than the other icons (`TitlebarHover.glyph`): the
    /// switcher is the bar's centrepiece, and its sheets are outlines, which read smaller than solid
    /// symbols. The split glyph is two sheets sharing a side, so each half keeps the same room
    /// around its contents as a single sheet. The shared side is one point, a touch finer than the
    /// border: a line inside the sheet reads heavier than its outline.
    private static let sheetSize = CGSize(width: (TitlebarHover.glyph.width * 1.12 * 2).rounded() / 2,
                                          height: (TitlebarHover.glyph.height * 1.12 * 2).rounded() / 2)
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
        return HStack(spacing: 0) {
            if layout != .pdf { braces.frame(maxWidth: .infinity) }
            if layout == .split { Rectangle().frame(width: Self.divider) }
            if layout != .editor { lines.frame(maxWidth: .infinity) }
        }
        .padding(.horizontal, Self.stroke)                // each half centred inside the border
        .frame(width: layout == .split ? 2 * Self.sheetSize.width - Self.divider : Self.sheetSize.width,
               height: Self.sheetSize.height)
        .overlay { sheet.strokeBorder(lineWidth: Self.stroke) }
        .clipShape(sheet)
    }

    private var braces: some View {
        Image(systemName: "curlybraces").font(.system(size: 8 * Self.k, weight: .bold))   // a symbol: centred on its own box
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 2 * Self.k) {
            ForEach(0..<3) { Capsule().frame(width: ($0 == 2 ? 4.5 : 7) * Self.k, height: Self.stroke) }
        }
    }
}

/// The project window's title bar actions, at its end: the PDF's zoom and page (when the window
/// shows the PDF), Export and Present, the window's settings, then Typeset. The settings menu
/// changes this window's look only (see `LookPrefs`).
struct WindowTitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    var settings: LookSettings
    var layout: PaneLayout

    var body: some View {
        if layout.showsPDF {
            PDFNavigation(pdf: store.panePDF)
            TitlebarDivider()
        }
        TitlebarGroup {
            PDFActions()
            PDFActions.menu("slider.horizontal.3", "Settings for this window") {
                Menu("View") { LayoutItems(store: store, look: store.look) }
                Picker("Engine", selection: Binding(get: { store.engine }, set: { store.engine = $0 })) {
                    ForEach(TeXEngine.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
                ThemePicker(settings: settings)
                ColorsPicker(settings: settings)
                BackgroundPicker(settings: settings)
                FontPicker(settings: settings)
                MarginPicker(settings: settings)
                Divider()
                AidToggles(prefs: settings.prefs)
                Divider()
                Button("Show Log") { store.showLog = true }
            }
        }
        TitlebarDivider()
        Button { store.compile() } label: {
            HStack(spacing: 6) {
                // Same size typesetting or not, so nothing beside it shifts.
                ZStack {
                    Image(systemName: "play.fill").opacity(store.isCompiling ? 0 : 1)
                    if store.isCompiling { ProgressView().controlSize(.small).scaleEffect(0.6) }
                }
                Text("Typeset")
            }
            .font(.body)
            .padding(.horizontal, TitlebarHover.textInset - 4)
        }
        .buttonStyle(TitlebarButtonStyle())
        .help("Typeset (⌘B)")
        .disabled(store.mainFile == nil)
    }
}

/// The PDF's controls in the PDF's own window: zoom and page, then Export and Present.
struct PDFTitlebarControls: View {
    @ObservedObject var pdf: PDFControls

    var body: some View {
        PDFNavigation(pdf: pdf)
        TitlebarDivider()
        TitlebarGroup { PDFActions() }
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
}

/// Export (the PDF or the whole project) and Present PDF.
struct PDFActions: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        Self.menu(Self.exportSymbol, "Export") {
            Button("Export PDF…") { store.exportPDF() }.disabled(store.typesetPDF == nil)
            Button("Export Project…") { store.exportProject() }
        }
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

    /// A title bar symbol that opens a menu, looking like `button`.
    static func menu(_ symbol: String, _ help: String,
                     @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) { TitlebarSymbol(name: symbol) }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .modifier(TitlebarHover())
            .help(help)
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

// MARK: - Sidebar

struct FileSidebar: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        List(selection: Binding(get: { store.selection }, set: { if let u = $0 { store.select(u) } })) {
            OutlineGroup(store.tree, children: \.children) { node in
                HStack(spacing: 6) {
                    Image(systemName: node.iconName)
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(node.name).lineLimit(1)
                    if node.url == store.mainFile {
                        Spacer()
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                .tag(node.url)
                .contextMenu {
                    if node.url.pathExtension == "tex" {
                        Button("Set as Main File") { store.setMainFile(node.url) }
                    }
                    Button("New File…") { store.newFile(in: node.isDirectory ? node.url : node.url.deletingLastPathComponent()) }
                    Divider()
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                }
            }
        }
        .listStyle(.sidebar)
        .toolbar(removing: .sidebarToggle)          // only works on the sidebar column; see `TitlebarToolbar`
    }
}

// MARK: - Compile issues

struct IssuesBar: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.issues) { issue in
                        Button { store.reveal(issue) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                                Text("\(issue.file):\(issue.line)").monospaced().foregroundStyle(.secondary)
                                Text(issue.message).lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .font(.callout)
            }
            .frame(maxHeight: 120)
        }
        .background(.bar)
    }
}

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

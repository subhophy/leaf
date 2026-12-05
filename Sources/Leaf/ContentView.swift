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
        // PDF Only looks exactly like the PDF's own window (see `PDFWindow`): no sidebar, no
        // toolbar, the PDF's name as the title and only the PDF's controls in the title bar. The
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
                               lineNumbers: settings.prefs.lineNumbers,
                               structure: settings.prefs.structure,
                               translucent: look.isClear,
                               onCommandClick: { store.forwardSearch(line: $0) })
                    if !store.issues.isEmpty { IssuesBar() }
                }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it (the
                // scroll view makes room for it at the top, so nothing starts hidden), dimmed there
                // so the title and controls stay clear.
                .ignoresSafeArea(.container, edges: .top)
                .modifier(TitlebarFade())
                // The editor's side of the title bar: the sync status, the settings menu and
                // Typeset, plain, with no glass behind them.
                .overlay(alignment: .top) {
                    if layout != .pdf {
                        TitlebarStrip(height: bar) {
                            TitlebarControls(settings: settings, showSyncSettings: $showSyncSettings)
                                .environmentObject(store)
                        }
                    }
                }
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
                    .overlay(alignment: .top) {
                        TitlebarStrip(height: bar) { PDFTitlebarControls(pdf: store.panePDF).environmentObject(store) }
                    }
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a line on it.
            .background { PaneBackground(look: look).ignoresSafeArea() }
        }
        .transparentToolbar()
        .background(TitlebarClear(toolbar: !pdfOnly))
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

/// The controls on the editor's side of the title bar: sync status, the window's settings menu
/// and Typeset, as plain icons on the bar itself (no toolbar glass). The settings menu changes
/// this window's look only (see `LookPrefs`).
struct TitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    var settings: LookSettings
    @Binding var showSyncSettings: Bool

    var body: some View {
        Group {
            SyncBadge(onOpenSettings: { showSyncSettings = true })

            Menu {
                Menu("View") { LayoutItems(store: store, look: store.look) }
                Picker("Engine", selection: Binding(get: { store.engine }, set: { store.engine = $0 })) {
                    ForEach(TeXEngine.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Picker("Theme", selection: settings.theme) {
                    ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0) }
                }
                LookControls.colorsPicker(settings)
                LookControls.backgroundPicker(settings)
                Picker("Font", selection: settings.font) {
                    ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { Text($0.family).tag($0) }
                }
                LookControls.marginPicker(settings)
                Toggle("Line Numbers", isOn: settings.lineNumbers)
                Toggle("Show Structure", isOn: settings.structure)
                Divider()
                Button("Show Log") { store.showLog = true }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .frame(width: 28, height: 24)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .modifier(TitlebarHover())
            .help("Settings for this window")

            Button { store.compile() } label: {
                // Same size typesetting or not, so nothing beside it shifts.
                ZStack {
                    Image(systemName: "play.fill").opacity(store.isCompiling ? 0 : 1)
                    if store.isCompiling { ProgressView().controlSize(.small).scaleEffect(0.8) }
                }
                .frame(width: 28, height: 24)
            }
            .buttonStyle(TitlebarButtonStyle())
            .help("Typeset (⌘B)")
            .disabled(store.mainFile == nil)
        }
    }
}

/// The controls on the PDF's side of the title bar (in the project window and in the PDF's own
/// window): zoom out and in, the page in view, Present and Export PDF.
struct PDFTitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls

    var body: some View {
        Group {
            button("minus.magnifyingglass", "Zoom Out (⌥⌘−)") { pdf.zoom(in: false) }
            button("plus.magnifyingglass", "Zoom In (⌥⌘+)") { pdf.zoom(in: true) }
            Text(pdf.pageCount > 0 ? "\(pdf.page) of \(pdf.pageCount)" : "")
                .monospacedDigit()
                .frame(minWidth: 64)
            button(PDFTitlebarControls.presentSymbol, "Present PDF (⌥⌘P)") { store.presentPDF() }
            button(PDFTitlebarControls.exportSymbol, "Export PDF… (⇧⌘E)") { store.exportPDF() }
        }
        .disabled(store.pdfURL == nil)
    }

    static let exportSymbol = "arrow.down.doc"
    static let presentSymbol = "rectangle.inset.filled.and.person.filled"

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 24) }
            .buttonStyle(TitlebarButtonStyle())
            .help(help)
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

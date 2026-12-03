import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: ProjectStore
    @State private var showSyncSettings = false
    /// Each window shows or hides its sidebar on its own; a new window starts as the last one was left.
    @State private var columns: NavigationSplitViewVisibility =
        UserDefaults.standard.object(forKey: "sidebarShown") as? Bool == false ? .detailOnly : .all
    @AppStorage(EditorDefaults.font) private var fontRaw = EditorFontChoice.ibmPlexMono.rawValue
    @AppStorage(EditorDefaults.fontSize) private var fontSize = 14.0
    private var settings = LookSettings()

    var body: some View {
        Group {
            if store.root == nil { EmptyStateView() } else { workspace }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(WindowClearBackground(look: settings.look))
        .background(WindowHooks(store: store, document: store.selection ?? store.root))
        // With the toolbar see-through, the title, toolbar items and sidebar sit over the editor,
        // so the window takes the editor theme's light or dark appearance and the system colours
        // (title text, glass, vibrancy) adapt to it. "Match System" leaves it to macOS.
        .preferredColorScheme(settings.look.colorScheme)
        .sheet(isPresented: $showSyncSettings) { SyncSettingsView().environmentObject(store) }
        .sheet(isPresented: $store.showOverleafPicker) { OverleafProjectsView().environmentObject(store) }
    }

    private var workspace: some View {
        let look = settings.look
        return NavigationSplitView(columnVisibility: $columns) {
            FileSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            SplitPane {
                VStack(spacing: 0) {
                    EditorView(text: store.text, revision: store.textRevision, document: store.selection,
                               onEdit: store.edited,
                               jumpToLine: $store.jumpToLine,
                               palette: look.palette,
                               font: EditorFontChoice(rawValue: fontRaw) ?? .ibmPlexMono,
                               fontSize: CGFloat(fontSize),
                               translucent: look.isClear,
                               onCommandClick: { store.forwardSearch(line: $0) })
                    if !store.issues.isEmpty { IssuesBar() }
                }
                // Run under the toolbar, as macOS 26 windows do: the text scrolls beneath the glass
                // toolbar (the scroll view makes room for it at the top, so nothing starts hidden).
                .ignoresSafeArea(.container, edges: .top)
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                PDFPreview(url: store.pdfURL, revision: store.pdfRevision, highlight: store.pdfHighlight,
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
            }
            .ignoresSafeArea(.container, edges: .top)
            // Text and pages scroll under the title bar; dim them there so the controls stay clear.
            .modifier(TitlebarFade())
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a hairline on it.
            .background { PaneBackground(look: look).ignoresSafeArea() }
            .overlay { TitlebarDragArea().ignoresSafeArea(.container, edges: .top) }
        }
        .transparentToolbar()
        .background(TitlebarClear())
        .navigationTitle(store.selection?.lastPathComponent ?? store.root?.lastPathComponent ?? "Leaf")
        .navigationSubtitle(store.dirty ? "Edited" : "")
        .toolbar { toolbar }
        .onChange(of: columns) { _, c in UserDefaults.standard.set(c != .detailOnly, forKey: "sidebarShown") }
        .sheet(isPresented: $store.showLog) { LogView(log: store.log) }
        .sheet(isPresented: $store.showConflicts) { ConflictSheet(sync: store.sync).environmentObject(store) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            SyncBadge(onOpenSettings: { showSyncSettings = true })

            Menu {
                Picker("Engine", selection: Binding(get: { store.engine }, set: { store.engine = $0 })) {
                    ForEach(TeXEngine.allCases) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Picker("Theme", selection: settings.theme) {
                    ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0) }
                }
                LookControls.colorsPicker(settings)
                LookControls.backgroundPicker(settings)
                Picker("Font", selection: $fontRaw) {
                    ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { Text($0.family).tag($0.rawValue) }
                }
                Divider()
                Button("Show Log") { store.showLog = true }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .menuIndicator(.hidden)

            Button { store.compile() } label: {
                if store.isCompiling { ProgressView().controlSize(.small) }
                else { Image(systemName: "play.fill") }
            }
            .help("Typeset (⌘B)")
            .disabled(store.mainFile == nil)
        }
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

import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: ProjectStore
    @State private var showSyncSettings = false
    @AppStorage(EditorDefaults.theme) private var themeRaw = EditorThemeChoice.system.rawValue
    @AppStorage(EditorDefaults.font) private var fontRaw = EditorFontChoice.ibmPlexMono.rawValue
    @AppStorage(EditorDefaults.fontSize) private var fontSize = 14.0
    @AppStorage(EditorDefaults.translucent) private var translucent = true
    @AppStorage(EditorDefaults.transparency) private var transparency = 0.5
    @Environment(\.colorScheme) private var scheme

    /// The editor theme's colour: part see-through over the blurred desktop when translucent.
    @ViewBuilder private var paneBackground: some View {
        if translucent && WindowBlur.available {
            // The theme colour, part see-through, over the desktop blurred by
            // the window server: more transparent means a stronger blur, so
            // text stays legible (radius 24 … 64 pt).
            Color(nsColor: palette.background).opacity(1 - 0.75 * transparency)
                .ignoresSafeArea()
        } else if translucent {
            // the theme's colour, part see-through, over a standard material
            ZStack {
                // fading the material lets the plain desktop through: at 1 only
                // 15% of the frosting is left
                MaterialBackground(dark: palette.isDark, opacity: 1 - 0.85 * transparency)
                // The theme colour grows as the frosting fades, so faint colours
                // (comments, braces) keep some contrast over a busy wallpaper.
                Color(nsColor: palette.background).opacity(0.08 + 0.3 * transparency)
            }
            .ignoresSafeArea()
        } else {
            Color(nsColor: palette.background)
        }
    }

    private var palette: EditorPalette {
        (EditorThemeChoice(rawValue: themeRaw) ?? .system).palette(for: scheme)
    }

    var body: some View {
        Group {
            if store.root == nil { EmptyStateView() } else { workspace }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(WindowClearBackground(clear: translucent, blur: Int(24 + 40 * transparency)))
        // With the toolbar see-through, the title, toolbar items and sidebar sit over the editor,
        // so the window takes the editor theme's light or dark appearance and the system colours
        // (title text, glass, vibrancy) adapt to it. "Match System" leaves it to macOS.
        .preferredColorScheme(EditorThemeChoice(rawValue: themeRaw) == .system ? nil
                              : (palette.isDark ? .dark : .light))
        .sheet(isPresented: $showSyncSettings) { SyncSettingsView().environmentObject(store) }
        .sheet(isPresented: $store.showOverleafPicker) { OverleafProjectsView().environmentObject(store) }
    }

    private var workspace: some View {
        NavigationSplitView {
            FileSidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            SplitPane {
                VStack(spacing: 0) {
                    EditorView(text: $store.text, jumpToLine: $store.jumpToLine,
                               palette: translucent ? palette.forGlass() : palette,
                               font: EditorFontChoice(rawValue: fontRaw) ?? .ibmPlexMono,
                               fontSize: CGFloat(fontSize),
                               translucent: translucent,
                               onCommandClick: { store.forwardSearch(line: $0) })
                    if !store.issues.isEmpty { IssuesBar() }
                }
                // Run under the toolbar, as macOS 26 windows do: the text scrolls beneath the glass
                // toolbar (the scroll view insets itself, so nothing starts hidden).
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
            // One surface behind both panes (the PDF's surround is see-through), so the window's
            // edge and corners are drawn over the same backing everywhere and the divider is just
            // a hairline on it.
            .background { paneBackground.ignoresSafeArea() }
            // Text and pages scroll under the title bar; frost it so the controls stay clear.
            .overlay { TitlebarScrim(tint: palette.background, dark: palette.isDark).ignoresSafeArea() }
            .overlay { TitlebarDragArea().ignoresSafeArea(.container, edges: .top) }
        }
        .transparentToolbar()
        .background(TitlebarClear())
        .navigationTitle(store.selection?.lastPathComponent ?? store.root?.lastPathComponent ?? "Leaf")
        .navigationSubtitle(store.dirty ? "Edited" : "")
        .toolbar { toolbar }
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
                Picker("Theme", selection: $themeRaw) {
                    ForEach(EditorThemeChoice.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Font", selection: $fontRaw) {
                    ForEach(EditorFontChoice.allCases.filter(\.isAvailable)) { Text($0.family).tag($0.rawValue) }
                }
                Toggle("Translucent Background", isOn: $translucent)
                if translucent {
                    Picker("Transparency", selection: $transparency) {
                        Text("Frosted").tag(0.0)
                        Text("Light").tag(0.5)
                        Text("Clear").tag(0.9)
                    }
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

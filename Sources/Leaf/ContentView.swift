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
    /// This window's own look (its project's), see `LookPrefs`.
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
        let sidebar: NavigationSplitViewVisibility = pdfOnly ? .detailOnly : columns
        return NavigationSplitView(columnVisibility: $shownColumns) {
            Sidebar(outline: store.outline)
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
                               AnyView(IssueCard(issue: issue, line: line, find: store.fixes,
                                                 showLog: { close(); store.showLog = true }, close: close))
                           },
                           names: store.names,
                           scroll: store.editorScroll)
                .opacity(store.shownFile == nil ? 1 : 0)
                .overlay { if let file = store.shownFile { FileView(url: file, revision: store.shownFileRevision, controls: store.filePDF) } }
                // Run under the title bar, as macOS 26 windows do: the text scrolls beneath it (the
                // scroll view makes room for it at the top, so nothing starts hidden), and the
                // bar's controls float over it on glass meanwhile (`titlebarFloats`).
                .ignoresSafeArea(.container, edges: .top)
                .overlay(alignment: .top) {
                    if layout.showsEditor && !controlsOverPDF {
                        windowControls(layout).titlebarFloats(over: [store.editorScroll])
                    }
                }
                .environmentObject(store)       // each pane is its own hosting view
            } right: {
                PDFPane(store: store, controls: store.panePDF,
                        onCommandClick: { store.inverseSearch(pageIndex: $0, x: $1, y: $2) }) {
                    if layout.showsPDF { windowControls(layout) }
                }
                    .environmentObject(store)
            }
            .ignoresSafeArea(.container, edges: .top)
            .modifier(StatusNotice(store: store))
            // The view switcher, centred over the panes it switches: it moves with the sidebar.
            .overlay(alignment: .top) {
                if !focus {
                    // It floats while either pane it is over is scrolled.
                    TitlebarHost(.centre) { LayoutSwitcher(look: settings.prefs) }
                        .titlebarFloats(over: (layout.showsEditor ? [store.editorScroll] : [])
                                              + (layout.showsPDF ? [store.panePDF.scroll] : []),
                                        light: pdfOnly)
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
                // The title, the status and (with the sidebar hidden) the window buttons are over
                // the first pane: they float on glass while it is scrolled (`TitlebarBacking`).
                TitlebarHost(.afterTitle) {
                    SyncBadge(onOpenSettings: { showSyncSettings = true }).environmentObject(store)
                }
                .background(TitlebarBacking(buttons: sidebar == .detailOnly))
                .titlebarFloats(over: [titleScroll], light: pdfOnly)
                .frame(height: max(bar, 28))
                .ignoresSafeArea(.container, edges: .top)
            }
        }
        .transparentToolbar()
        // The sidebar button: Leaf's own, plain like the other title bar controls (the system's
        // has Liquid Glass, and is taken off in `Sidebar`), and none in PDF Only or Focus Mode.
        .toolbar { TitlebarToolbar(columns: pdfOnly || focus ? nil : $columns) }
        .titlebarFloats(over: [titleScroll])        // the sidebar button, over the first pane
        .background(TitlebarClear())
        .modifier(SoftEdge())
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

    /// The pane under the title and the window buttons: the editor, or the PDF in PDF Only.
    private var titleScroll: TitlebarScroll {
        settings.prefs.layout == .pdf ? store.panePDF.scroll : store.editorScroll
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
            // The button comes back at once, in place: not carried along by the animation of the
            // change that brings it (PDF Only to another view, with the sidebar sliding in).
            Group {
                if let columns {
                    Button { withAnimation(PaneSlide.animation) { columns.wrappedValue = columns.wrappedValue == .detailOnly ? .all : .detailOnly } } label: {
                        TitlebarSymbol(name: "sidebar.left", scale: TitlebarHover.outlineScale)
                    }
                    // On the title's pill while the content under it is scrolled (the system fades
                    // the toolbar's ink in an inactive window).
                    .background(TitlebarBacking.Mark())
                    .titlebarHelp(columns.wrappedValue == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
                } else {
                    Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
                }
            }
            .transaction { $0.animation = nil }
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

/// The switcher in the middle of the title bar: one book, the editor its left page and the PDF
/// its right, with the pages the window shows filled (`TitlebarInk`'s colour). Each page is a
/// toggle: a click shows or hides it, and the window shows the pages that are on (the last one
/// on stays on). The spine between them, a solid bar, tears the book apart, Separate Windows
/// (the PDF in a window of its own), and joins it again, Editor and PDF; torn, the editor's page
/// stays on, as its window holds the title bar. Each part takes the clicks over what it draws
/// (`BookGlyph.Metrics.zones`). Short of room, the book leaves the bar (`TitlebarFit`); the
/// View menu has every view.
struct LayoutSwitcher: View {
    @ObservedObject var look: LookPrefs
    @Environment(\.displayScale) private var scale

    private var torn: Bool { look.layout == .windows }
    private var editor: Bool { look.layout.showsEditor }
    private var pdf: Bool { look.layout != .editor }

    var body: some View {
        let zones = BookGlyph.Metrics(scale: scale).zones
        TitlebarFit(steps: 1) { step in
            if step == 0 {
                HStack(spacing: 0) {
                    zone(page(.editor), width: zones.page, help: page(.editor).map { help(.editor, $0) } ?? "Editor")
                    zone(torn ? .split : .windows, width: zones.spine,
                         help: torn ? "Join: \(PaneLayout.split.label) (⌥⌘\(PaneLayout.split.number))"
                                    : "Tear Apart: \(PaneLayout.windows.label) (⌥⌘\(PaneLayout.windows.number))")
                    zone(page(.pdf), width: zones.page, help: page(.pdf).map { help(.pdf, $0) } ?? "PDF")
                }
                .overlay { BookGlyph(left: editor, right: pdf, torn: torn).allowsHitTesting(false) }
                .modifier(TitlebarHover())
                .modifier(TitlebarGlass())
                .animation(.snappy(duration: 0.2), value: look.layout)
            }
        }
    }

    /// The view a click on `page` shows: the window with that page turned over, unless no page
    /// would be left on, or it is the editor's page of a torn book.
    private func page(_ page: PaneLayout) -> PaneLayout? {
        let editor = self.editor != (page == .editor), pdf = self.pdf != (page == .pdf)
        if torn { return editor ? .editor : nil }
        return editor && pdf ? .split : editor ? .editor : pdf ? .pdf : nil
    }

    /// One part of the control (a page, or the spine), showing `target` on a click.
    private func zone(_ target: PaneLayout?, width: CGFloat, help: String) -> some View {
        Button { if let target { look.layout = target } } label: {
            Color.clear
                .frame(width: width, height: TitlebarHover.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .titlebarHelp(help)
    }

    /// What a click on `page` does, with the shortcut for the view it leads to.
    private func help(_ page: PaneLayout, _ target: PaneLayout) -> String {
        let shown = page == .editor ? editor : pdf
        return "\(shown ? "Hide" : "Show") \(page == .editor ? "Editor" : "PDF") (⌥⌘\(target.number))"
    }
}

/// The view switcher's book, lying open: two pages whose top edges dip to the spine and whose
/// bottom edges hang down to it, each filled when shown, outlined when not, and between them the
/// spine, a solid bar; `torn`, the bar split down its length with jagged edges. One page is a
/// title bar icon's size, outlined (`TitlebarHover.outlineScale`).
struct BookGlyph: View {
    var left: Bool
    var right: Bool
    var torn = false
    @Environment(\.displayScale) private var scale

    /// The book's measures, on the display's pixels: its edges, the spine and the fills' insets
    /// fall on whole pixels, so at 1x both pages come out alike.
    struct Metrics {
        let page: CGFloat, height: CGFloat, stroke: CGFloat, inset: CGFloat
        /// The spine: its width, the gap either side, where it starts (level with the top of
        /// the pages' spine edges), each half of it when torn, and the depth of the tear.
        let spine: CGFloat, gap: CGFloat, spineTop: CGFloat, half: CGFloat, tooth: CGFloat
        var width: CGFloat { 2 * page + 2 * gap + spine }

        /// The control's clicks, split where the gaps are halved: each page and the spine take
        /// what they draw, the pages also the control's margin (`TitlebarHover.size`).
        var zones: (page: CGFloat, spine: CGFloat) {
            let margin = (max(TitlebarHover.size.width, width + 10) - width) / 2
            return (margin + page + gap / 2, spine + gap)
        }

        init(scale: CGFloat) {
            func snap(_ v: CGFloat) -> CGFloat { max((v * scale).rounded(), 1) / scale }
            let h = TitlebarHover.glyph.height * TitlebarHover.outlineScale
            height = snap(h)
            stroke = snap(1.3 * h / 15)
            page = snap(0.8 * h + stroke / 2)
            inset = snap(stroke + 1)
            spine = snap(5 * h / 15)
            gap = snap(1.5 * h / 15)
            spineTop = snap(OpenPage.dip * (height - stroke))
            // Torn, at least a pixel stays open between the halves.
            half = ((spine * scale - 1) / 2).rounded(.down) / scale
            tooth = snap(0.8 * h / 15)
        }
    }

    /// The shapes are a mask for one fill, so all parts come out in one ink.
    var body: some View {
        let m = Metrics(scale: scale)
        Rectangle()
            .mask {
                HStack(spacing: m.gap) {
                    page(left, m).scaleEffect(x: -1)
                    spine(m)
                    page(right, m)
                }
            }
            .frame(width: m.width, height: m.height)
            .accessibilityHidden(true)
    }

    /// A right-hand page (the left one is its mirror image): its outline, and its fill.
    private func page(_ shown: Bool, _ m: Metrics) -> some View {
        // Insetting the shape itself, not padding the view: layout rounds a half-pixel padding,
        // which would set a 1 px outline across two pixels at 1x.
        OpenPage()
            .strokeBorder(style: StrokeStyle(lineWidth: m.stroke, lineJoin: .round))
            .background { OpenPage().inset(by: m.inset).opacity(shown ? 1 : 0) }
            .frame(width: m.page, height: m.height)
    }

    /// The spine: a bar from the top of the pages' spine edges to the bottom; torn, its two
    /// halves with jagged inner edges.
    private func spine(_ m: Metrics) -> some View {
        Group {
            if torn {
                HStack(spacing: m.spine - 2 * m.half) {
                    TornEdge(tooth: m.tooth)
                    TornEdge(tooth: m.tooth).scaleEffect(x: -1)
                }
            } else {
                RoundedRectangle(cornerRadius: m.stroke)
            }
        }
        .frame(width: m.spine, height: m.height - m.spineTop)
        .frame(height: m.height, alignment: .bottom)
    }
}

/// A right-hand page of an open book, its spine at the leading edge: the top edge rises from the
/// spine (`dip` of the height below the top) to the outer corner, the bottom edge from the outer
/// corner (`hang` above the bottom) down to the spine, both as a quarter sine, steep at the spine
/// and level at the outer edge.
private struct OpenPage: InsettableShape {
    static let dip: CGFloat = 0.2
    static let hang: CGFloat = 0.16
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> OpenPage { OpenPage(inset: inset + amount) }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset), w = r.width, d = Self.dip * r.height, h = Self.hang * r.height
        // A quarter sine from 0 to 1 as one cubic: slope π/2 at the start, level at the end.
        let k: CGFloat = .pi / 6
        return Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY + d))
            p.addCurve(to: CGPoint(x: r.maxX, y: r.minY),
                       control1: CGPoint(x: r.minX + w / 3, y: r.minY + d * (1 - k)),
                       control2: CGPoint(x: r.minX + 2 * w / 3, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - h))
            p.addCurve(to: CGPoint(x: r.minX, y: r.maxY),
                       control1: CGPoint(x: r.minX + 2 * w / 3, y: r.maxY - h),
                       control2: CGPoint(x: r.minX + w / 3, y: r.maxY - h * k))
            p.closeSubpath()
        }
    }
}

/// The left half of a torn spine: a bar whose trailing edge is jagged, `teeth` notches `tooth` deep.
private struct TornEdge: Shape {
    var tooth: CGFloat
    var teeth = 3

    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            for i in 1..<(2 * teeth) {
                p.addLine(to: CGPoint(x: r.maxX - (i % 2 == 1 ? tooth : 0),
                                      y: r.minY + CGFloat(i) * r.height / CGFloat(2 * teeth)))
            }
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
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
            .overlay(alignment: .top) {
                if !focus { titlebar.titlebarFloats(over: [controls.scroll], light: true) }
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
                TitlebarSymbol(name: "play.fill", scale: TitlebarHover.filledScale).opacity(store.isCompiling ? 0 : 1)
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

/// Zoom out, fit to width and zoom in, then the page in view (a field to go to another).
struct PDFNavigation: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls

    var body: some View {
        TitlebarGroup {
            Group {
                PDFActions.button("minus.magnifyingglass", "Zoom Out (⌥⌘−)") { pdf.zoom(in: false) }
                PDFActions.button(PDFActions.fitSymbol, "Fit to Width (⌥⌘0)") { pdf.fitToWidth() }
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
        .padding(.horizontal, 8)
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
                Button("Open Project…") { store.chooseFolder() }
                    .keyboardShortcut("o")
                Button("Open from Overleaf…") { store.showOverleafPicker = true }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// PROBE: asks for the soft scroll edge where the system draws one (`SystemEdge`).
struct SoftEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), SystemEdge.on {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
    }
}

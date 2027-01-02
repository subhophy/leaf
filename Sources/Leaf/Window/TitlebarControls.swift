import SwiftUI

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
        .background(TitlebarBacking.Mark(room: room) { SidebarToggle.toggle(columns) })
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

/// The switcher in the middle of the title bar: a slider of the four views (Editor Only,
/// Editor and PDF, PDF Only, Separate Windows), the window's view lit by a thumb that slides to
/// the one chosen, or dragged along it. Short of room, the slider leaves the bar (`TitlebarFit`); the View menu has every view.
struct LayoutSwitcher: View {
    @ObservedObject var look: LookPrefs
    /// Whether its window shows: out of sight the thumb goes to the view chosen at once, not once the window shows again.
    var isShown: () -> Bool = { true }
    private var motion: Animation? { isShown() ? PaneSlide.animation : nil }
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
        TitlebarFit(steps: 1) {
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
                    withAnimation(PaneSlide.animation) {
                        dragged = nil
                        look.layout = chosen
                    }
                })
            .modifier(TitlebarGlass(fadesInk: false))      // the icons fade one by one, off the thumb
            .animation(motion, value: look.layout)     // with the panes, and no bounce
            .titlebarForms(0...0)
        }
    }

    private func segment(_ layout: PaneLayout) -> some View {
        Button { look.layout = layout } label: {
            // All four are outlined sheets (`TitlebarHover.outlineScale`), in the bar's ink (faded
            // in an inactive window); in the thumb's ink just where the thumb lies under it,
            // wherever the thumb is.
            let icon = TitlebarSymbol(name: layout.symbol)
                .frame(width: Self.cell, height: TitlebarHover.size.height)
            icon.modifier(TitlebarInk.Fade()).overlay {
                icon.modifier(Thumb.Ink())
                    // (With its own animation: a button's label, clicked, isn't given the one around it, and its icon
                    // turned the thumb's ink before the thumb got there: gone meanwhile.)
                    .mask(alignment: .leading) {
                        Thumb(shape: true).offset(x: thumb - Self.rest(layout)).animation(motion, value: look.layout)
                    }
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

/// The PDF's controls in the project window's title bar, when it shows the PDF, before Typeset. Short of room, they step
/// into the » menu (`PDFControlGroups`).
struct WindowTitlebarControls: View {
    @EnvironmentObject var store: ProjectStore
    var layout: PaneLayout

    var body: some View {
        // The PDF's own controls only where the PDF is: in Separate Windows they are in its window
        // (and the File and View menus), not repeated here.
        let showsPDF = layout.showsPDF
        TitlebarFit(steps: showsPDF ? PDFControlGroups.steps : 0) {
            PDFControlGroups(pdf: store.panePDF, shown: showsPDF)
            TitlebarDivider().titlebarForms(showsPDF ? 0...PDFControlGroups.steps : nil)
        }
    }
}

/// The project window's last title bar controls, always at its end: what is wrong, and Typeset.
struct TypesetControls: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        TitlebarGroup {
            IssuesButton(reviewing: store.sync.live.reviewing)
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

/// The PDF's controls in the PDF's own window.
struct PDFTitlebarControls: View {
    let pdf: PDFControls

    var body: some View {
        TitlebarFit(steps: PDFControlGroups.steps) { PDFControlGroups(pdf: pdf) }
    }
}

/// Zoom out, fit (to the page or the width, whichever isn't there) and zoom in, then the page in
/// view (a field to go to another).
struct PDFNavigation: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var pdf: PDFControls
    var shown = true

    /// The title bar's middle, which goes with the row after it (`PDFControlGroups`).
    var body: some View {
        TitlebarFit(steps: PDFControlGroups.steps) { group.titlebarForms(shown ? 0...1 : nil) }
    }

    private var group: some View {
        TitlebarGroup {
            Group {
                PDFActions.button("minus.magnifyingglass", "Zoom Out (⌥⌘−)") { pdf.zoom(in: false) }
                let fit = pdf.nextFit
                PDFActions.button(PDFActions.symbol(of: fit), fit == .page ? "Fit to Page (⌥⌘9)" : "Fit to Width (⌥⌘0)") { pdf.zoom(to: fit) }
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
            Button("Fit to Width", systemImage: PDFActions.symbol(of: .width)) { pdf.zoom(to: .width) }
            Button("Fit to Page", systemImage: PDFActions.symbol(of: .page)) { pdf.zoom(to: .page) }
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
    static func symbol(of fit: LeafPDFView.Fit) -> String {
        fit == .page ? "arrow.up.and.down" : "arrow.left.and.right"
    }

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

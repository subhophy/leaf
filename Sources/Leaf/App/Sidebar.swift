import AppKit
import SwiftUI

/// The sidebar: the project's files above the document's outline, and its to-dos when it has
/// any, each under a header that folds it away, in one list, in the editor's colours. A thin
/// bar marks the open file and the outline item around the caret, so the sidebar always says
/// where you are; clicking a row opens or goes to it.
///
/// It is an AppKit source list, as Finder's and Mail's sidebars are: it makes views only for the
/// rows on screen, so an outline of thousands of items costs no more to show, or to move the
/// caret through, than a short one. (A SwiftUI list compared every row on each change, which
/// took a second per caret move at 1,300 items and never finished at 7,000.)
struct Sidebar: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var outline: Outline
    /// The editor's colours, which the rows take so the sidebar reads as part of the same page.
    var palette: EditorPalette

    var body: some View {
        SidebarList(store: store, tree: store.tree, open: store.shownFile ?? store.selection, main: store.mainFile,
                    items: outline.items, mainPath: outline.main, current: outline.current, todos: store.todos,
                    ink: SidebarInk(palette))
            .ignoresSafeArea(.container, edges: .top)       // rows scroll under the title bar, as in a List
            .toolbar(removing: .sidebarToggle)              // only works on the sidebar column; see `TitlebarToolbar`
    }
}

private struct SidebarList: NSViewRepresentable {
    let store: ProjectStore
    let tree: [FileNode]
    let open: URL?
    let main: URL?
    let items: [OutlineItem]
    let mainPath: String?
    let current: OutlineItem.ID?
    let todos: TodoList
    let ink: SidebarInk

    func makeCoordinator() -> SidebarSource { SidebarSource() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView(frame: .zero)
        scroll.wholePoints = true
        scroll.drawsBackground = false
        scroll.documentView = context.coordinator.view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }
}

/// The sidebar's colours, from the editor's: names in the text colour, file icons and section
/// numbers in the command colour (as Finder's sidebar icons take the accent), headers and kinds
/// halfway to the comment colour, places a quarter of the way from the comment colour to the
/// text's (the sidebar's glass is lighter than the editor's paper, so the comment colour itself
/// falls just short of the 4.5:1 floor there), and the open file's or the caret's row marked in
/// the cursor colour.
struct SidebarInk: Equatable {
    let primary, secondary, tertiary, icon: Color
    let here: NSColor
    let signals: Signals

    init(_ p: EditorPalette) {
        primary = Color(nsColor: p.text)
        secondary = Color(nsColor: p.text.blended(withFraction: 0.5, of: p.comment) ?? p.comment)
        tertiary = Color(nsColor: p.comment.blended(withFraction: 0.25, of: p.text) ?? p.comment)
        icon = Color(nsColor: p.command)
        here = p.cursor
        signals = p.signals
    }
}

/// One row of the sidebar. The outline view tells rows apart by identity, so each is an object.
private final class SidebarRow: NSObject {
    enum Section: String { case files = "Files", outline = "Outline", todos = "To Do" }
    enum Kind {
        case header(Section)
        case file(FileNode)
        /// An outline item, with the file it starts if it starts one other than the main file.
        case item(OutlineItem, file: String?)
        case todo(Todo)
        case empty
    }
    let kind: Kind
    var children: [SidebarRow] = []
    init(_ kind: Kind, children: [SidebarRow] = []) { self.kind = kind; self.children = children }

    static func files(_ nodes: [FileNode]) -> [SidebarRow] {
        nodes.map { SidebarRow(.file($0), children: files($0.children ?? [])) }
    }
}

/// The sidebar's rows, kept in step with the project, and what a click on one does.
@MainActor
private final class SidebarSource: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    let view = SidebarOutline()
    private let files = SidebarRow(.header(.files)), items = SidebarRow(.header(.outline)), todos = SidebarRow(.header(.todos))
    private var last: SidebarList?
    private var rowOfItem: [OutlineItem.ID: SidebarRow] = [:]
    /// The headers shown: To Do only while there are to-dos.
    private var sections: [SidebarRow] { last?.todos.isEmpty == false ? [files, items, todos] : [files, items] }
    /// The one author whose to-dos are shown, when the to-dos have several authors.
    private var author: String?
    /// Whether each header is open, remembered across launches.
    private static func expandedKey(_ section: SidebarRow.Section) -> String {
        switch section {
        case .files: "sidebarFiles"
        case .outline: "sidebarOutline"
        case .todos: "sidebarTodos"
        }
    }

    override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("rows"))
        view.addTableColumn(column)
        view.outlineTableColumn = column
        view.headerView = nil
        view.style = .sourceList
        view.rowSizeStyle = .default                // the system's sidebar size, as the user set it
        view.backgroundColor = .clear
        view.floatsGroupRows = false
        view.indentationPerLevel = 14
        view.refusesFirstResponder = true           // typing stays in the editor
        view.dataSource = self
        view.delegate = self
        view.target = self
        view.action = #selector(click)
        view.menu = NSMenu()
        view.menu?.delegate = self
        view.registerForDraggedTypes([.fileURL])
        view.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        view.setDraggingSourceOperationMask(.copy, forLocal: false)
        view.draggingDestinationFeedbackStyle = .none           // the rows of `target` light up instead
        view.dragLeft = { [weak self] in self?.target = nil }
    }

    func update(_ new: SidebarList) {
        let old = last
        last = new
        if let old, old.ink != new.ink { recolour() }
        // Rows have the sidebar's own height. Only the empty outline's note is as tall as its text;
        // measuring every row for it would slow an outline of thousands of items.
        if view.usesAutomaticRowHeights != new.items.isEmpty { view.usesAutomaticRowHeights = new.items.isEmpty }
        if let old {
            if old.tree != new.tree || old.main != new.main {
                let open = expandedFolders(in: files.children)
                files.children = SidebarRow.files(new.tree)
                keepingPlace {
                    view.reloadItem(files, reloadChildren: true)
                    expand(files.children, open)
                }
            }
            if old.items != new.items || old.mainPath != new.mainPath {
                items.children = outlineRows(new)
                view.reloadItem(items, reloadChildren: true)
            }
            if old.todos != new.todos {
                if !new.todos.authors.contains(author ?? "") { author = nil }
                todos.children = todoRows(new)
                if old.todos.isEmpty != new.todos.isEmpty {
                    view.reloadData()
                    expandSections()
                } else {
                    view.reloadItem(todos, reloadChildren: true)
                }
            }
        } else {
            files.children = SidebarRow.files(new.tree)
            items.children = outlineRows(new)
            todos.children = todoRows(new)
            view.reloadData()
            expandSections()
        }
        markHere()
        if new.current != old?.current, view.isItemExpanded(items), let id = new.current,
           let row = rowOfItem[id].map(view.row(forItem:)), row >= 0 {
            view.scrollRowToVisible(row)
        }
    }

    /// Replace rows without moving the list: the folders in them close and open again, and the shorter
    /// list in between would leave it further up.
    private func keepingPlace(_ change: () -> Void) {
        guard let scroll = view.enclosingScrollView else { return change() }
        let clip = scroll.contentView, place = clip.bounds
        change()
        view.tile()                                 // the list's height as it is now
        clip.scroll(to: clip.constrainBoundsRect(place).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func outlineRows(_ s: SidebarList) -> [SidebarRow] {
        let list = s.items
        guard !list.isEmpty else { rowOfItem = [:]; return [SidebarRow(.empty)] }
        let rows = list.indices.map { k in
            let item = list[k]
            // Where a file other than the main one begins, its name.
            let starts = item.file != s.mainPath && (k == 0 || list[k - 1].file != item.file)
            return SidebarRow(.item(item, file: starts ? item.file : nil))
        }
        rowOfItem = Dictionary(rows.compactMap { r in if case .item(let i, _) = r.kind { (i.id, r) } else { nil } },
                               uniquingKeysWith: { a, _ in a })
        return rows
    }

    private func expandSections() {
        for h in sections {
            guard case .header(let section) = h.kind,
                  UserDefaults.standard.object(forKey: Self.expandedKey(section)) as? Bool ?? true else { continue }
            view.expandItem(h)
        }
    }

    /// The to-dos, or the chosen author's.
    private func todoRows(_ s: SidebarList) -> [SidebarRow] {
        s.todos.items.filter { author == nil || $0.author == author }.map { SidebarRow(.todo($0)) }
    }

    private func expandedFolders(in rows: [SidebarRow]) -> Set<URL> {
        Set(rows.flatMap { r -> [URL] in
            guard case .file(let node) = r.kind, view.isItemExpanded(r) else { return [] }
            return [node.url] + expandedFolders(in: r.children)
        })
    }

    private func expand(_ rows: [SidebarRow], _ open: Set<URL>) {
        for r in rows { if case .file(let node) = r.kind, open.contains(node.url) { view.expandItem(r); expand(r.children, open) } }
    }

    /// Whether a row is where you are: the open file, or the outline item around the caret.
    private func isHere(_ row: SidebarRow) -> Bool {
        switch row.kind {
        case .file(let node): node.url == last?.open
        case .item(let item, _): item.id == last?.current
        default: false
        }
    }

    /// Repaint the rows on screen in the new colours (others take them as they come into view).
    private func recolour() {
        guard let ink = last?.ink else { return }
        view.enumerateAvailableRowViews { rowView, _ in
            (rowView as? HereRowView)?.colour = ink.here
            (rowView.view(atColumn: 0) as? SidebarCell)?.ink = ink
        }
    }

    /// Mark the rows on screen (others are marked as they come into view).
    private func markHere() {
        let shown = view.rows(in: view.visibleRect)
        for r in shown.location..<NSMaxRange(shown) {
            guard let rowView = view.rowView(atRow: r, makeIfNecessary: false) as? HereRowView,
                  let row = view.item(atRow: r) as? SidebarRow else { continue }
            rowView.isHere = isHere(row)
        }
    }

    @objc private func click() {
        guard let row = view.item(atRow: view.clickedRow) as? SidebarRow, let store = last?.store else { return }
        switch row.kind {
        case .file(let node) where node.isDirectory:
            view.isItemExpanded(row) ? view.collapseItem(row) : view.expandItem(row)
        case .file(let node): store.select(node.url)
        case .item(let item, _): store.goTo(item)
        case .todo(let todo):
            // Its ring ticks it off, as in Reminders; the rest of the row opens it.
            let x = view.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil).x
            x < view.frameOfCell(atColumn: 0, row: view.clickedRow).minX + RowView.ringWidth ? store.resolve(todo) : store.reveal(todo)
        default: break
        }
    }

    // MARK: Data source

    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarRow)?.children.count ?? sections.count
    }

    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarRow)?.children[index] ?? sections[index]
    }

    // MARK: Dragging files

    /// A file's row can be dragged: to another folder here, which moves it, or out of Leaf.
    func outlineView(_ ov: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        if case .file(let node) = (item as? SidebarRow)?.kind { node.url as NSURL } else { nil }
    }

    /// The files' header or folder that a drag over the sidebar would drop into. Its row lights up,
    /// with all that is listed in it.
    private var target: SidebarRow? {
        didSet {
            guard target !== oldValue else { return }
            markTarget()
            spring?.cancel()
            spring = target.map { row in
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(0.8))
                    if !Task.isCancelled { self?.view.expandItem(row) }
                }
            }
        }
    }
    /// Opens the folder a drag is held over, to reach those in it. (The outline view's own way stops
    /// working once it has opened one, until the drag has been elsewhere.)
    private var spring: Task<Void, Never>?

    /// Where a drop on `row` goes: a folder takes what is dropped on it or on a file in it, and the
    /// project's own folder all else, anywhere in the sidebar. So there is no small spot to hit.
    private func folder(at row: SidebarRow?) -> SidebarRow {
        guard let row, case .file(let node) = row.kind else { return files }
        return node.isDirectory ? row : view.parent(forItem: row) as? SidebarRow ?? files
    }

    private func isTargeted(_ row: SidebarRow) -> Bool {
        var at: SidebarRow? = target == nil ? nil : row
        while let r = at, r !== target { at = view.parent(forItem: r) as? SidebarRow }
        return at != nil
    }

    private func markTarget() {
        view.enumerateAvailableRowViews { rowView, r in
            guard let row = self.view.item(atRow: r) as? SidebarRow else { return }
            (rowView as? HereRowView)?.isTarget = self.isTargeted(row)
        }
    }

    func outlineView(_ ov: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem: Any?, proposedChildIndex: Int) -> NSDragOperation {
        let at = ov.row(at: ov.convert(info.draggingLocation, from: nil))
        let row = folder(at: at < 0 ? nil : ov.item(atRow: at) as? SidebarRow), moves = info.draggingSource as? NSOutlineView === ov
        if moves, let store = last?.store, let folder = url(of: row), !dragged(info).allSatisfy({ store.canMove($0, into: folder) }) {
            target = nil
            return []
        }
        target = row
        ov.setDropItem(row, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return moves ? .move : .copy
    }

    /// The folder of a row that can be a target.
    private func url(of row: SidebarRow) -> URL? {
        if case .file(let node) = row.kind { node.url } else { last?.store.root }
    }

    private func dragged(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func outlineView(_ ov: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex: Int) -> Bool {
        let row = target ?? files
        target = nil
        let urls = dragged(info)
        guard let store = last?.store, let folder = url(of: row), !urls.isEmpty else { return false }
        ov.expandItem(row)                          // so what comes is in view
        if info.draggingSource as? NSOutlineView === ov { store.move(urls, into: folder) } else { store.add(urls, to: folder) }
        return true
    }

    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool {
        switch (item as? SidebarRow)?.kind {
        case .header: true
        case .file(let node): node.isDirectory
        default: false
        }
    }

    // MARK: Delegate

    func outlineView(_ ov: NSOutlineView, isGroupItem item: Any) -> Bool {
        if case .header = (item as? SidebarRow)?.kind { true } else { false }
    }

    func outlineView(_ ov: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }

    func outlineView(_ ov: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let rowView = HereRowView()
        if let ink = last?.ink { rowView.colour = ink.here }
        return rowView
    }

    func outlineView(_ ov: NSOutlineView, didAdd rowView: NSTableRowView, forRow r: Int) {
        guard let rowView = rowView as? HereRowView, let row = ov.item(atRow: r) as? SidebarRow else { return }
        rowView.isHere = isHere(row)
        rowView.isTarget = isTargeted(row)
    }

    func outlineViewItemDidExpand(_ note: Notification) { remember(note, expanded: true) }
    func outlineViewItemDidCollapse(_ note: Notification) { remember(note, expanded: false) }

    private func remember(_ note: Notification, expanded: Bool) {
        guard let row = note.userInfo?["NSObject"] as? SidebarRow, case .header(let section) = row.kind else { return }
        UserDefaults.standard.set(expanded, forKey: Self.expandedKey(section))
    }

    func outlineView(_ ov: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? SidebarRow else { return nil }
        let cell = ov.makeView(withIdentifier: SidebarCell.id, owner: nil) as? SidebarCell ?? SidebarCell()
        cell.toolTip = nil
        if let ink = last?.ink { cell.ink = ink }
        switch row.kind {
        case .header(let section):
            let list = last?.todos ?? TodoList()
            cell.show(.header(section != .todos ? section.rawValue
                              : [section.rawValue, author].compactMap { $0 }.joined(separator: " · ")))
            if section == .todos, list.isShared { cell.toolTip = "Control-click to show one author’s to-dos" }
        case .todo(let todo):
            let list = last?.todos ?? TodoList()
            cell.show(.todo(text: todo.text, place: todo.place(shared: list.isShared && author == nil),
                            symbol: todo.symbol(list.setup), color: Color(nsColor: todo.color(last?.ink.signals ?? .system))))
            cell.toolTip = todo.text
        case .file(let node):
            cell.show(.file(name: node.name, symbol: node.iconName, isMain: node.url == last?.main))
        case .item(let item, let file):
            cell.show(item.isHeading
                          ? .heading(number: item.number ?? "", title: item.title.isEmpty ? "Untitled" : item.title, file: file)
                          : .item(kind: item.tag?.full ?? "", title: item.name, file: file),
                      indent: CGFloat(item.depth) * 14 + (item.isHeading ? 0 : 30))
            cell.toolTip = item.title
        case .empty:
            cell.show(.note("Sections, theorems, labelled equations and figures appear here."))
        }
        return cell
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let row = view.item(atRow: view.clickedRow) as? SidebarRow, let store = last?.store else { return }
        if case .header(.todos) = row.kind { return todoMenu(menu) }
        if case .todo(let todo) = row.kind {
            menu.addItem(MenuAction("Resolve") { store.resolve(todo) })
            if todo.canSwitch(in: store.todos.setup) {
                let shown = todo.isInPDF(store.todos.setup)
                menu.addItem(MenuAction(shown ? "Hide in PDF" : "Show in PDF") { store.setShown(todo, !shown) })
            }
            return
        }
        guard case .file(let node) = row.kind else { return }
        let url = node.url
        if url.pathExtension == "tex", url != last?.main { menu.addItem(MenuAction("Set as Main File") { store.setMainFile(url) }) }
        let folder = node.isDirectory ? url : url.deletingLastPathComponent()
        menu.addItem(MenuAction("New File…") { store.newFile(in: folder) })
        menu.addItem(MenuAction("Add Files…") { [view] in
            view.expandItem(row)                    // so what comes is in view
            store.addFiles(to: folder)
        })
        menu.addItem(.separator())
        menu.addItem(MenuAction("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        menu.addItem(MenuAction("Rename…") { store.rename(url) })
        let move = NSMenuItem(title: "Move To", action: nil, keyEquivalent: "")
        move.submenu = NSMenu()
        for (name, place) in folders where store.canMove(url, into: place) { move.submenu?.addItem(MenuAction(name) { store.move([url], into: place) }) }
        if move.submenu?.items.isEmpty == false { move.submenu?.addItem(.separator()) }
        move.submenu?.addItem(MenuAction("New Folder…") { store.moveToNewFolder([url]) })
        menu.addItem(move)
        menu.addItem(MenuAction("Delete…") { store.delete([url]) })
    }

    /// The project's folders, its own first, each named by its path.
    private var folders: [(name: String, url: URL)] {
        guard let last, let root = last.store.root else { return [] }
        func inside(_ nodes: [FileNode], _ path: String) -> [(name: String, url: URL)] {
            nodes.filter(\.isDirectory).flatMap { [(path + $0.name, $0.url)] + inside($0.children ?? [], path + $0.name + "/") }
        }
        return [(root.lastPathComponent, root)] + inside(last.tree, "")
    }

    /// On the To Do header, with several authors: everyone's to-dos, or one author's.
    private func todoMenu(_ menu: NSMenu) {
        guard let list = last?.todos, list.isShared else { return }
        for name in [nil] + list.authors.map(Optional.some) {
            let item = MenuAction(name ?? "All Authors") { [weak self] in
                guard let self, let last = self.last else { return }
                self.author = name
                self.todos.children = self.todoRows(last)
                self.view.reloadItem(self.todos, reloadChildren: true)
            }
            item.state = name == author ? .on : .off
            menu.addItem(item)
        }
    }
}

/// A menu item that runs a closure.
final class MenuAction: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
    @objc private func fire() { run() }
}

/// The outline view, telling when a drag leaves it or ends, and scrolling while one is held near an end
/// of the list (the system's own margin is behind the title bar, out of a drag's reach).
private final class SidebarOutline: NSOutlineView {
    var dragLeft: () -> Void = {}

    /// While the sidebar is shut, what its scroll view would show: with nothing in view it would drop its rows, and make them
    /// all anew as the sidebar comes back.
    override var visibleRect: NSRect {
        let seen = super.visibleRect
        guard seen.isEmpty, window != nil, let clip = superview as? NSClipView else { return seen }
        let kept = clip.documentVisibleRect.intersection(bounds)
        return kept.isEmpty ? seen : kept
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        scroll(near: convert(sender.draggingLocation, from: nil).y)
        return super.draggingUpdated(sender)
    }

    private func scroll(near y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView, insets = scroll.contentInsets, margin: CGFloat = 32
        let top = clip.bounds.minY + insets.top + margin, bottom = clip.bounds.maxY - insets.bottom - margin
        let past = min(0, y - top) + max(0, y - bottom)          // the further past the margin, the faster
        guard past != 0 else { return }
        let to = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: max(-margin, min(past, margin)) / 2))
        clip.scroll(to: to.origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { super.draggingExited(sender); dragLeft() }
    override func draggingEnded(_ sender: NSDraggingInfo) { dragLeft() }      // AppKit declares it but has none to call
}

/// Where you are: a thin bar in the theme's cursor colour at the row's leading edge, fading into
/// the row. A tint of the same colour, where dragged files would go.
private final class HereRowView: NSTableRowView {
    var isTarget = false { didSet { if isTarget != oldValue { needsDisplay = true } } }
    var isHere = false { didSet { if isHere != oldValue { needsDisplay = true } } }
    var colour: NSColor = .controlAccentColor { didSet { if (isHere || isTarget) && colour != oldValue { needsDisplay = true } } }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        if isTarget {
            colour.withAlphaComponent(0.18).setFill()
            bounds.fill()
        }
        guard isHere else { return }
        colour.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: 2, height: bounds.height).fill()
        NSGradient(starting: colour.withAlphaComponent(0.14), ending: .clear)?
            .draw(in: NSRect(x: bounds.minX + 2, y: bounds.minY, width: bounds.width - 2, height: bounds.height), angle: 0)
    }
}

/// What a row shows.
private enum RowContent {
    case header(String)
    case file(name: String, symbol: String, isMain: Bool)
    /// A heading, with its number in the margin.
    case heading(number: String, title: String, file: String?)
    /// An item by its kind, dimmed, then its title.
    case item(kind: String, title: String, file: String?)
    /// A to-do: its ring, what it says, and where it is, dimmed.
    case todo(text: String, place: String, symbol: String, color: Color)
    /// Text that wraps, in a row as tall as it needs.
    case note(String)
}

private extension RowContent {
    /// Whether the row shows something at its end, which moves with the sidebar's edge.
    var reachesEnd: Bool {
        switch self {
        case .header: false
        case .file(_, _, let isMain): isMain
        case .heading(_, _, let file), .item(_, _, let file): file != nil
        case .todo, .note: true
        }
    }
}

/// A row's contents, drawn by SwiftUI, in the editor's colours (`SidebarInk`).
private struct RowView: View {
    static let notePadding: CGFloat = 6
    /// The to-do ring's room at a row's start, which a click there ticks off.
    static let ringWidth: CGFloat = 22
    let content: RowContent
    let indent: CGFloat
    let ink: SidebarInk?
    /// Told, as the row is laid out, the width it takes to show in full.
    var measured: (CGFloat) -> Void = { _ in }
    @Environment(\.controlActiveState) private var active

    private var primary: AnyShapeStyle { ink.map { AnyShapeStyle($0.primary) } ?? AnyShapeStyle(.primary) }
    private var secondary: AnyShapeStyle { ink.map { AnyShapeStyle($0.secondary) } ?? AnyShapeStyle(.secondary) }
    private var tertiary: AnyShapeStyle { ink.map { AnyShapeStyle($0.tertiary) } ?? AnyShapeStyle(.tertiary) }
    private var icon: AnyShapeStyle { ink.map { AnyShapeStyle($0.icon) } ?? AnyShapeStyle(.tint) }

    /// A name or title, which dims in a window in the background, as in any sidebar.
    private func main(_ text: String) -> some View {
        Text(text).foregroundStyle(active == .inactive ? secondary : primary)
    }

    var body: some View {
        switch content {
        case .header(let title):
            line { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(secondary) }
        case .file(let name, let symbol, let isMain):
            line(.center) {
                Image(systemName: symbol).foregroundStyle(icon).frame(width: 16)
                main(name)
                if isMain {
                    Spacer()
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(tertiary)
                        .accessibilityLabel("Main file")
                }
            }
        case .heading(let number, let title, let file):
            line {
                Text(number).font(.callout.monospacedDigit()).foregroundStyle(icon)
                    .frame(width: 24, alignment: .leading)
                main(title)
                trailing(file)
            }
        case .item(let kind, let title, let file):
            line {
                Text(kind).foregroundStyle(secondary).fixedSize()      // only the title is cut short
                if !title.isEmpty { main(title) }
                trailing(file)
            }
        case .todo(let text, let place, let symbol, let color):
            line {
                Image(systemName: symbol).foregroundStyle(color).frame(width: Self.ringWidth - 6)
                main(text)
                Spacer(minLength: 4)
                Text(place).font(.caption).foregroundStyle(tertiary).truncationMode(.head)
            }
        case .note(let text):
            Text(text).font(.callout).foregroundStyle(tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Self.notePadding)
        }
    }

    private func line(_ alignment: VerticalAlignment = .firstTextBaseline,
                      @ViewBuilder _ parts: () -> some View) -> some View {
        Measured(told: measured) { HStack(alignment: alignment, spacing: 6, content: parts).padding(.leading, indent) }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// Its content as it is, telling the width that has with all the room it wants.
    private struct Measured: Layout {
        let told: (CGFloat) -> Void
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews.first?.sizeThatFits(proposal) ?? .zero
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            guard let row = subviews.first else { return }
            told(row.sizeThatFits(.unspecified).width)
            row.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    /// The file that starts here, at the row's end.
    @ViewBuilder private func trailing(_ file: String?) -> some View {
        if let file {
            Spacer(minLength: 4)
            Text(file).font(.caption).foregroundStyle(tertiary).truncationMode(.head)
        }
    }
}

/// A row's cell: one hosting view, given new contents each time the cell is reused.
private final class SidebarCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("SidebarCell")

    private var content = RowContent.header(""), indent: CGFloat = 0
    private let host = NSHostingView(rootView: RowView(content: .header(""), indent: 0, ink: nil))
    var ink: SidebarInk? { didSet { if ink != oldValue { draw() } } }
    /// The width the row takes to show in full, once laid out.
    private var full: CGFloat = .infinity
    /// Never shown: holds a note's row open, as a hosting view can't say how tall it is at a width.
    private let sizer = NSTextField(wrappingLabelWithString: "")
    private var fitsNote: [NSLayoutConstraint] = []

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        host.sizingOptions = []                     // the row sets the size
        host.autoresizingMask = []
        sizer.font = .preferredFont(forTextStyle: .callout)
        sizer.isHidden = true
        sizer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        addSubview(sizer)
        fitsNote = [sizer.leadingAnchor.constraint(equalTo: leadingAnchor),
                    sizer.trailingAnchor.constraint(equalTo: trailingAnchor),
                    sizer.topAnchor.constraint(equalTo: topAnchor, constant: RowView.notePadding),
                    sizer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RowView.notePadding)]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The contents are only looked at: clicks go to the row, so the outline view handles them.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ size: NSSize) { super.setFrameSize(size); fill() }

    /// The contents fill the cell. But a row that shows in full, with nothing at its end, looks the
    /// same at any width with room for it, so as the sidebar's edge is dragged it is left as it is
    /// (laying every row out again took a good part of each frame).
    private func fill() {
        let same = !content.reachesEnd && min(host.frame.width, bounds.width) >= full && host.frame.height == bounds.height
        if !same, host.frame != bounds { host.frame = bounds }
    }

    private func draw() {
        host.rootView = RowView(content: content, indent: indent, ink: ink) { [weak self] in self?.full = $0 }
    }

    func show(_ content: RowContent, indent: CGFloat = 0) {
        self.content = content
        self.indent = indent
        full = .infinity
        draw()
        fill()
        if case .note(let text) = content {
            sizer.stringValue = text
            NSLayoutConstraint.activate(fitsNote)
        } else {
            NSLayoutConstraint.deactivate(fitsNote)
        }
    }
}

// MARK: - Outline

/// The document's outline, kept up to date as the text changes, and the item the caret is in.
@MainActor
final class Outline: ObservableObject {
    @Published private(set) var items: [OutlineItem] = []
    /// The document's to-dos, read with it, given to `todosRead` when they change.
    private var todos = TodoList()
    var todosRead: ((TodoList) -> Void)?
    /// The innermost item around the caret, in the open file.
    @Published private(set) var current: OutlineItem.ID?
    /// The file the document starts from.
    private(set) var main: String?
    /// The open file (a path inside the project) and the caret's place in it.
    private var file: String?
    private var caret = 0
    private var task: Task<Void, Never>?

    /// Read the document again from `main`, with `open`'s text for the file in the editor: after a
    /// short pause, so typing goes on undisturbed, and off the main thread.
    func refresh(root: URL?, main: String?, open: (path: String, text: String)?) {
        task?.cancel()
        file = open?.path
        self.main = main ?? open?.path
        guard let root, let main = self.main else {
            if !items.isEmpty { items = [] }
            if !todos.isEmpty { todos = TodoList(); todosRead?(todos) }
            locate()
            return
        }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let new = await Task.detached(priority: .utility) { TeXOutline.read(root: root, main: main, open: open) }.value
            guard !Task.isCancelled, let self else { return }
            if new.items != items { items = new.items }
            if new.todos != todos { todos = new.todos; todosRead?(todos) }
            locate()
        }
    }

    func caretMoved(to location: Int) {
        caret = location
        locate()
    }

    /// The last item in the open file that starts at or before the caret and still holds it (a
    /// heading holds everything up to the next one).
    private func locate() {
        var found: OutlineItem.ID?
        for item in items where item.file == file && item.range.location <= caret {
            if item.isHeading || caret <= NSMaxRange(item.range) { found = item.id }
        }
        if found != current { current = found }
    }
}


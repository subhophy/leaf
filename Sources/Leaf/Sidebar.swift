import SwiftUI

/// The sidebar: the project's files above the document's outline, each under a header that
/// folds it away, in one list. The open file and the outline item around the caret are both
/// selected, so the sidebar always says where you are.
struct Sidebar: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var outline: Outline
    @AppStorage("sidebarFiles") private var showsFiles = true
    @AppStorage("sidebarOutline") private var showsOutline = true

    /// A row: a file or folder, or an outline item.
    enum Row: Hashable {
        case file(URL), item(OutlineItem.ID)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: selection) {
                Section(isExpanded: $showsFiles) { FileRows() } header: { SidebarHeader(title: "Files") }
                Section(isExpanded: $showsOutline) { OutlineRows(outline: outline) } header: { SidebarHeader(title: "Outline") }
            }
            .listStyle(.sidebar)
            .onChange(of: outline.current) { _, id in
                if showsOutline, let id { proxy.scrollTo(Row.item(id)) }
            }
        }
        .toolbar(removing: .sidebarToggle)          // only works on the sidebar column; see `TitlebarToolbar`
    }

    /// Choosing a row opens the file or goes to the item; what shows as chosen is always the
    /// open file and the item around the caret.
    private var selection: Binding<Set<Row>> {
        let shown = Set([store.selection.map(Row.file), outline.current.map(Row.item)].compactMap { $0 })
        return Binding(get: { shown }, set: { rows in
            let chosen = rows.subtracting(shown)
            guard chosen.count == 1, let row = chosen.first else { return }
            switch row {
            case .file(let url): store.select(url)
            case .item(let id): if let item = outline.items.first(where: { $0.id == id }) { store.goTo(item) }
            }
        })
    }
}

/// A section's header: a step below the rows in size, not the system's small caption, so it
/// reads as a heading of the list and not as a footnote.
struct SidebarHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
}

struct FileRows: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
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
            .tag(Sidebar.Row.file(node.url))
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
}

// MARK: - Outline

/// The document's outline, kept up to date as the text changes, and the item the caret is in.
@MainActor
final class Outline: ObservableObject {
    @Published private(set) var items: [OutlineItem] = []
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
            locate()
            return
        }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let new = await Task.detached(priority: .utility) { TeXOutline.items(root: root, main: main, open: open) }.value
            guard !Task.isCancelled, let self else { return }
            if new != items { items = new }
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

/// The outline's rows, indented by depth.
struct OutlineRows: View {
    @ObservedObject var outline: Outline

    var body: some View {
        let items = outline.items
        if items.isEmpty {
            Text("Sections, theorems, labelled equations and figures appear here.")
                .font(.callout).foregroundStyle(.tertiary)
                .selectionDisabled()
        }
        ForEach(Array(items.enumerated()), id: \.element.id) { k, item in
            // Where a file other than the main one begins, its name.
            OutlineRow(item: item, file: item.file != outline.main && (k == 0 || items[k - 1].file != item.file)
                                         ? item.file : nil)
                .tag(Sidebar.Row.item(item.id))
                .id(Sidebar.Row.item(item.id))
        }
    }
}

struct OutlineRow: View {
    let item: OutlineItem
    /// The file it starts, if it starts one.
    let file: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let tag = item.tag {
                Text(tag.short.uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 28, alignment: .leading)
                    .help(tag.full)
            }
            // All rows in the list's own weight, as Finder's and Mail's are: indents show the levels.
            Text(item.name.isEmpty ? item.tag?.full ?? "Untitled" : item.name)
                .lineLimit(1)
            if let file {
                Spacer(minLength: 4)
                Text(file).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
            }
        }
        .padding(.leading, CGFloat(item.depth) * 12)
        .help(item.title)
    }
}

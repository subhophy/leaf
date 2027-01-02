import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// All state for one open project: tree, open file, compile results, sync. Each window has its
/// own (see `Projects`).
@MainActor
final class ProjectStore: ObservableObject {
    @Published var root: URL?
    @Published var tree: [FileNode] = []
    /// The text file in the editor.
    @Published var selection: URL? {
        didSet {
            refreshOutline()
            if selection != oldValue { sync.live.fileChanged() }
        }
    }
    /// A file the editor doesn't edit (an image, a PDF), shown in its place until a text file is
    /// chosen again; the editor keeps its text, caret and undo beneath it.
    @Published private(set) var shownFile: URL?
    /// Bumped when `shownFile` changes on disk, so its view shows it again.
    @Published private(set) var shownFileRevision = 0
    private var shownFileDate: Date?
    /// The open file's text. Not published: the editor changes it on every keystroke, and that
    /// must not re-render the window. When Leaf itself replaces it (another file, a pull, a
    /// resolved conflict), `load` bumps `textRevision`, which tells the editor to show it.
    private(set) var text = "" { didSet { refreshOutline() } }
    @Published private(set) var textRevision = 0
    @Published private(set) var dirty = false
    @Published var jumpToLine: Int?

    @Published var config = ProjectConfig()
    /// The file Typeset runs on. The PDF beside it is Leaf's build output from the moment it is
    /// chosen, so sync never pulls Overleaf's copy there, even before the first typeset.
    @Published private(set) var mainFile: URL? {
        didSet {
            if let root, let rel = mainFile.map(Compiler.pdfCopy).flatMap(relativePath) { BuildOutputs.claim(rel, root: root) }
            refreshOutline()
        }
    }
    @Published private(set) var pdfURL: URL?
    @Published private(set) var pdfRevision = 0 { didSet { pdfDate = pdfURL?.modificationDate } }
    /// When the PDF on show was typeset.
    private var pdfDate: Date?
    private var pdfCheck: Task<Void, Never>?
    @Published private(set) var isCompiling = false
    @Published private(set) var issues: [CompileIssue] = []
    /// What could be tidier in the references, which only Check Bibliography lists.
    @Published private(set) var untidyReferences: [CompileIssue] = []
    /// An issue for the editor to go to, with its card (see `reveal`).
    @Published var shownIssue: CompileIssue?
    /// The last issue or to-do revealed, where Next Issue goes on from.
    private var revealedIssue: String?
    /// The document's to-dos, as the outline reads them.
    @Published private(set) var todos = TodoList() { didSet { placePins() } }
    /// Where the PDF shows the to-dos it doesn't typeset (see `TodoPin`).
    @Published private(set) var todoPins: [TodoPin] = []
    private var pinning: Task<Void, Never>?
    /// A to-do for the editor to go to, with its card.
    @Published var shownTodo: Todo.ID?
    /// Edits for the editor to make in the open file (see `make`); once made, a typeset if asked.
    @Published var todoEdits: TodoEdits? {
        didSet { if todoEdits == nil, oldValue?.retypeset == true { retypesetIfShown() } }
    }
    /// The names the project knows (for completion and for issue cards' fixes), kept current.
    let names = NameIndex()
    @Published private(set) var log = ""
    @Published var showLog = false
    @Published private(set) var pdfHighlight: SyncTeXTarget?
    @Published var statusMessage: String?
    @Published var showOverleafPicker = false
    @Published var showCleanup = false
    let cleanup = CodeCleanup()
    /// The list of what is wrong with the references.
    @Published var showBibliography = false
    @Published private(set) var isWritingBibliography = false
    /// The reference being looked up online.
    @Published var lookup: BibQuery?
    @Published var showConflicts = false
    /// Files to ask about (see `askAboutCharacters`); the first one is being asked about.
    private var toAskAbout: [String] = []
    /// The open file changed on disk on the lines you changed here: what `takeInDisk` leaves to you.
    @Published private(set) var overlap: SyncConflict?
    /// The comment or change to go to once its file, just opened, is edited live.
    private var awaitedReview: String?
    /// The editor, which shows the open file.
    private weak var editor: EditorView.Coordinator?
    /// The document's outline, read as you type.
    let outline = Outline()

    let sync = SyncEngine()
    /// Where you were in the project's files, kept for when it is opened again.
    let places = Places()
    /// The PDF beside the editor, and the PDF in its own window (Separate Windows).
    let panePDF = PDFControls(), windowPDF = PDFControls()
    /// The view of `shownFile`.
    let filePDF = PDFControls()
    /// The PDF this window's layout shows.
    var shownPDF: PDFControls { look.layout == .windows ? windowPDF : panePDF }
    /// The PDF the View menu's zoom acts on: a file shown in the editor's place while it has the
    /// keys, else the layout's.
    var zoomedPDF: PDFControls { filePDF.hasKeys ? filePDF : shownPDF }
    /// This window's look: Leaf's, with the view kept with the project (see `LookPrefs`).
    let look = LookPrefs()

    /// The open file's contents as last read from or written to disk.
    private var savedText = ""
    /// The last save failed, and you know.
    private var saveFailed = false
    /// When the oldest edit not saved yet was made.
    private var dirtySince = Date.distantPast
    private var autosaveTask: Task<Void, Never>?
    /// The check of cached pictures that follows a typeset (`FigureCache.check`).
    private var figureCheck: Task<Void, Never>?
    private var watcher: DirectoryWatcher?

    var engine: TeXEngine {
        get { TeXEngine(rawValue: config.engine) ?? .pdflatex }
        set { configure { $0.engine = newValue.rawValue } }
    }

    /// The first window's store, for scripted runs (`Bench`).
    static weak var current: ProjectStore?
    /// The window showing this project.
    weak var window: NSWindow?
    /// The PDF's own window, in the Separate Windows layout (see `PDFWindow`).
    weak var pdfWindow: NSWindow? { didSet { if pdfWindow != nil { pdfWindowRequested = nil } } }
    /// When the PDF window was asked for and hasn't appeared yet, so it isn't asked for twice.
    private var pdfWindowRequested: Date?
    /// The PDF window is being opened or brought back from the Dock: the editor keeps the
    /// keyboard (see `PDFWindowHooks`).
    var refocusEditorAfterPDFWindow = false

    init() {
        if Self.current == nil { Self.current = self }
        sync.onRemoteChange = { [weak self] in self?.applyRemoteChange() }
        sync.willSync = { [weak self] in self?.saveNow(quietly: true) }
        sync.onConflict = { [weak self] in self?.showConflicts = true }
        sync.onUneditable = { [weak self] in self?.askAboutCharacters(in: $0) }
        sync.live.host = self
        sync.live.reviewing.report = { Self.alert($0, $1) }
        outline.todosRead = { [weak self] in self?.todos = $0 }
    }

    func focus() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Shows the PDF window, opening it or bringing it back from the Dock if need be. Typing goes
    /// on in the editor: the PDF window is for looking at.
    func openPDFWindow() {
        if pdfWindow?.isMiniaturized ?? true { refocusEditorAfterPDFWindow = true }
        if let pdfWindow {
            if pdfWindow.isMiniaturized { pdfWindow.deminiaturize(nil) }
            if pdfWindow.isOrderedOut {
                // As a new one opens: in its place, at the pages last read, and once they are drawn.
                PDFWindow.place(pdfWindow, for: self)
                panePDF.view?.keepPlaceIfShown()
                if let pdfURL, let spot = places[pdf: pdfURL] { windowPDF.view?.go(to: spot) }
                windowPDF.view?.whenDrawn { [weak self] in
                    if let self, self.look.layout == .windows { self.pdfWindow?.orderFront(nil) }
                }
            } else {
                pdfWindow.orderFront(nil)
            }
            return
        }
        if let t = pdfWindowRequested, Date().timeIntervalSince(t) < 2 { return }     // on its way
        if let root { pdfWindowRequested = Date(); Projects.openPDFWindow(for: root) }
    }

    /// Typesetting shows its result: the PDF comes into view whatever the layout. Editor Only
    /// becomes Editor and PDF; in Separate Windows the PDF window opens, or comes to the front.
    /// Typing goes on in the editor.
    func showPDF() {
        switch look.layout {
        case .split, .pdf: break
        case .editor: look.layout = .split
        case .windows: openPDFWindow()
        }
    }

    /// Another view: the PDF window goes out of sight, kept for the next time, as making one takes far longer than showing
    /// it. (In full screen, in the Dock or under a sheet it is no plain window to take off the screen: it closes.)
    func hidePDFWindow() {
        guard let w = pdfWindow, !w.isMiniaturized, !w.styleMask.contains(.fullScreen), w.attachedSheet == nil else {
            return closePDFWindow()
        }
        guard !w.isOrderedOut else { return }
        windowPDF.view?.keepPlaceIfShown()
        w.orderOut(nil)
    }

    func closePDFWindow() {
        pdfWindowRequested = nil
        guard let w = pdfWindow else { return }
        pdfWindow = nil
        w.close()
    }

    /// The window is closing: save, and stop watching and syncing the folder.
    func close() {
        closePDFWindow()
        if !saveNow(quietly: true) { _ = giveUpText(canCancel: false) }
        keepPlaces()
        places.open(nil)
        autosaveTask?.cancel()
        figureCheck?.cancel()
        watcher = nil
        names.open(nil)
        pdfCheck?.cancel()
        sync.close()
        Projects.didClose(self)
    }

    /// Save what is open and where you are in it, for when the project is opened again.
    func keepPlaces() {
        editor?.keepPlace()
        for pdf in [panePDF, windowPDF, filePDF] { pdf.view?.keepPlaceIfShown() }
        places.save(open: selection, shown: shownFile)
    }

    // MARK: Opening

    func chooseFolder() { Self.chooseFolder(from: self) }

    /// File ▸ Open Project…, from the front window (nil: none).
    static func chooseFolder(from store: ProjectStore?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Project"
        panel.message = "Choose the folder that holds your LaTeX project"
        if panel.runModal() == .OK, let url = panel.url { Projects.open(url, from: store) }
    }

    /// Show the project in `url` in this store's window. To open one as the person asked, so it
    /// gets its own window, use `Projects.open`.
    func open(_ url: URL) {
        saveNow()
        keepPlaces()
        closeFile()                                       // nothing of the previous project stays open
        look.project = Projects.key(url)
        root = url
        places.open(url)
        Projects.didOpen(self, url)
        config = ProjectConfig.load(root: url)
        refreshTree()
        mainFile = config.mainFile.map { url.appendingPathComponent($0) }
            ?? Compiler.detectMainFile(in: url)
        names.open(url)
        if let mainFile { names.typesetDone(main: mainFile.lastPathComponent) }
        pdfURL = typesetPDF
        pdfRevision += 1
        (issues, untidyReferences) = ([], [])
        let left = places.left                            // what you had open last time, else the main file
        if let text = left.open ?? mainFile { select(text) }
        if let shown = left.shown { select(shown) }
        sync.open(root: url)
        watcher = DirectoryWatcher(url: url) { [weak self] in self?.folderChanged($0) }
    }

    /// Download an Overleaf project into `parent/<name>`, link it for sync and open it.
    /// If this Mac already has a folder linked to the project (open in a window, or in `parent`),
    /// that folder opens instead, and its sync brings it up to date: no second copy.
    func openFromOverleaf(_ project: OverleafProject, into parent: URL, byGit: Bool = false) async throws {
        if let existing = Self.localCopy(of: project.id, in: parent) {
            Projects.open(existing, from: self)
            return
        }
        let safe = project.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var dest = parent.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {      // never overwrite an existing folder
            dest = parent.appendingPathComponent("\(safe) \(n)"); n += 1
        }
        func link(_ config: inout ProjectConfig) {
            config.kind = .overleaf
            config.overleafProjectId = project.id
            config.usesGit = byGit ? true : nil
        }
        var linked = ProjectConfig()
        link(&linked)
        guard let backend = linked.makeBackend(root: dest) else { throw SyncError.authExpired }
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        do {
            try await backend.downloadSnapshot(into: dest, here: nil)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        let cfg = ProjectConfig.update(root: dest, link)
        SyncState.markInSync(root: dest, link: cfg.link!)
        Projects.open(dest, from: self)
    }

    /// A folder already linked to Overleaf project `id`: an open window's, else one directly in
    /// `parent` (where "Open from Overleaf…" puts them).
    static func localCopy(of id: String, in parent: URL) -> URL? {
        func linked(_ c: ProjectConfig) -> Bool { c.kind == .overleaf && c.overleafProjectId == id }
        if let open = Projects.stores.first(where: { linked($0.config) }), let root = open.root { return root }
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return folders.sorted { $0.path < $1.path }.first { linked(ProjectConfig.load(root: $0)) }
    }

    /// File ▸ New Project…: a new folder holding a minimal `main.tex`, opened at once (in the
    /// front window if it has no project yet, else in a new one).
    static func newProject(from store: ProjectStore?) {
        let panel = NSSavePanel()
        panel.title = "New Project"
        panel.prompt = "Create"
        panel.nameFieldLabel = "Project:"
        panel.nameFieldStringValue = "Untitled Paper"
        panel.message = "Leaf makes a folder with this name, holding main.tex."
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else {      // the panel offers to replace; never do
            return alert("“\(url.lastPathComponent)” already exists.", "Choose another name, or open it with Open Project….")
        }
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            try Self.mainTemplate.write(to: url.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        Projects.open(url, from: store) { $0.jumpToLine = 10 }
    }

    static let mainTemplate = """
        \\documentclass{article}
        \\usepackage{amsmath, amssymb}

        \\title{Untitled}
        \\author{}
        \\date{}

        \\begin{document}
        \\maketitle

        \\end{document}

        """

    /// File ▸ New File…: an empty file anywhere inside the project (the panel can make folders).
    /// With no project open, a document anywhere: its folder opens as the project.
    func newFile(in folder: URL? = nil) {
        let panel = NSSavePanel()
        panel.title = "New File"
        panel.prompt = "Create"
        panel.directoryURL = folder ?? root
        panel.nameFieldStringValue = root == nil ? "main.tex" : "untitled.tex"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let root, relativePath(url) == nil {
            return alert("Choose a place inside the project folder.", "“\(root.lastPathComponent)” holds the project's files.")
        }
        if !FileManager.default.fileExists(atPath: url.path) {      // an existing file is opened, never emptied
            let contents = root == nil && url.pathExtension == "tex" ? Data(Self.mainTemplate.utf8) : Data()
            guard FileManager.default.createFile(atPath: url.path, contents: contents) else {
                return alert("Couldn't create “\(url.lastPathComponent)”.", "Check that the folder is writable.")
            }
        }
        guard root != nil else { return Projects.open(url.deletingLastPathComponent(), from: self) { $0.select(url) } }
        refreshTree()
        select(url)
        sync.noteSaved()
    }

    // MARK: Adding and removing files

    /// File ▸ Add Files…: copy files or folders into `folder` (the project's own by default).
    func addFiles(to folder: URL? = nil) {
        guard let folder = folder ?? root else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose files or folders to copy into “\(folder.lastPathComponent)”"
        if panel.runModal() == .OK { add(panel.urls, to: folder) }
    }

    /// Copy `items` into `folder` of the project (see `Arrival`), as one step to undo.
    func add(_ items: [URL], to folder: URL) {
        guard let root, saveNow() else { return }
        Task {
            do {
                let arrival = try await Task.detached(priority: .userInitiated) { try Arrival(items, for: folder) }.value
                defer { arrival.discard() }
                guard self.root == root else { return }
                var replacing = false
                if !arrival.clashes.isEmpty {
                    guard let answer = await askToReplace(arrival.clashes), self.root == root else { return }
                    replacing = answer
                }
                let placed = try LeafFolder.exclusively(root) { try arrival.place(replacing: replacing) }
                if !placed.isEmpty {
                    refreshTree()
                    sync.noteSaved()
                    offerUndo(items.count == 1 ? "Add “\(items[0].lastPathComponent)”" : "Add \(items.count) Items") { await $0.takeBack(placed) }
                }
                if !arrival.leftOut.isEmpty {
                    focus()
                    alert("\(Self.list(arrival.leftOut)) \(arrival.leftOut.count == 1 ? "wasn't" : "weren't") added.",
                          "Leaf doesn't show or sync the files TeX makes itself, or files whose names start with a dot.")
                }
            } catch {
                focus()
                alert("Couldn't add \(Self.list(items.map(\.lastPathComponent))).", error.localizedDescription)
            }
        }
    }

    /// Whether to replace `files` with those being added (true) or add only the others (false); nil: neither.
    private func askToReplace(_ files: [URL]) async -> Bool? {
        focus()
        let ask = NSAlert(), one = files.count == 1
        ask.messageText = "\(Self.list(files.map(\.lastPathComponent))) \(one ? "is" : "are") already in the project."
        ask.informativeText = "The \(one ? "file" : "files") being added \(one ? "has" : "have") other contents. "
            + "If you replace \(one ? "it" : "them"), the \(one ? "one" : "ones") in the project \(one ? "goes" : "go") to the Trash."
        ask.addButton(withTitle: "Replace")
        ask.addButton(withTitle: "Cancel")
        ask.addButton(withTitle: one ? "Skip This File" : "Skip These Files")
        switch await ask.answer() {
        case .alertFirstButtonReturn: return true
        case .alertThirdButtonReturn: return false
        default: return nil
        }
    }

    /// Undo an `add`: what it added goes to the Trash, what it replaced comes back.
    private func takeBack(_ placed: [Arrival.Placed]) async {
        guard await delete(placed.filter(\.isNew).map(\.url), undoing: true), let root else { return }
        do { try LeafFolder.exclusively(root) { for p in placed where !p.isNew { try p.takeBack() } } }
        catch { alert("Couldn't bring back every file that was replaced.", error.localizedDescription) }
        refreshTree()
        sync.noteSaved()
    }

    /// Delete files or folders of the project, once you have said yes: to the Trash here, and for good on
    /// Overleaf with the next sync. One step to undo.
    func delete(_ urls: [URL]) { Task { await delete(urls, undoing: false) } }

    /// `undoing` an `add` asks only about files that are online by now. Whether it was done.
    private func delete(_ urls: [URL], undoing: Bool) async -> Bool {
        guard !urls.isEmpty else { return true }
        guard let root, saveNow() else { return false }
        let paths = urls.filter { $0.isFolderOnDisk != nil }.compactMap(relativePath)
        func goes(_ path: String) -> Bool { paths.contains { path == $0 || path.hasPrefix($0 + "/") } }
        guard !sync.conflicts.contains(where: { goes($0.path) }) else {
            alert("Choose a version first.", "A file you are deleting was changed here and on Overleaf. Once you have chosen what to keep, it can be deleted.")
            return false
        }
        let online = paths.contains(where: sync.isOnline)
        if online || !undoing {
            let edits = await references(to: paths.map { FileMove(from: $0, to: ".deleted/" + $0) })
            guard self.root == root, await askToDelete(paths, online: online, named: edits.filter { !$0.file.hasPrefix(".deleted/") }),
                  self.root == root else { return false }
        }
        guard saveNow() else { return false }                 // typed since
        let closes = selection.flatMap(relativePath).map(goes) ?? false, endsMain = mainFile.flatMap(relativePath).map(goes) ?? false
        var trashed: [(path: String, trashed: URL)] = [], failure: Error?
        do {
            trashed = try sync.delete(paths, in: root)
        } catch { failure = error }
        if endsMain, mainFile?.isFolderOnDisk == nil {
            mainFile = Compiler.detectMainFile(in: root)
            configure { $0.mainFile = nil }
        }
        if closes, selection?.isFolderOnDisk == nil {
            closeFile()
            if let mainFile { select(mainFile) }
        }
        if !undoing, !trashed.isEmpty {
            offerUndo("Delete \(Self.list(paths.map { ($0 as NSString).lastPathComponent }))") { [trashed] in $0.putBack(trashed) }
        }
        refreshTree()
        sync.noteSaved()
        if let failure { alert("Couldn't move everything to the Trash.", failure.localizedDescription) }
        return failure == nil
    }

    /// The warning before `paths` are deleted. `online`: on Overleaf too; `named`: where the sources name them.
    private func askToDelete(_ paths: [String], online: Bool, named: [TodoEdit]) async -> Bool {
        focus()
        let ask = NSAlert(), one = paths.count == 1
        let folder = one ? root?.appendingPathComponent(paths[0]) : nil, inside = folder?.isFolderOnDisk == true ? Snapshot.listFiles(folder!).count : 0
        ask.alertStyle = .warning
        ask.messageText = "Delete \(Self.list(paths.map { ($0 as NSString).lastPathComponent }))"
            + (inside == 0 ? "?" : inside == 1 ? " and the file in it?" : " and the \(inside) files in it?")
        var info = online ? ["This deletes \(one && inside == 0 ? "it" : "them") on Overleaf too, for everyone in the project. Your copy goes to the Trash."]
            : ["\(one ? "It goes" : "They go") to the Trash."]
        if let first = named.first {
            info.append((named.count == 1 ? "“\(first.file)” still uses “\(first.old ?? "")”" : "\(named.count) places in the project still use what you are deleting, for example “\(first.old ?? "")” in “\(first.file)”")
                + ", so LaTeX won't find it.")
        }
        ask.informativeText = info.joined(separator: "\n\n")
        let delete = ask.addButton(withTitle: online ? "Delete Everywhere" : "Delete")
        delete.hasDestructiveAction = true
        if online { delete.keyEquivalent = "" }               // not by a stray Return
        ask.addButton(withTitle: "Cancel")
        return await ask.answer() == .alertFirstButtonReturn
    }

    /// Undo a `delete`.
    private func putBack(_ trashed: [(path: String, trashed: URL)]) {
        guard let root else { return }
        do { try sync.putBack(trashed, in: root) }
        catch { alert("Couldn't put everything back.", error.localizedDescription) }
        refreshTree()
        sync.noteSaved()
    }

    /// A change to the project's files as one step to undo. If another file is about to open with it, the
    /// editor drops its steps as that one comes in, so this one waits until then.
    private func offerUndo(_ name: String, _ undo: @escaping @MainActor (ProjectStore) async -> Void) {
        if let editor, editor.revision != textRevision { stepToOffer = { $0.offerUndo(name, undo) }; return }
        editor?.textView?.breakUndoCoalescing()              // typing before and after stay steps of their own
        // Once Undo itself is done, as taking back may have something to say.
        window?.undoManager?.registerUndo(withTarget: self) { store in Task { @MainActor in await undo(store) } }
        window?.undoManager?.setActionName(name)
    }
    private var stepToOffer: ((ProjectStore) -> Void)?
    /// The last change to several files at once, in the project at `root`.
    private var lastRewrite: (root: URL, old: [String: String], new: [String: String], name: String)?

    /// The editor has dropped its steps for another file, and with them the last change to several files. It can
    /// still be taken back from there, as long as they all read as it left them.
    private func offerLastRewrite() {
        guard let last = lastRewrite, last.root == root, let undo = window?.undoManager,
              last.new.allSatisfy({ String(textFile: last.root.appendingPathComponent($0)) == $1 }) else { return }
        undo.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                if store.root == last.root, store.rewrite(last.old, from: last.new, name: last.name) { return }
                store.alert("“\(last.name)” can’t be undone.", "One of its files has changed since.")
            }
        }
        undo.setActionName(last.name)
    }

    // MARK: Moving and renaming files

    /// Whether `url` can go into `folder`: it isn't there already, and isn't that folder or one it is in.
    func canMove(_ url: URL, into folder: URL) -> Bool {
        let from = Projects.key(url), to = Projects.key(folder)
        return relativePath(url) != nil && Projects.key(url.deletingLastPathComponent()) != to && from != to && !to.hasPrefix(from + "/")
    }

    /// Move files or folders of the project into `folder`, here and on Overleaf.
    func move(_ urls: [URL], into folder: URL) {
        let to = relativePath(folder).map { $0 + "/" } ?? ""
        move(urls.filter { canMove($0, into: folder) }.compactMap { url in
            relativePath(url).map { FileMove(from: $0, to: to + url.lastPathComponent) }
        })
    }

    /// Ask for another name for a file or folder of the project, and rename it, here and on Overleaf.
    func rename(_ url: URL) {
        guard let path = relativePath(url) else { return }
        let old = url.lastPathComponent
        // What you mostly change is the name without its ending.
        let part = url.isFolderOnDisk == true ? old : (old as NSString).deletingPathExtension
        guard let new = askForName("Rename “\(old)”", "", old, selecting: part, button: "Rename"), new != old else { return }
        let folder = (path as NSString).deletingLastPathComponent
        move([FileMove(from: path, to: (folder as NSString).appendingPathComponent(new))])
    }

    /// Make `moves` in the project. If the sources name any of what moves, asks whether to change those
    /// names too, unless `updating` says.
    private func move(_ moves: [FileMove], updating: Bool? = nil) {
        guard let root, let first = moves.first, saveNow() else { return }
        let verb = first.isRename ? "Rename" : "Move"
        if let taken = moves.first(where: { $0.isTaken(in: root) }) {
            let place = root.appendingPathComponent(taken.to)
            return alert("“\(place.deletingLastPathComponent().lastPathComponent)” already has something named “\(place.lastPathComponent)”.", "Nothing was \(verb.lowercased())d.")
        }
        if sync.conflicts.contains(where: { c in moves.contains { $0.moved(c.path) != nil } }) {
            return alert("Choose a version first.", "A file you want to \(verb.lowercased()) was changed here and on Overleaf. Choose what to keep, then \(verb.lowercased()) it.")
        }
        let main = mainFile.flatMap(relativePath)
        Task {
            var edits = await references(to: moves), update = updating ?? false
            if updating == nil, !edits.isEmpty {
                guard self.root == root, let answer = await askToUpdate(edits, for: moves) else { return }
                update = answer
                edits = await references(to: moves)          // others may have written meanwhile
            }
            guard self.root == root else { return }
            do { try sync.move(moves, in: root) } catch {
                alert("Couldn't \(verb.lowercased()) \(Self.list(moves.map { ($0.from as NSString).lastPathComponent })).", error.localizedDescription)
                followMoves()
                return refreshTree()
            }
            followMoves()
            if let main, let new = moves.lazy.compactMap({ $0.moved(main) }).first { setMainFile(root.appendingPathComponent(new)) }
            offerUndo("\(verb) \(Self.list(moves.map { ($0.from as NSString).lastPathComponent }))") { [update] in
                $0.move(moves.reversed().map { FileMove(from: $0.to, to: $0.from) }, updating: update)
            }
            if update { make(edits, name: "Update File Names", retypeset: false) }
            refreshTree()
            sync.noteSaved()
        }
    }

    /// The places in the sources that name files `moves` moves, and how they read after.
    private func references(to moves: [FileMove]) async -> [TodoEdit] {
        guard let root else { return [] }
        let main = mainFile.flatMap(relativePath), open = selection.flatMap(relativePath), text = self.text
        return await Task.detached(priority: .userInitiated) { () -> [TodoEdit] in
            let files = Snapshot.listFiles(root)
            var sources: [String: String] = [:]
            for f in files where ["tex", "ltx", "sty", "cls"].contains((f as NSString).pathExtension.lowercased()) {
                sources[f] = f == open ? text : String(textFile: root.appendingPathComponent(f))
            }
            return FileReferences.edits(for: moves, in: sources, files: Set(files), main: main)
                .map { TodoEdit(file: $0.file, range: $0.range, old: $0.old, new: $0.new) }
        }.value
    }

    /// Whether to change the names in the sources with the move; nil: don't move.
    private func askToUpdate(_ edits: [TodoEdit], for moves: [FileMove]) async -> Bool? {
        let ask = NSAlert(), one = edits.count == 1, verb = moves[0].isRename ? "Rename" : "Move", doing = verb.lowercased().dropLast() + "ing"
        ask.messageText = one ? "One place in the project names what you are \(doing)." : "\(edits.count) places in the project name what you are \(doing)."
        ask.informativeText = "Leaf can change \(one ? "it" : "them") to match, for example “\(edits[0].old ?? "")” to “\(edits[0].new)”. "
            + "Otherwise LaTeX won't find the \(moves.count == 1 ? "file" : "files")."
        ask.addButton(withTitle: "\(verb) and Update")
        ask.addButton(withTitle: "Cancel")
        ask.addButton(withTitle: "\(verb) Only")
        switch await ask.answer() {
        case .alertFirstButtonReturn: return true
        case .alertThirdButtonReturn: return false
        default: return nil
        }
    }

    /// The open file is no longer where it was: if it was moved, by any copy of Leaf, go with it.
    private func followMoves() {
        func follow(_ url: URL?) -> URL? {
            guard let root, let url, let path = relativePath(url), !FileManager.default.holds(path, in: root) else { return nil }
            let new = [FileMove].recent(root).moved(path)
            return new != path && FileManager.default.holds(new, in: root) ? root.appendingPathComponent(new) : nil
        }
        if let new = follow(mainFile) { mainFile = new }
        if let new = follow(selection) { selection = new }
        if let new = follow(shownFile) { show(new) }
    }

    /// Ask for the name of a new folder in the project's own and move `urls` into it.
    func moveToNewFolder(_ urls: [URL]) {
        guard let root, let name = askForName("New Folder", "\(Self.list(urls.map(\.lastPathComponent))) \(urls.count == 1 ? "moves" : "move") into it.",
                                              "", button: "Move") else { return }
        move(urls, into: root.appendingPathComponent(name))
    }

    /// Ask for the name of a file or folder, starting from `name` with `selecting` of it selected; nil: cancelled,
    /// or a name that Leaf or Overleaf can't use.
    private func askForName(_ title: String, _ info: String, _ name: String, selecting: String = "", button: String) -> String? {
        let ask = NSAlert(), field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        ask.messageText = title
        ask.informativeText = info
        field.stringValue = name
        ask.accessoryView = field
        ask.addButton(withTitle: button)
        ask.addButton(withTitle: "Cancel")
        ask.window.initialFirstResponder = field
        // Once the alert has given the field the keys, which selects all of it.
        RunLoop.main.perform(inModes: [.modalPanel]) {
            MainActor.assumeIsolated { field.currentEditor()?.selectedRange = NSRange(location: 0, length: (selecting as NSString).length) }
        }
        guard ask.runModal() == .alertFirstButtonReturn else { return nil }
        let new = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return nil }
        if let problem = FileNode.problem(withName: new) { alert("“\(new)” can't be a name here.", problem); return nil }
        return new
    }

    /// “a.png”, or “a.png” and 3 more.
    private static func list(_ names: [String]) -> String {
        "“\(names.first ?? "")”" + (names.count > 1 ? " and \(names.count - 1) more" : "")
    }

    /// Whether the open folder can be put on Overleaf as a new project (it isn't linked to one).
    var canPutOnOverleaf: Bool {
        root != nil && !(config.kind == .overleaf && !(config.overleafProjectId ?? "").isEmpty)
    }

    /// Create a new Overleaf project from this folder and link the folder to it. The files go up
    /// in one zip, as Overleaf's own "Upload Project" sends them; Leaf's `.leaf/`, hidden files
    /// and build debris stay here.
    func putOnOverleaf() {
        guard let root, canPutOnOverleaf else { return }
        guard let cookie = OverleafSession.load() else {
            return alert("Sign in to Overleaf first.", "Open Sync Settings…, choose Overleaf and sign in; then try again.")
        }
        saveNow()
        // What Overleaf's editor can't hold waits for the first sync, which asks about it.
        let files = Snapshot.listFiles(root).filter { p in (try? Data(contentsOf: root.appendingPathComponent(p))).map { !RareCharacters.areIn($0, of: p) } ?? true }
        let name = root.lastPathComponent, ask = NSAlert()
        ask.messageText = "Create “\(name)” on Overleaf?"
        ask.informativeText = "Leaf uploads this folder's \(files.count) file\(files.count == 1 ? "" : "s") to a new "
            + "project in your Overleaf account and links the folder to it, so later edits sync both ways."
        ask.addButton(withTitle: "Create Project")
        ask.addButton(withTitle: "Cancel")
        guard ask.runModal() == .alertFirstButtonReturn else { return }

        statusMessage = "Creating “\(name)” on Overleaf…"
        Task {
            let fm = FileManager.default
            let tmp = fm.scratchFolder("new")
            defer { try? fm.removeItem(at: tmp) }
            do {
                // Overleaf descends into the zip's lone top-level folder, so the project gets
                // exactly this folder's layout (even when that is itself a single folder).
                let (stage, zip) = try await Self.zipSources(files, of: root, named: name, in: tmp)
                let made = try await OverleafWebBackend.createProject(name: name, zip: zip, cookie: cookie)

                func link(_ config: inout ProjectConfig) {
                    config.kind = .overleaf
                    config.overleafProjectId = made.id
                    config.usesGit = nil
                    config.rootFolderId = nil
                }
                var linked = ProjectConfig.load(root: root)
                link(&linked)
                // The last shared state is what was sent, limited to what Overleaf kept. If that
                // can't be read now, nothing is shared yet: the first sync then only adds or asks.
                let remote = tmp.appendingPathComponent("remote")
                try fm.createDirectory(at: remote, withIntermediateDirectories: true)
                let kept: Set<String> = (try? await linked.makeBackend(root: root)?.downloadSnapshot(into: remote, here: nil)) != nil
                    ? Set(Snapshot.listFiles(remote)) : []
                SyncState.markInSync(root: root, link: linked.link!, source: stage, only: kept)
                // The link itself last: any window on the folder syncs as soon as it is there.
                let cfg = ProjectConfig.update(root: root, link)
                guard self.root == root else { return }           // another project was opened meanwhile
                config = cfg
                sync.reconfigure()                                // relinks the engine and syncs
                sync.note("created the Overleaf project “\(made.name)” from this folder")
                flash("“\(name)” is now on Overleaf" + (made.name == name ? "" : " as “\(made.name)”"))
            } catch {
                statusMessage = nil
                alert("Couldn't create the project on Overleaf.", error.localizedDescription)
            }
        }
    }

    /// Copy `files` of `root` into `tmp/files/<name>/` and zip that folder as `tmp/<name>.zip`, so
    /// unzipping gives one folder with the project's layout.
    private static func zipSources(_ files: [String], of root: URL, named name: String,
                                   in tmp: URL) async throws -> (stage: URL, zip: URL) {
        let stage = tmp.appendingPathComponent("files").appendingPathComponent(name)
        try FileManager.default.copy(files, from: root, to: stage)
        let zip = tmp.appendingPathComponent(name + ".zip")
        let z = await Shell.run("zip", ["-q", "-r", "-X", zip.path, name], cwd: stage.deletingLastPathComponent())
        guard z.ok else { throw SyncError.remote("Couldn't zip the project: \(z.stderr)") }
        return (stage, zip)
    }

    private func alert(_ message: String, _ info: String) { Self.alert(message, info) }

    private static func alert(_ message: String, _ info: String) {
        let a = NSAlert()
        a.messageText = message
        a.informativeText = info
        Task { await a.answer() }
    }

    private var scan: Task<Void, Never>?, scanAgain = false

    /// Rescan the folder, off the main thread (the watcher calls this on every write in it, builds
    /// included; calls during a scan make one more). The tree is published only when it really
    /// changed, so saves and typesets don't redraw the window.
    func refreshTree() {
        scanAgain = true
        if scan == nil {
            scan = Task { [weak self] in
                while let root = self?.root, self?.scanAgain == true {
                    self?.scanAgain = false
                    let t = await Task.detached(priority: .userInitiated) { FileNode.scan(root).children ?? [] }.value
                    if let self, root == self.root, t != tree { tree = t }
                }
                self?.scan = nil
            }
        }
        refreshOutline()                      // a file it reads in may have changed
        if let file = shownFile {
            let date = file.modificationDate
            if date == nil { show(nil) } else if date != shownFileDate { shownFileDate = date; shownFileRevision += 1 }
        }
    }

    /// Read the outline again: from the main file, with the open file as the editor has it.
    private func refreshOutline() {
        outline.refresh(root: root, main: mainFile.flatMap(relativePath),
                        open: selection.flatMap { url in relativePath(url).map { ($0, text) } })
    }

    /// Go to an item of the outline: its file, at its line.
    func goTo(_ item: OutlineItem) { goTo(file: item.file, line: item.line) }

    func goTo(file: String, line: Int) {
        guard let root else { return }
        select(root.appendingPathComponent(file))
        jumpToLine = line
    }

    /// Leave the open file, without saving it.
    private func closeFile() {
        show(nil)
        open(nil, "")
    }

    /// Give the editor `file` (nil: none), which reads `s`.
    private func open(_ file: URL?, _ s: String) {
        selection = file
        text = s
        textRevision += 1                                 // even for the same text: it is another file's
        savedText = s
        dirty = false
    }

    func select(_ url: URL) {
        guard url.isFolderOnDisk == false else { return }
        guard Self.isTextFile(url) else { return show(url) }
        show(nil)
        // Selecting the open file again (the sidebar re-asserts its selection when it redraws)
        // must not reload it: that used to reset the caret and scroll position while you typed.
        // The same file however it is named (a symlinked folder, SyncTeX's resolved paths).
        if let selection, Projects.key(url) == Projects.key(selection) { return }
        guard saveNow() else { return }                   // your text here has nowhere else to be yet
        guard let s = String(textFile: url) ?? (url.isFolderOnDisk == nil ? "" : nil) else {
            return alert("Couldn't open “\(url.lastPathComponent)”.",
                         "Leaf can't read it. The file may still be in iCloud, or closed to your account.")
        }
        open(url, s)
    }

    /// Show a file of the project that was opened from outside Leaf. A document is then the one to typeset,
    /// unless a main file was chosen.
    func openFromOutside(_ file: URL) {
        guard let root, let path = relativePath(file) else { return }
        let url = root.appendingPathComponent(path)
        if config.mainFile == nil, Compiler.isDocument(url) { mainFile = url }
        select(url)
    }

    /// The editor's view is there: from now on it and the store's text change together.
    func connect(_ editor: EditorView.Coordinator) {
        let live = sync.live
        self.editor = editor
        editor.onChange = { [weak live] in live?.edited($0) }
        editor.onLoad = { [weak self, weak live] in
            live?.fileChanged()
            guard let self else { return }
            offerLastRewrite()
            guard let offer = stepToOffer else { return }
            stepToOffer = nil
            offer(self)
        }
        editor.onCaret = { [weak live] in live?.tellCaret() }
        DispatchQueue.main.async { live.start() }
    }

    /// The editor reports each edit here, yours and those others make, so no work may scale
    /// with the document (no string compares). One made in an earlier `revision` than the text here, as
    /// another file opens, is that text's no longer: the editor is about to show the new one.
    func edited(_ s: String, revision: Int) {
        guard revision == textRevision else { return }
        text = s
        if !dirty { dirty = true; dirtySince = Date() }
        scheduleAutosave()
        if let selection { names.edited(selection, text: s) }
    }

    /// Replace the open file's text from outside the editor. The same text again is no change.
    private func load(_ s: String) {
        guard s != text else { return }
        sync.live.leave()                                 // it followed the text that goes
        text = s
        textRevision += 1
    }

    /// Show `file` in the editor's place (nil: the editor again), and give it the keys: they must
    /// never go to the editor while it is hidden.
    private func show(_ file: URL?) {
        guard file != shownFile else { return }
        shownFile = file
        shownFileDate = file?.modificationDate
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = window else { return }
            let view: NSView? = shownFile == nil ? w.contentView?.firstSubview(LeafTextView.self) : filePDF.view
            if let view { w.makeFirstResponder(view) }
        }
    }

    /// Whether a file opens in the editor: text by its type or, for a type macOS doesn't know (as
    /// most of TeX's are), by its first bytes, as git tells text from binary: none is NUL. Images
    /// and PDFs show as what they draw, even those written as text (SVG, EPS).
    static func isTextFile(_ url: URL) -> Bool {
        if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .image) || type.conforms(to: .pdf) { return false }
            if type.conforms(to: .text) { return true }
        }
        guard let file = FileHandle(forReadingAtPath: url.path) else { return true }   // a new file
        defer { try? file.close() }
        return (try? file.read(upToCount: 8192))?.contains(0) != true
    }

    func setMainFile(_ url: URL) {
        guard let root else { return }
        mainFile = url
        configure { $0.mainFile = url.path(inside: root) }
    }

    /// Change the project's settings.
    private func configure(_ change: (inout ProjectConfig) -> Void) {
        guard let root else { return change(&config) }
        config = ProjectConfig.update(root: root, change)
    }

    /// Change what the project syncs with (Sync Settings) and sync with it.
    func relink(_ change: (inout ProjectConfig) -> Void) {
        configure(change)
        sync.reconfigure()
    }

    // MARK: Saving

    /// Save once you pause, or every 5 s while you type on, unless the last save got stuck.
    private func scheduleAutosave() {
        autosaveTask?.cancel()
        let stuck = saveFailed || overlap != nil
        let wait = stuck ? 1.5 : max(0, min(1.5, dirtySince.addingTimeInterval(5).timeIntervalSinceNow))
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.saveNow(quietly: true)
        }
    }

    /// Write the editor's text to its file, with what others wrote there meanwhile (`takeInDisk`).
    /// False if some of it is still only in the editor. Leaf then goes on trying; a save you
    /// didn't ask for (`quietly`) says so only the first time.
    @discardableResult
    func saveNow(quietly: Bool = false) -> Bool {
        guard dirty, let root else { return true }
        followMoves()                                     // never write a file anew where it was moved from
        guard let url = selection else { return true }
        do {
            try LeafFolder.exclusively(root) {
                guard try takeInDisk(), dirty else { return }
                let copy = String(decoding: Data(text.utf8), as: UTF8.self)       // not the text view's own, slow to compare
                try copy.write(textFile: url)
                savedText = copy
                dirty = false
            }
            saveFailed = false
            if !dirty { if relativePath(url).map(sync.live.has) == true { sync.live.rebase() } else { sync.noteSaved() } }
        } catch {
            let known = saveFailed
            saveFailed = true
            scheduleAutosave()
            if !(quietly && known) { NSAlert(error: error).runModal() }
        }
        return !dirty
    }

    /// The window or Leaf is closing with text that `saveNow` couldn't save: save a copy of it
    /// elsewhere, or drop it, as you choose. False if you'd rather go back.
    func giveUpText(canCancel: Bool) -> Bool {
        guard let name = selection?.lastPathComponent else { return true }
        let ask = NSAlert()
        ask.messageText = "Your last changes to “\(name)” aren't saved."
        ask.informativeText = "Leaf couldn't save them in the file itself. Save a copy of your text somewhere else, or it is lost."
        ask.addButton(withTitle: "Save a Copy…")
        ask.addButton(withTitle: "Don't Save").hasDestructiveAction = true
        if canCancel { ask.addButton(withTitle: "Cancel") }
        while true {
            switch ask.runModal() {
            case .alertFirstButtonReturn:
                let panel = NSSavePanel()
                panel.nameFieldStringValue = name
                panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let copy = panel.url else { continue }
                do { try Data(text.utf8).write(to: copy, options: .atomic) }
                catch { NSAlert(error: error).runModal(); continue }
            case .alertSecondButtonReturn: break
            default: return false
            }
            dirty = false
            return true
        }
    }

    /// Take what others (another copy of Leaf, a sync, any program) wrote to the open file into the
    /// editor, together with what you typed since Leaf last read or wrote it. False when both
    /// changed the same lines and nobody edits the file live: then nothing changes, on disk or here, until you choose (`overlap`).
    /// A file that is there but can't be read is an error: taken for missing, it would be written over.
    @discardableResult
    private func takeInDisk() throws -> Bool {
        let file = selection.flatMap { $0.isFolderOnDisk == nil ? nil : $0 }
        let disk = file.flatMap { String(textFile: $0) }
        if let file, disk == nil { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: file.path]) }
        guard let path = file.flatMap(relativePath), let disk, disk != savedText else {
            if overlap != nil { overlap = nil }              // published: only when it changes
            return true
        }
        guard let merged = !dirty ? disk : Merge3.merge(mine: text, base: savedText, theirs: disk)
                ?? (sync.live.isLive(path) ? Merge3.fit(mine: text, base: savedText, theirs: disk) : nil) else {
            overlap = SyncConflict(side: .disk, path: path, base: Data(savedText.utf8), theirs: Data(disk.utf8))
            showConflicts = true
            return false
        }
        if overlap != nil { overlap = nil }
        replaceText(merged, saved: disk)
        return true
    }

    /// Show `new` for the open file, whose contents on disk are `disk`.
    private func replaceText(_ new: String, saved disk: String) {
        if new != text, let selection {
            _ = editor?.take(new, for: selection)
            load(new)                                      // unless the editor shows it now
        }
        savedText = disk
        dirty = new != disk
        if dirty { scheduleAutosave() } else { autosaveTask?.cancel() }
    }

    /// Files in the folder changed, by Leaf or anyone else, in `folders`.
    private func folderChanged(_ folders: [String]) {
        followMoves()
        refreshTree()
        names.filesChanged()
        _ = try? takeInDisk()
        showTypesetPDF()
        guard folders.contains(where: { !$0.contains("/\(Compiler.buildDirName)/") }) else { return }
        let settings = root.map(ProjectConfig.load) ?? config
        if settings != config {                             // another copy of Leaf changed them
            let link = config.link
            config = settings
            if settings.link != link { sync.reconfigure() }
        }
        sync.folderChanged(sources: folders.contains { !$0.contains("/.leaf/") })
    }

    /// Sync brought files down from Overleaf: show them, in the PDF too.
    private func applyRemoteChange() {
        followMoves()
        // The open file was deleted there. With words of yours that aren't saved yet, it stays and is saved anew.
        if !dirty, let file = selection, file.isFolderOnDisk == nil {
            closeFile()
            if let mainFile, mainFile.isFolderOnDisk == false { select(mainFile) }
            flash("“\(file.lastPathComponent)” was deleted on Overleaf. Your copy is in the Trash.")
        }
        refreshTree()
        _ = try? takeInDisk()
        retypesetIfShown()
    }

    // MARK: Conflicts

    func relativePath(_ url: URL) -> String? {
        guard let root else { return nil }
        return url.path(inside: root)
    }

    private func isOpen(_ path: String) -> Bool { selection.flatMap { relativePath($0) } == path }

    /// Your side of a conflict right now: the editor's text, saved first unless that is what the
    /// conflict is about.
    func currentContents(of c: SyncConflict) -> Data? {
        if c.side == .disk { return Data(text.utf8) }
        saveNow()
        return root.flatMap { try? Data(contentsOf: $0.appendingPathComponent(c.path)) }
    }

    /// Keep `content` (yours, the other version or the merge; nil = deleted) and show it in the
    /// editor. False, with nothing done, if your side is no longer `mine`, as the choice showed it.
    func resolve(_ c: SyncConflict, keeping content: Data?, over mine: Data?) -> Bool {
        if c.side == .disk {
            guard c == overlap, let content, let theirs = c.theirs else { return false }
            overlap = nil
            replaceText(String(decoding: content, as: UTF8.self), saved: String(decoding: theirs, as: UTF8.self))
            saveNow()                                      // which takes in anything written since
            return true
        }
        saveNow()
        guard sync.resolve(c, with: content, over: mine) else { return false }
        if isOpen(c.path) {
            if content == nil { open(nil, "") } else { _ = try? takeInDisk() }
        }
        refreshTree()
        retypesetIfShown()
        return true
    }

    /// A PDF that another copy of Leaf typeset in this folder shows here too, once it is done.
    private func showTypesetPDF() {
        pdfCheck?.cancel()
        guard let root, !isCompiling, let pdf = typesetPDF, pdf.modificationDate != pdfDate else { return }
        pdfCheck = Task {
            guard let done = await FileLock.wait("build", root: root) else { return }
            done.release()
            guard !Task.isCancelled, !isCompiling, pdf.modificationDate != pdfDate else { return }
            pdfURL = pdf
            pdfRevision += 1
            placePins()
        }
    }

    /// The files changed under a PDF on show: typeset again, so it matches them.
    private func retypesetIfShown() {
        if pdfURL != nil, !isCompiling, Compiler.missingTool(for: engine) == nil { compile(asked: false) }
    }

    /// A `latexmkrc` you chose to typeset without; you are asked again when Leaf next starts.
    private var declinedRecipe: String?

    private func askToTrust(_ recipe: String) {
        let ask = NSAlert()
        ask.messageText = "Use this project's latexmkrc?"
        ask.informativeText = "This file sets how the project is typeset, and can run any program on your Mac. "
            + "Use it only if you trust everyone who can edit the project. Leaf asks again if it changes."
        ask.addButton(withTitle: "Typeset Without It")
        ask.addButton(withTitle: "Use It")
        if ask.runModal() == .alertSecondButtonReturn { ProjectRecipe.trust(recipe) } else { declinedRecipe = recipe }
    }

    /// Typesetting needs `tool`, which isn't on this Mac: say what to install.
    private func askForTeX(_ tool: String) {
        let ask = NSAlert()
        if Shell.which("tex") == nil {
            ask.messageText = "Typesetting needs TeX, which isn't on this Mac."
            ask.informativeText = "MacTeX is free and has everything. Once it is installed, typeset again. "
                + "Writing and syncing with Overleaf work without it."
        } else {
            ask.messageText = "Your TeX installation has no \(tool)."
            ask.informativeText = (tool == "latexmk" ? "To add it, run “sudo tlmgr install latexmk” in Terminal. " : "")
                + "The full MacTeX includes it."
        }
        ask.addButton(withTitle: "Get MacTeX…")
        ask.addButton(withTitle: "Not Now")
        if ask.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(URL(string: "https://tug.org/mactex/")!) }
    }

    // MARK: Compile

    /// Typeset. One you didn't ask for never stops to ask you anything.
    func compile(asked: Bool = true) {
        guard let root, let main = mainFile, !isCompiling else { return }
        if let tool = Compiler.missingTool(for: engine) { return askForTeX(tool) }
        if asked, let recipe = ProjectRecipe.untrusted(root), recipe != declinedRecipe {
            askToTrust(recipe)
            guard !isCompiling else { return }             // one that started while you were asked
        }
        saveNow()
        isCompiling = true
        figureCheck?.cancel()
        showPDF()
        let engine = engine
        Task {
            let out = await Compiler.compile(main: main, root: root, engine: engine)
            isCompiling = false
            issues = out.issues.filter { $0.reference?.rank != .untidy }
            untidyReferences = out.issues.filter { $0.reference?.rank == .untidy }
            names.typesetDone(main: main.lastPathComponent)
            log = out.log
            if let pdf = out.pdf { pdfURL = pdf; pdfRevision += 1; placePins(); checkNoteMargins(main: main, root: root, engine: engine) }
            if out.pdf == nil && out.issues.isEmpty { showLog = true }   // nothing else says why
            if out.copied, root == self.root { sync.noteSaved() }            // to go to Overleaf
            // Once you pause, make sure no cached picture is out of date, and show any that was.
            figureCheck = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, await FigureCache.check(main: main, root: root, engine: engine),
                      !Task.isCancelled else { return }
                compile(asked: false)
            }
        }
    }

    /// The page around todonotes' notes, measured once per preamble (see `NoteMargins`), and the
    /// issue it raised after the last typeset, with its fix.
    private var noteMargins: (key: String, margins: NoteMargins?)?
    private var noteFit: (issue: CompileIssue, width: Double)?

    /// After a typeset that shows todonotes' notes: whether they fit the margin, as an issue with
    /// its fix when they don't. todonotes' own warning (notes under 2 cm) gives way to it.
    private func checkNoteMargins(main: URL, root: URL, engine: TeXEngine) {
        noteFit = nil
        guard todos.setup.shows(.todonotes), let use = todos.setup.uses[.todonotes], let text = contents(of: use.file) as String?,
              let rel = relativePath(main) else { return }
        func preamble(_ s: String) -> Substring { s.range(of: "\\begin{document}").map { s[..<$0.lowerBound] } ?? s[...] }
        let key = [engine.rawValue, String(preamble((contents(of: rel) as String?) ?? "")), String(preamble(text))].joined(separator: "\n")
        let revision = pdfRevision
        Task {
            let margins: NoteMargins?
            if let noteMargins, noteMargins.key == key { margins = noteMargins.margins } else {
                margins = await Compiler.noteMargins(main: main, root: root, engine: engine)
                noteMargins = (key, margins)
            }
            guard let margins, revision == pdfRevision else { return }
            var found = issues.filter { !$0.message.hasPrefix("todonotes: The length marginparwidth") }
            if let width = margins.fitted, let fix = NoteMargins.fix(width, in: text) {
                let issue = CompileIssue(severity: .warning, file: use.file, line: fix.number,       // where its card can make it
                                         message: margins.message(fitted: width))
                noteFit = (issue, width)
                found.append(issue)
            }
            issues = CompileIssue.Severity.allCases.flatMap { s in found.filter { $0.severity == s } }
        }
    }

    /// Fixes for an issue, for its card: the right name for a misspelt one, else the edits that
    /// TeX, run on a copy of the project, confirms (see `Trial`). Only an open card asks, and
    /// closing it stops the search.
    func fixes(for issue: CompileIssue, in line: IssueLine) async -> [IssueFix] {
        if let noteFit, noteFit.issue.id == issue.id {         // for the file as it reads now, perhaps edited since
            return (contents(of: issue.file) as String?).flatMap { NoteMargins.fix(noteFit.width, in: $0) }.map { [$0] } ?? []
        }
        guard let root, let main = mainFile.flatMap(relativePath), let mainText = contents(of: main) as String? else { return [] }
        await names.ready()
        // Worked out on the lines around the issue, then numbered as in the file.
        let (named, candidates) = await Self.candidates(for: issue, in: line, main: (main, mainText), names: names.names)
        guard named.isEmpty, !candidates.isEmpty, saveNow() else { return named }
        var now = issue
        now.line = line.number                                 // edits since the typeset may have moved it
        return await Trial.confirmed(candidates, for: now, root: root, main: main, engine: engine)
    }

    /// The fixes of a misspelt name, and else the edits to try, by kind; worked out off the main thread.
    nonisolated private static func candidates(for issue: CompileIssue, in line: IssueLine, main: (file: String, text: String),
                                               names: ProjectNames) async -> ([IssueFix], [[IssueFix]]) {
        let lines = line.lines, number = line.number - line.first + 1
        let inFile = { (f: IssueFix) in
            var f = f
            if f.file == nil { f.number += line.first - 1 }
            return f
        }
        let named = NameFixes.fixes(for: issue, lines: lines, number: number, names: names)
        guard named.isEmpty else { return (named.map(inFile), []) }
        // Known since the typeset, as numbered then.
        let known = issue.fixes.map { $0.map { f in var f = f; if f.file == nil { f.number += line.number - issue.line }; return f } }
        guard known.isEmpty else { return ([], known) }
        var kinds = issue.severity == .layout ? BoxFixes.candidates(for: issue, lines: lines, number: number, main: main)
            : Warnings.candidates(for: issue, lines: lines, number: number, main: main)
        if kinds.isEmpty, issue.severity == .error {
            kinds = DelimiterFixes.candidates(for: issue, lines: lines, number: number).map { [$0] }
        }
        return ([], kinds.map { $0.map(inFile) })
    }

    /// Make a fix that belongs in a file of its own (the main file's preamble).
    func apply(_ fix: IssueFix, to file: String) {
        guard let text = contents(of: file), fix.number >= 1 else { return NSSound.beep() }
        let index = LineIndex(text)
        guard let first = index.range(ofLine: fix.number), let last = index.range(ofLine: fix.number + fix.count - 1) else { return NSSound.beep() }
        make([TodoEdit(file: file, range: NSUnionRange(first, last), old: nil, new: fix.line)], name: "Apply Fix", retypeset: false)
    }

    /// The PDF of the last typeset, if there is one.
    var typesetPDF: URL? {
        guard let root, let mainFile else { return nil }
        let pdf = Compiler.pdf(for: mainFile, in: root)
        return FileManager.default.fileExists(atPath: pdf.path) ? pdf : nil
    }

    /// View ▸ Present PDF: full screen from the page in view; afterwards the PDF here shows the
    /// page it ended on.
    func presentPDF() {
        let pane = shownPDF
        guard let url = pdfURL, let doc = PDFDocument(url: url) else { return }
        PDFPresentation.start(doc, at: max(pane.page - 1, 0), on: window?.screen) { [weak pane] in
            pane?.show(pageIndex: $0)
        }
    }

    /// File ▸ Export Project…: a .zip of the project's source files, the files sync covers, like
    /// Overleaf's Download Source. Leaf's `.leaf/`, hidden files and build debris stay out.
    func exportProject() {
        guard let root else { return }
        saveNow()
        let name = root.lastPathComponent
        export("Export Project", name: name + ".zip", type: .zip) { url in
            let fm = FileManager.default
            let tmp = fm.scratchFolder("export")
            defer { try? fm.removeItem(at: tmp) }
            let zip = try await Self.zipSources(Snapshot.listFiles(root), of: root, named: name, in: tmp).zip
            try? fm.removeItem(at: url)                  // the save panel asked to replace it
            try fm.moveItem(at: zip, to: url)
        }
    }

    /// File ▸ Export PDF…: save a copy of the typeset PDF wherever you choose.
    /// Export the PDF; first a word if it shows to-dos, which are rarely meant to leave.
    func exportPDF() {
        guard let pdf = typesetPDF else { return }
        let go = { [self] in
            export("Export PDF", name: pdf.lastPathComponent, type: .pdf) { url in
                try Data(contentsOf: pdf).write(to: url, options: .atomic)
            }
        }
        let shown = todos.items.filter { $0.isInPDF(todos.setup) }.count
        guard shown > 0 else { return go() }
        let alert = NSAlert()
        alert.messageText = shown == 1 ? "The PDF shows a to-do." : "The PDF shows \(shown) to-dos."
        alert.informativeText = "To leave them out, turn off Typeset ▸ Show To-Dos in PDF and typeset again."
        alert.addButton(withTitle: "Export Anyway")
        alert.addButton(withTitle: "Cancel")
        let answered = { (r: NSApplication.ModalResponse) in if r == .alertFirstButtonReturn { go() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: answered) } else { answered(alert.runModal()) }
    }

    /// Asks where to export (a sheet on the window), then `write`s there; a failure is shown.
    private func export(_ title: String, name: String, type: UTType, write: @escaping (URL) async throws -> Void) {
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = "Export"
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        let chosen = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do { try await write(url) }
                catch { Self.alert("Couldn't export “\(url.lastPathComponent)”.", error.localizedDescription) }
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: chosen) } else { chosen(panel.runModal()) }
    }

    // MARK: SyncTeX

    /// ⌘-click in the editor → highlight the matching spot in the PDF.
    ///
    /// SyncTeX gives the page(s); the glyphs of that exact line come from the page's text
    /// alignment (`LayoutAlign`). A line that prints nothing itself (`\begin{itemize}`, `\pause`)
    /// shows the next line that does.
    func forwardSearch(line: Int) {
        guard let root, let file = selection else { return }
        guard let pdf = pdfURL else { return flash("No PDF yet. Typeset (⌘B), then ⌘-click again.") }
        saveNow()
        let heights = PDFPageHeights(url: pdf)
        Task {
            let typeset = await typeset(pdf: pdf, root: root), manuscript = typeset.manuscript
            let path = relativePath(file) ?? "", line = await typesetLines([line], of: path, in: manuscript)[0]
            // SyncTeX credits a collecting environment (a display, a frame) whole, to its \end line:
            // ask about that line.
            let here = manuscript.number(path, line)
            let spans = manuscript.environments.filter { s in
                SyncTeX.collectingEnvironments.contains(s.name) && here.map { s.begin <= $0 && $0 <= s.end } ?? false
            }
            let anchor = spans.first.map { manuscript.places[$0.end - 1] }
            guard let t = await SyncTeX.forward(file: anchor.map { root.appendingPathComponent($0.file) } ?? file, line: anchor?.line ?? line,
                                                pdf: pdf, root: root, pageHeight: heights.height(of:)) else {
                flash(manuscript.lines(of: path) == nil ? "\(file.lastPathComponent) isn't part of the typeset document."
                    : "No PDF location for this line. Typeset (⌘B) and try again."); return
            }
            let pages = t.pages.isEmpty ? [t.pageIndex] : t.pages
            // 1. The line's own glyphs, on the first page (overlay) that shows them.
            for p in pages {
                if let here, let model = await layoutPage(p, of: typeset) {
                    let r = model.rects(for: here)
                    if !r.isEmpty { pdfHighlight = SyncTeXTarget(pageIndex: p, rects: r, pages: pages); return }
                }
            }
            // 2. A line that prints nothing: the nearest following (else preceding) line that does.
            if let here, let p = pages.first, let model = await layoutPage(p, of: typeset) {
                let shown = model.shownLines
                let hi = spans.last?.end ?? here + 40, lo = spans.last?.begin ?? here - 40
                if let next = shown.filter({ $0 > here && $0 <= hi }).min() ?? shown.filter({ $0 < here && $0 >= lo }).max() {
                    pdfHighlight = SyncTeXTarget(pageIndex: p, rects: model.rects(for: next), pages: pages); return
                }
            }
            // 3. Fallback: what SyncTeX itself says (the slide or display as a whole).
            pdfHighlight = t
        }
    }

    /// ⌘-click in the PDF → open the source file at that line.
    func inverseSearch(pageIndex: Int, x: Double, y: Double) {
        guard let root, let pdf = pdfURL else { return }
        Task {
            let typeset = await typeset(pdf: pdf, root: root), model = await layoutPage(pageIndex, of: typeset)
            guard let (place, words) = await SyncTeX.place(pageIndex: pageIndex, x: x, y: y, pdf: pdf, root: root,
                                                           manuscript: typeset.manuscript, model: model) else {
                flash("No source location here. Typeset (⌘B) and try again."); return
            }
            let line = await typesetLines([place.line], of: place.file, in: typeset.manuscript, toNow: true, near: words)[0]
            select(root.appendingPathComponent(place.file))
            jumpToLine = line
        }
    }

    // MARK: Page text alignment

    /// What the PDF on show was typeset from, with what SyncTeX records on each page and the pages
    /// aligned so far.
    private final class Typeset {
        let key: String, pdf: URL, manuscript: Manuscript, records: [Int: SyncTeX.PageRecords]
        var pages: [Int: LayoutPage] = [:]

        init(key: String, pdf: URL, manuscript: Manuscript, records: [Int: SyncTeX.PageRecords]) {
            (self.key, self.pdf, self.manuscript, self.records) = (key, pdf, manuscript, records)
        }
    }
    private var typesetRead: Typeset?

    private func typeset(pdf: URL, root: URL) async -> Typeset {
        let main = mainFile.flatMap(relativePath) ?? "", key = "\(pdfRevision)|\(root.path)|\(main)"
        if let typesetRead, typesetRead.key == key { return typesetRead }
        let manuscript = await Task.detached(priority: .userInitiated) { Manuscript(root: root, main: main, pdf: pdf) }.value
        let read = Typeset(key: key, pdf: pdf, manuscript: manuscript,
                           records: await SyncTeX.pageRecords(pdf: pdf, manuscript: manuscript, root: root))
        typesetRead = read
        return read
    }

    /// The aligned model of a page, built once.
    private func layoutPage(_ pageIndex: Int, of typeset: Typeset) async -> LayoutPage? {
        if let model = typeset.pages[pageIndex] { return model }
        guard let records = typeset.records[pageIndex] else { return nil }
        let (pdf, manuscript) = (typeset.pdf, typeset.manuscript)
        // Off the main thread: these read the whole document.
        let model = await Task.detached(priority: .userInitiated) { () -> LayoutPage? in
            guard let page = PDFDocument(url: pdf)?.page(at: pageIndex) else { return nil }
            return LayoutPage.build(page: page, pageIndex: pageIndex, manuscript: manuscript, records: records)
        }.value
        typeset.pages[pageIndex] = model
        return model
    }

    /// Where `lines` of `file` as it is now were when TeX read it, or, `toNow`, the reverse (`near`
    /// are the words meant): the file may have been edited since.
    private func typesetLines(_ lines: [Int], of file: String, in manuscript: Manuscript, toNow: Bool = false, near: [String] = []) async -> [Int] {
        guard let read = manuscript.lines(of: file), let text = contents(of: file) as String? else { return lines }
        return await Task.detached(priority: .userInitiated) {
            let now = text.components(separatedBy: "\n").map(LayoutAlign.stripComment)
            return lines.map { toNow ? LineDiff.line($0, from: read, to: now, near: near) : LineDiff.line($0, from: now, to: read) }
        }.value
    }

    private func flash(_ message: String) {
        statusMessage = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if statusMessage == message { statusMessage = nil }
        }
    }

    /// The last typeset's issues in `file`.
    func issues(in file: URL?) -> [CompileIssue] {
        guard !issues.isEmpty, let rel = shownPath(of: file) else { return [] }
        return issues.filter { $0.file == rel }
    }
    /// `relativePath` of the file on show, looked up on disk once: the window asks at each of its updates.
    private func shownPath(of file: URL?) -> String? {
        guard let file, let root else { return nil }
        if let known = lookedUp, known.file == file, known.root == root { return known.path }
        let path = relativePath(file)
        lookedUp = (file, root, path)
        return path
    }
    private var lookedUp: (file: URL, root: URL, path: String?)?

    /// Open the issue's file at its exact place, with its card. One that names a file but no line
    /// shows the file in Finder; one in no file of the project, the log.
    func reveal(_ issue: CompileIssue) {
        guard let root, issue.isInProject else { showLog = true; return }
        let url = root.appendingPathComponent(issue.file)
        guard issue.line > 0 else { NSWorkspace.shared.activateFileViewerSelecting([url]); return }
        select(url)
        revealedIssue = issue.id
        shownIssue = issue
    }

    /// Typeset ▸ Next Issue (`step` 1) and Previous Issue (-1): the issues that have a place in
    /// the project, then the to-dos, in the list's order, round and round.
    func revealIssue(step: Int) {
        let placed: [(id: String, reveal: () -> Void)] = issues.filter { $0.isInProject && $0.line > 0 }.map { i in (i.id, { self.reveal(i) }) }
            + todos.items.map { t in (t.id, { self.reveal(t) }) }
        guard !placed.isEmpty else { return NSSound.beep() }
        let i = placed.firstIndex { $0.id == revealedIssue }
        placed[i.map { ($0 + step + placed.count) % placed.count } ?? (step > 0 ? 0 : placed.count - 1)].reveal()
    }

    /// Whether Next Issue has anywhere to go.
    var hasIssuesOrTodos: Bool { !issues.isEmpty || !todos.isEmpty }

    // MARK: To-dos

    /// The to-dos in `file`.
    func todos(in file: URL?) -> [Todo] { todos.items(in: shownPath(of: file)) }

    /// Open the to-do's file at its place, with its card.
    func reveal(_ todo: Todo) {
        guard let root else { return }
        select(root.appendingPathComponent(todo.file))
        revealedIssue = todo.id
        shownTodo = todo.id
    }

    /// Resolve a to-do in its file, opened, so that Undo can bring it back.
    func resolve(_ todo: Todo) {
        guard let root else { return }
        select(root.appendingPathComponent(todo.file))
        guard let edit = todo.resolving(in: text as NSString) else { return NSSound.beep() }
        make([edit], name: "Resolve To-Do", retypeset: false)
    }

    /// Show a to-do in the PDF or hide it, by its own option, and typeset again if the PDF is up.
    func setShown(_ todo: Todo, _ shown: Bool) {
        guard let text = contents(of: todo.file), todo.isIn(text),
              let edit = todo.switching(toShown: shown, keys: todo.options.map { TodoCommand.keys(text.substring(with: $0)) } ?? [])
        else { return NSSound.beep() }
        make([edit], name: shown ? "Show To-Do in PDF" : "Hide To-Do in PDF", retypeset: true)
    }

    /// Typeset ▸ Show To-Dos in PDF: every to-do package's own option, in its `\usepackage`.
    func setTodosShown(_ shown: Bool) {
        make(todos.setup.edits(showing: shown), name: shown ? "Show To-Dos in PDF" : "Hide To-Dos in PDF", retypeset: true)
    }

    /// Place a pin in the PDF for each to-do it doesn't typeset (hidden, or a comment), beside
    /// the text of its line as typeset, as SyncTeX finds it: after a typeset, and when the to-dos change.
    private func placePins() {
        pinning?.cancel()
        guard let root, let pdf = pdfURL else { return todoPins = [] }
        let hidden = Dictionary(grouping: todos.items.filter { !$0.isInPDF(todos.setup) }.prefix(200), by: \.file)
        guard !hidden.isEmpty else { return todoPins = [] }
        pinning = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            let heights = PDFPageHeights(url: pdf), manuscript = await typeset(pdf: pdf, root: root).manuscript
            var pins: [TodoPin] = []
            for (file, todos) in hidden.sorted(by: { $0.key < $1.key }) {
                let text = contents(of: file) ?? ""
                let lines = await typesetLines(todos.map { $0.pinLine(in: text) }, of: file, in: manuscript)
                for (todo, at) in zip(todos, lines) {
                    // A line SyncTeX still doesn't know (inside a command's argument): a near one.
                    for line in [0, -1, -2, 1, 2, 3].map({ at + $0 }) where line > 0 {
                        guard !Task.isCancelled else { return }
                        guard let t = await SyncTeX.forward(file: root.appendingPathComponent(file), line: line, pdf: pdf,
                                                            root: root, pageHeight: heights.height(of:)),
                              let r = t.rects.first else { continue }
                        pins.append(TodoPin(todo: todo.id, text: todo.text, pageIndex: t.pageIndex, y: r.midY))
                        break
                    }
                }
            }
            guard !Task.isCancelled else { return }
            pins = TodoPin.spaced(pins)
            if pins != todoPins { todoPins = pins }
        }
    }

    /// A project file's text as Leaf has it: the editor's for the open file.
    private func contents(of file: String) -> NSString? {
        if let selection, relativePath(selection) == file { return text as NSString }
        return root.flatMap { String(textFile: $0.appendingPathComponent(file)) } as NSString?
    }

    /// Make `edits`: the open file's in the editor (one change to undo), any other file's on disk
    /// (where its text still reads as when read). Nothing changes in a file that changed under them.
    private func make(_ edits: [TodoEdit], name: String, retypeset: Bool) {
        guard let root, !edits.isEmpty else { return }
        let open = selection.flatMap(relativePath)
        var wroteOthers = false
        for (file, list) in Dictionary(grouping: edits, by: \.file) {
            guard let current = contents(of: file) else { continue }
            // Each edit as the text reads now, which it is checked against when it is made.
            let filled = list.map { e in
                TodoEdit(file: e.file, range: e.range, old: e.old ?? (NSMaxRange(e.range) <= current.length ? current.substring(with: e.range) : ""), new: e.new)
            }
            if file == open {
                todoEdits = TodoEdits(file: file, edits: filled, name: name, retypeset: retypeset)
                continue
            }
            let changed = NSMutableString(string: current as String)
            guard filled.allSatisfy({ NSMaxRange($0.range) <= changed.length && changed.substring(with: $0.range) == $0.old }) else { continue }
            for e in filled.sorted(by: { $0.range.location > $1.range.location }) { changed.replaceCharacters(in: e.range, with: e.new) }
            if (try? (changed as String).write(textFile: root.appendingPathComponent(file))) != nil { wroteOthers = true }
        }
        if wroteOthers {
            sync.noteSaved()
            refreshTree()
            if retypeset, todoEdits == nil { retypesetIfShown() }
        }
    }
}

// MARK: Maintenance

extension ProjectStore {
    /// Write the new text of each of `files`, worked out from `old`, as one step to undo: the open one's
    /// in the editor, the others' on disk. Nothing changes, and false is returned, if one changed since.
    private func rewrite(_ files: [String: String], from old: [String: String], name: String) -> Bool {
        guard let root, let undo = window?.undoManager, saveNow(),
              files.keys.allSatisfy({ old[$0] != nil && String(textFile: root.appendingPathComponent($0)) == old[$0] }) else { return false }
        guard !files.isEmpty else { return true }
        if !undo.isUndoing { lastRewrite = (root, old.filter { files[$0.key] != nil }, files, name) }
        let open = liveView, openPath = livePath
        open?.breakUndoCoalescing()
        undo.beginUndoGrouping()
        for (file, text) in files {
            guard let old = old[file] else { continue }
            if let open, file == openPath {
                let units = Array(old.utf16)
                for e in LineEdit.between(old, text).reversed().map({ $0.trimmed(in: units) }) { _ = open.replace(NSRange(e.old), with: e.new, actionName: name) }
            } else { undo.swap(root.appendingPathComponent(file), from: old, to: text) }
        }
        noteRewritten(undo)
        undo.endUndoGrouping()
        undo.setActionName(name)
        open?.breakUndoCoalescing()
        retypesetIfShown()                                    // even for the same PDF, as its lines have moved in the source
        return true
    }

    /// Files that aren't open were written, and will be again by Undo and Redo.
    private func noteRewritten(_ undo: UndoManager) {
        sync.noteSaved()
        refreshTree()
        undo.registerUndo(withTarget: self) { [unowned undo] store in MainActor.assumeIsolated { store.noteRewritten(undo) } }
    }

    /// Overleaf's editor can't hold some characters of `files` (see `RareCharacters`): ask of each whether to write them
    /// in ASCII, or to send it as it is, which Overleaf then typesets but doesn't open.
    func askAboutCharacters(in files: [String]) {
        let isAsking = !toAskAbout.isEmpty
        toAskAbout += files.filter { !toAskAbout.contains($0) }
        guard !isAsking else { return }                       // one question at a time
        Task {
            while let file = toAskAbout.first {
                await NSApp.whenActive()                      // what it asks about is then as it is now
                await askAboutCharacters(of: file)
                toAskAbout.removeFirst()
            }
        }
    }

    private func askAboutCharacters(of file: String) async {
        guard let root, sync.uneditable.contains(file), saveNow(quietly: true),
              let text = String(textFile: root.appendingPathComponent(file)), let character = RareCharacters.first(in: text) else { return }
        let written = RareCharacters.written(text, isUnicode: engine != .pdflatex)
        // Overleaf typesets only from a file that its editor opens.
        let isMain = TeXChar.uncommented(text).contains("\\documentclass"), ask = NSAlert(), name = (file as NSString).lastPathComponent
        ask.messageText = "Overleaf's editor can't hold “\(character)”."
        ask.informativeText = ["It takes no emoji, and not all of Unicode's mathematical letters, so “\(name)” as it is now isn't on Overleaf yet.",
                               written.map { "Leaf can write all such characters in the file so that TeX reads the same, “\($0.example.character)” as \($0.example.written)." }
                                   ?? "Leaf can't write them another way here, because some stand where TeX prints the source as it is.",
                               isMain ? (written == nil ? "Take those out, or move them to a file of their own." : nil)
                                   : "Sent as it is, the file keeps them, and Overleaf still typesets it. But nobody can edit it there, or live, until they are gone, "
                                       + "and its comments and tracked changes on Overleaf are lost."].compactMap { $0 }.joined(separator: "\n\n")
        // None by a stray Return: you may be typing.
        let rewritten = written.map { _ in ask.addButton(withTitle: "Write as Commands") }, sent = isMain ? nil : ask.addButton(withTitle: "Send as It Is")
        let later = ask.addButton(withTitle: "Not Now")
        for (tag, button) in [rewritten, sent, later].enumerated() { button?.tag = tag; button?.keyEquivalent = button === later ? "\u{1b}" : "" }
        ask.keepKeysOffButtons()
        let answer = await ask.answer().rawValue
        guard root == self.root else { return }
        if answer == 0, let written {
            if rewrite([file: written.text], from: [file: text], name: "Write as Commands") { sync.madeEditable(file) } else { NSSound.beep() }
        }
        if answer == 1 { sync.sendAsFile(file) }
    }

    /// Delete `items`, found in `sources`; files nothing reads then go as from the sidebar, once you
    /// have said yes. Nothing is deleted, and false returned, if a source changed since.
    func remove(_ items: [CleanupItem], from sources: CleanupSources) -> Bool {
        guard let root, saveNow(), Cleanup.read(root) == sources.texts,
              rewrite(sources.edits(without: items.filter { $0.kind != .file }).compactMapValues { $0 }, from: sources.texts, name: "Code Cleanup") else { return false }
        let files = items.filter { $0.kind == .file }.map { root.appendingPathComponent($0.file) }
        if !files.isEmpty { delete(files) }
        return true
    }

    /// Typeset, and list what is wrong with the references.
    func checkBibliography() {
        compile()
        showBibliography = isCompiling
    }

    /// Make the fixes of `chosen` that a copy of the project shows to work, as one step to undo, and typeset
    /// to see what is left. Those that didn't are returned; nil if nothing could be tried or written.
    func mend(_ chosen: [CompileIssue]) async -> [CompileIssue]? {
        guard let root, let main = mainFile.flatMap(relativePath), saveNow(),
              let repairs = await BibRepairs.tried(chosen, root: root, main: main, engine: engine), root == self.root else { return nil }
        guard !repairs.made.isEmpty else { return repairs.left }
        guard rewrite(repairs.new, from: repairs.old, name: "Fix Bibliography") else { return nil }
        if !isCompiling { compile(asked: false) }
        return repairs.left
    }

    /// Look up the entry the caret is in, or the one cited there.
    func lookUpReference() {
        guard let root, let path = livePath, let view = liveView else { return }
        let text = view.string as NSString, caret = view.selectedRange().location
        var found: (file: BibFile, entry: BibFile.Entry)?
        if path.hasSuffix(".bib") {
            let file = BibFile(path: path, text: text as String)
            found = file.entries.first { NSLocationInRange(caret, $0.range) || caret == NSMaxRange($0.range) }.map { (file, $0) }
        } else {
            let ends = CharacterSet(charactersIn: "{},").union(.whitespacesAndNewlines)
            let before = text.rangeOfCharacter(from: ends, options: .backwards, range: NSRange(location: 0, length: caret)), after = text.rangeOfCharacter(from: ends, range: NSRange(location: caret, length: text.length - caret))
            let start = before.location == NSNotFound ? 0 : NSMaxRange(before), end = after.location == NSNotFound ? text.length : after.location
            let key = text.substring(with: NSRange(location: start, length: end - start)), sources = ProjectSources(root: root, main: path)
            found = key.isEmpty ? nil : sources.paths(["bib"]).lazy.compactMap { p in
                let file = BibFile(path: p, text: (sources.lines(p) ?? []).joined(separator: "\n"))
                return file.entries.first { $0.key == key }.map { (file, $0) }
            }.first
        }
        guard let found else { return alert("Which reference?", "Put the caret in an entry of a .bib file, or on a key in a \\cite, and choose this again.") }
        let numbers = BibNumber.all(found.entry, in: found.file)
        guard !numbers.isEmpty else {
            return alert("“\(found.entry.key)” can’t be looked up.", "It needs a DOI or an arXiv number, or a title and authors.")
        }
        let isBiblatex = !ProjectSources(root: root, main: mainFile.flatMap(relativePath) ?? path).places(of: #"\\(?:usepackage|RequirePackage)\s*(?:\[[^\]]*\])?\s*\{[^}]*biblatex"#, extensions: ["tex", "sty", "cls"]).isEmpty
        lookup = BibQuery(file: found.file, entry: found.entry, numbers: numbers, isBiblatex: isBiblatex)
    }

    /// How `texts` would print in the document.
    func proof(of texts: [String]) async -> BibProof? {
        guard let root, let main = mainFile, saveNow(), Compiler.missingTool(for: engine) == nil else { return nil }
        return await BibProof.run(texts, main: main, root: root, engine: engine)
    }

    /// Make the entry say what its record says in `chosen`, and load the `packages` that takes. False if its file changed since.
    func update(_ query: BibQuery, with chosen: [BibComparison.Difference], loading packages: [String]) -> Bool {
        let file = query.file
        var old = [file.path: file.text as String], new = [file.path: BibComparison.apply(chosen, to: query.entry, in: file)]
        if !packages.isEmpty, let root, let main = mainFile.flatMap(relativePath), saveNow(), let text = String(textFile: root.appendingPathComponent(main)) {
            (old[main], new[main]) = (text, packages.reduce(text) { Preamble.adding(Preamble.loading($1), to: $0)?.text ?? $0 })
        }
        return rewrite(new, from: old, name: "Update Reference")
    }

    /// Put the references themselves into the document, in place of the command that reads the `.bib`
    /// file, once a copy of the project shows how that turns out and you have said yes.
    func writeOutBibliography() {
        guard let root, let main = mainFile, let path = relativePath(main), !isWritingBibliography else { return }
        if let tool = Compiler.missingTool(for: engine) { return askForTeX(tool) }
        guard saveNow() else { return }
        isWritingBibliography = true
        statusMessage = "Writing out the bibliography in a copy of the project…"
        let engine = engine
        Task {
            defer { isWritingBibliography = false }
            let result: Result<WrittenBibliography, Error>
            do {
                result = .success(try await WrittenBibliography.make(root: root, main: path, engine: engine) { url in
                    PDFDocument(url: url).map { pdf in (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" } }
                })
            } catch { result = .failure(error) }
            statusMessage = nil
            guard root == self.root else { return }
            switch result {
            case .failure(let error):
                alert("The bibliography stays as it is.", (error as? WrittenBibliography.Failure)?.reason ?? error.localizedDescription)
            case .success(let written):
                let count = written.references, ask = NSAlert()
                ask.messageText = "Write \(count) \(count == 1 ? "reference" : "references") into the document?"
                ask.informativeText = (written.isExact
                    ? "Each becomes a \\bibitem. Leaf tried it on a copy, and the text of every page stays the same. "
                    : "Each becomes a \\bibitem. biblatex can’t print those, so natbib takes its place, in the closest style: the references and citations will look a little different. ")
                    + "The .bib file stays in the project, but the document no longer reads it. ⌘Z brings it back."
                ask.addButton(withTitle: "Write Out")
                ask.addButton(withTitle: "Cancel")
                guard await ask.answer() == .alertFirstButtonReturn, root == self.root else { return }
                Compiler.forgetReferences(main: main, root: root)
                if rewrite(written.files, from: written.old, name: "Write Out Bibliography") { return }
                alert("The bibliography stays as it is.", "The document changed while Leaf tried it. Choose Write Out Bibliography again.")
            }
        }
    }
}

// MARK: Live editing

extension ProjectStore: LiveHost {
    private var liveView: LeafTextView? {
        guard let editor, let selection, editor.document == selection, editor.revision == textRevision else { return nil }
        return editor.textView
    }

    var livePath: String? { liveView == nil ? nil : selection.flatMap(relativePath) }
    var liveText: String { liveView?.string ?? text }
    var isComposing: Bool { liveView?.hasMarkedText() == true }
    var isSaved: Bool { !dirty }
    func take(_ op: TextOp) { liveView?.take(op, by: .coauthor) }
    func takeBack(_ op: TextOp) { liveView?.takeBack(op) }
    func saveLive() { saveNow(quietly: true) }
    func show(_ carets: [Coauthor]) { editor?.textView?.show(carets) }
    func showReviews(_ reviews: [Reviewing.Item]) {
        guard let tv = liveView else { return }
        tv.reviewMarks = reviews.compactMap { ReviewMark($0, in: tv.nsString.length) }
        if let id = awaitedReview, reviews.contains(where: { $0.id == id }) { awaitedReview = nil; editor?.go(toReview: id) }
    }

    /// Go to a comment or change in the open file, or in the one at `path`, once that is edited live.
    func reveal(_ review: Reviewing.Item, in path: String? = nil) {
        guard let path, let root else { editor?.go(toReview: review.id); return }
        awaitedReview = review.id
        select(root.appendingPathComponent(path))
    }
    /// The line of the open file it is on.
    func line(of review: Reviewing.Item) -> Int? { liveView.map { $0.lines().line(at: min(review.range.location, $0.nsString.length)) } }
    var liveCaret: (row: Int, column: Int)? {
        guard let tv = editor?.textView else { return nil }
        let caret = tv.selectedRange().location, line = tv.lines().line(at: caret) - 1
        return (line, caret - tv.lines().starts[line])
    }
}

private extension NSApplication {
    /// Wait until you are in Leaf; if you are in another app, its icon in the Dock bounces once to call you.
    func whenActive() async {
        guard !isActive else { return }
        requestUserAttention(.informationalRequest)
        for await _ in NotificationCenter.default.notifications(named: Self.didBecomeActiveNotification).map({ _ in }) { return }
    }
}

private extension NSAlert {
    /// With keyboard navigation on, a button has the keys from the start, and the space bar presses it.
    /// For an alert that may come up while you type: they go nowhere, until Tab takes them to a button.
    @MainActor func keepKeysOffButtons() {
        final class Nowhere: NSView { override var acceptsFirstResponder: Bool { true } }
        let nowhere = Nowhere(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        accessoryView = nowhere
        window.initialFirstResponder = nowhere
    }

    /// Show it and wait for the answer. `runModal` right in a task would hold up all else on the main actor
    /// until you answer: sync, live editing. It would also bring Leaf before the app you are in, so it waits until you are back.
    @MainActor @discardableResult
    func answer() async -> NSApplication.ModalResponse {
        await NSApp.whenActive()
        return await withCheckedContinuation { answered in
            RunLoop.main.perform { MainActor.assumeIsolated { answered.resume(returning: self.runModal()) } }
        }
    }
}

import AppKit
import Foundation
import PDFKit

/// All state for one open project: tree, open file, compile results, sync.
@MainActor
final class ProjectStore: ObservableObject {
    @Published var root: URL?
    @Published var tree: [FileNode] = []
    @Published var selection: URL?
    /// Set on every keystroke, so no work here may scale with the document (no string compares).
    @Published var text: String = "" { didSet { if !dirty { dirty = true }; scheduleAutosave() } }
    @Published private(set) var dirty = false
    @Published var jumpToLine: Int?

    @Published var config = ProjectConfig()
    @Published private(set) var mainFile: URL?
    @Published private(set) var pdfURL: URL?
    @Published private(set) var pdfRevision = 0
    @Published private(set) var isCompiling = false
    @Published private(set) var issues: [CompileIssue] = []
    @Published private(set) var log = ""
    @Published var showLog = false
    @Published private(set) var pdfHighlight: SyncTeXTarget?
    @Published var statusMessage: String?
    @Published var showOverleafPicker = false
    @Published var showConflicts = false

    let sync = SyncEngine()

    /// The open file's contents as last read from or written to disk.
    private var savedText = ""
    private var autosaveTask: Task<Void, Never>?
    private var watcher: DirectoryWatcher?

    var engine: TeXEngine {
        get { TeXEngine(rawValue: config.engine) ?? .pdflatex }
        set { config.engine = newValue.rawValue; persistConfig() }
    }

    init() {
        sync.onRemoteChange = { [weak self] in self?.reloadAfterRemoteChange() }
        sync.willSync = { [weak self] in self?.saveNow() }
        sync.onConflict = { [weak self] in self?.showConflicts = true }
        // `open Leaf.app --args -LeafOpenProject <folder> [-LeafTypesetOnOpen YES]` opens a folder
        // without making it the remembered project (used for scripted runs and screenshots).
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: "LeafOpenProject") {
            open(URL(fileURLWithPath: (path as NSString).expandingTildeInPath), remember: false)
            if defaults.bool(forKey: "LeafTypesetOnOpen") { compile() }
        } else if let last = defaults.url(forKey: "lastProject"),
                  FileManager.default.fileExists(atPath: last.path) {
            open(last)
        }
    }

    // MARK: Opening

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Project"
        panel.message = "Choose the folder that holds your LaTeX project"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, remember: Bool = true) {
        saveNow()
        root = url
        if remember { UserDefaults.standard.set(url, forKey: "lastProject") }
        config = ProjectConfig.load(root: url)
        refreshTree()
        mainFile = config.mainFile.map { url.appendingPathComponent($0) }
            ?? Compiler.detectMainFile(in: url)
        let existingPDF = mainFile.map {
            url.appendingPathComponent(Compiler.buildDirName)
                .appendingPathComponent($0.deletingPathExtension().lastPathComponent + ".pdf")
        }
        pdfURL = existingPDF.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        pdfRevision += 1
        issues = []
        if let mainFile { select(mainFile) }
        sync.open(root: url)
        watcher = DirectoryWatcher(url: url) { [weak self] in self?.refreshTree() }
    }

    /// Download an Overleaf project into `parent/<name>`, link it for sync and open it.
    func openFromOverleaf(_ project: OverleafProject, into parent: URL) async throws {
        guard let cookie = Keychain.load(account: ProjectConfig.cookieAccount) else { throw SyncError.authExpired }
        let safe = project.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var dest = parent.appendingPathComponent(safe)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {      // never overwrite an existing folder
            dest = parent.appendingPathComponent("\(safe) \(n)"); n += 1
        }
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let backend = OverleafWebBackend(projectId: project.id, sessionCookie: cookie, rootFolderId: nil)
        do {
            try await backend.downloadSnapshot(into: dest)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        var cfg = ProjectConfig()
        cfg.kind = .overleaf
        cfg.overleafProjectId = project.id
        cfg.save(root: dest)
        SyncEngine.markInSync(root: dest)
        open(dest)
    }

    func refreshTree() {
        guard let root else { tree = []; return }
        tree = FileNode.scan(root).children ?? []
    }

    func select(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return }
        guard Self.isTextFile(url) else {
            if url.pathExtension.lowercased() == "pdf" { pdfURL = url; pdfRevision += 1 }
            else { NSWorkspace.shared.open(url) }
            return
        }
        saveNow()
        selection = url
        let s = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
        text = s
        savedText = s
        dirty = false
    }

    static func isTextFile(_ url: URL) -> Bool {
        ["tex", "bib", "sty", "cls", "bst", "txt", "md", "latexmkrc", "cfg", "def", "dtx", "ins", ""]
            .contains(url.pathExtension.lowercased())
    }

    func setMainFile(_ url: URL) {
        guard let root else { return }
        mainFile = url
        config.mainFile = url.path.replacingOccurrences(of: root.path + "/", with: "")
        persistConfig()
    }

    func persistConfig() {
        guard let root else { return }
        config.save(root: root)
        sync.reconfigure()
    }

    // MARK: Saving

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard dirty, let url = selection else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedText = text
            dirty = false
            sync.noteSaved()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// After a sync brought files down from Overleaf: show the open file's new contents and
    /// typeset again so the PDF matches.
    ///
    /// If you typed while the sync ran, the editor holds edits made on the old version. Then
    /// nothing is replaced: it becomes a conflict (base = what was last on disk, yours = the
    /// editor, Overleaf's = the file just pulled) and the conflict sheet asks which to keep,
    /// offering a merge when the two changed different lines.
    private func reloadAfterRemoteChange() {
        refreshTree()
        applyRemoteChange()
    }

    private func applyRemoteChange() {
        defer { if pdfURL != nil, !isCompiling { compile() } }
        guard let url = selection, let path = relativePath(url),
              let theirs = try? String(contentsOf: url, encoding: .utf8), theirs != savedText else { return }
        let mine = text, base = savedText
        savedText = theirs                                  // what the file on disk now holds
        if !dirty || mine == base || mine == theirs {       // nothing of yours to lose
            if text != theirs { text = theirs }
            dirty = false
            autosaveTask?.cancel()
            sync.note("reloaded \(url.lastPathComponent) in the editor")
            return
        }
        sync.raise(SyncConflict(path: path, base: Data(base.utf8), theirs: Data(theirs.utf8)))
    }

    // MARK: Conflicts

    func relativePath(_ url: URL) -> String? {
        guard let root else { return nil }
        let r = root.standardizedFileURL.path + "/", u = url.standardizedFileURL.path
        return u.hasPrefix(r) ? String(u.dropFirst(r.count)) : nil
    }

    private func isOpen(_ path: String) -> Bool { selection.flatMap { relativePath($0) } == path }

    /// Your side of a conflict right now: the editor's text if the file is open, else the file.
    func currentContents(of c: SyncConflict) -> Data? {
        guard let root else { return nil }
        if isOpen(c.path) { return Data(text.utf8) }
        return try? Data(contentsOf: root.appendingPathComponent(c.path))
    }

    /// Keep `content` (yours, Overleaf's or the merge; nil = deleted) and show it in the editor.
    func resolve(_ c: SyncConflict, keeping content: Data?) {
        let open = isOpen(c.path)
        if open { autosaveTask?.cancel() }
        sync.resolve(c, with: content)
        if open {
            let s = content.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if text != s { text = s }
            savedText = s
            dirty = false
            autosaveTask?.cancel()
            if content == nil { selection = nil }
        }
        refreshTree()
        if pdfURL != nil, !isCompiling { compile() }
    }

    // MARK: Compile

    func compile() {
        guard let root, let main = mainFile, !isCompiling else { return }
        saveNow()
        isCompiling = true
        Task {
            let out = await Compiler.compile(main: main, root: root, engine: engine)
            isCompiling = false
            issues = out.issues
            log = out.log
            if let pdf = out.pdf { pdfURL = pdf; pdfRevision += 1 }
            if out.pdf == nil && out.issues.isEmpty { showLog = true }   // e.g. latexmk missing
        }
    }

    // MARK: SyncTeX

    /// ⌘-click in the editor → highlight the matching spot in the PDF.
    ///
    /// SyncTeX gives the page(s); the glyphs of that exact line come from the page's text
    /// alignment (`LayoutAlign`). A line that prints nothing itself (`\begin{itemize}`, `\pause`)
    /// shows the next line that does.
    func forwardSearch(line: Int) {
        guard let root, let file = selection, let pdf = pdfURL else { return }
        saveNow()
        let heights = PDFPageHeights(url: pdf)
        let anchor = SyncTeX.anchorLine(for: line, in: text)
        Task {
            guard let t = await SyncTeX.forward(file: file, line: anchor, pdf: pdf, root: root,
                                                pageHeight: heights.height(of:)) else {
                flash("No PDF location for line \(line). Typeset (⌘B) and try again."); return
            }
            let pages = t.pages.isEmpty ? [t.pageIndex] : t.pages
            // 1. The line's own glyphs, on the first page (overlay) that shows them.
            for p in pages {
                if let model = await layoutPage(p, pdf: pdf, root: root, file: file) {
                    let r = model.rects(for: line)
                    if !r.isEmpty { pdfHighlight = SyncTeXTarget(pageIndex: p, rects: r, pages: pages); return }
                }
            }
            // 2. A line that prints nothing: the nearest following (else preceding) line that does.
            if let p = pages.first, let model = await layoutPage(p, pdf: pdf, root: root, file: file) {
                let shown = model.shownLines
                let span = SyncTeX.collectingSpans(in: text).last { $0.begin <= line && line <= $0.end }
                let hi = span?.end ?? line + 40, lo = span?.begin ?? line - 40
                if let next = shown.filter({ $0 > line && $0 <= hi }).min() ?? shown.filter({ $0 < line && $0 >= lo }).max() {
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
            guard let hit = await SyncTeX.inverse(pageIndex: pageIndex, x: x, y: y, pdf: pdf, root: root) else {
                flash("No source location here. Typeset (⌘B) and try again."); return
            }
            let (file, line) = hit
            if file != selection { select(file) }
            // The glyph under the pointer, via the page's text alignment.
            if let model = await layoutPage(pageIndex, pdf: pdf, root: root, file: file),
               let doc = PDFDocument(url: pdf), let page = doc.page(at: pageIndex) {
                let box = page.bounds(for: .mediaBox)
                let p = CGPoint(x: box.minX + x, y: box.maxY - y)
                let l = model.line(at: p, on: page)
                if let l { jumpToLine = l; return }
            }
            // No alignment for this page: SyncTeX's own answer, or the start of the frame/display it names.
            jumpToLine = SyncTeX.refinementRange(forResultLine: line, in: text)?.lowerBound ?? line
        }
    }

    // MARK: Page text alignment

    private var layoutCache: [Int: LayoutPage] = [:]
    private var pageRanges: [Int: ClosedRange<Int>] = [:]
    private var pageRangesKey = ""

    private var layoutCacheKey = ""

    /// The aligned model of a page, built once per PDF revision and source text.
    /// The source range is every line SyncTeX records on the page, widened to
    /// whole frames and displays, and back to the start of the first paragraph (SyncTeX credits a
    /// paragraph's text to the line where the paragraph ends, so the true lines can lie before).
    func layoutPage(_ pageIndex: Int, pdf: URL, root: URL, file: URL) async -> LayoutPage? {
        let key = "\(pdfRevision)|\(file.path)|\(text.hashValue)"
        if key != layoutCacheKey { layoutCache = [:]; layoutCacheKey = key }
        if let m = layoutCache[pageIndex] { return m }
        let text = self.text
        guard let doc = PDFDocument(url: pdf), let page = doc.page(at: pageIndex) else { return nil }
        let box = page.bounds(for: .mediaBox)
        let glyphs = LayoutPage.glyphs(on: page).glyphs
        let real = glyphs.indices.filter { !glyphs[$0].scalars.isEmpty && glyphs[$0].rect.width > 0 }
        guard !real.isEmpty else { return nil }
        // Every line SyncTeX records on this page, from the .synctex file itself (once per PDF);
        // else, if that can't be read, what `synctex edit` says for a sample of the page's glyphs.
        if pageRangesKey != key {
            pageRanges = await SyncTeX.pageLineRanges(pdf: pdf, file: file, root: root)
            pageRangesKey = key
        }
        var found: [Int] = pageRanges[pageIndex].map { [$0.lowerBound, $0.upperBound] } ?? []
        if found.isEmpty {
            let n = 16
            var picks = Set([real.first!, real.last!])
            for q in 0..<n { picks.insert(real[q * (real.count - 1) / (n - 1)]) }
            let samples = picks.sorted().map { glyphs[$0].rect }
            let wanted = file.standardizedFileURL.resolvingSymlinksInPath().path
            found = await withTaskGroup(of: Int?.self) { group in
                for r in samples {
                    group.addTask {
                        let hit = await SyncTeX.inverse(pageIndex: pageIndex, x: Double(r.midX - box.minX),
                                                        y: Double(box.maxY - r.midY), pdf: pdf, root: root)
                        guard let hit, hit.0.standardizedFileURL.resolvingSymlinksInPath().path == wanted else { return nil }
                        return hit.1
                    }
                }
                var out: [Int] = []
                for await l in group { if let l { out.append(l) } }
                return out
            }
        }
        guard var lo = found.min(), var hi = found.max() else { return nil }
        for s in SyncTeX.collectingSpans(in: text) {
            if (s.begin <= lo && lo <= s.end) { lo = min(lo, s.begin) }
            if (s.begin <= hi && hi <= s.end) { hi = max(hi, s.end) }
        }
        lo = SyncTeX.paragraphStart(of: lo, in: text)
        let range = lo...hi
        let model = await Task.detached(priority: .userInitiated) { () -> LayoutPage? in
            guard let d = PDFDocument(url: pdf), let pg = d.page(at: pageIndex) else { return nil }
            return LayoutPage.build(page: pg, pageIndex: pageIndex, text: text, range: range)
        }.value
        if key == layoutCacheKey, let model { layoutCache[pageIndex] = model }
        return model
    }

    private func flash(_ message: String) {
        statusMessage = message
        Task {
            try? await Task.sleep(for: .seconds(3))
            if statusMessage == message { statusMessage = nil }
        }
    }

    func reveal(_ issue: CompileIssue) {
        guard let root else { return }
        let url = root.appendingPathComponent(issue.file)
        guard issue.line > 0 else { NSWorkspace.shared.activateFileViewerSelecting([url]); return }
        if url != selection { select(url) }
        jumpToLine = issue.line
    }
}

/// Re-scans the tree when files are added/removed (FSEvents, coalesced).
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let callback: @MainActor () -> Void

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        callback = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let w = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in w.callback() }
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

/// Page heights of a PDF, read once per search (SyncTeX needs them to flip the y axis).
struct PDFPageHeights {
    private let heights: [CGFloat]
    init(url: URL) {
        guard let doc = CGPDFDocument(url as CFURL) else { heights = []; return }
        heights = (0..<doc.numberOfPages).map { i in
            doc.page(at: i + 1)?.getBoxRect(.mediaBox).height ?? 0      // CGPDF pages are 1-based
        }
    }
    func height(of index: Int) -> CGFloat? { heights.indices.contains(index) ? heights[index] : nil }
}

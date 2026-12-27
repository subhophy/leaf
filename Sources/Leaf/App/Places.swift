import Foundation

/// Where you were in a text file: what was at the top of the view, and the caret.
struct TextPlace: Codable, Equatable {
    /// See `LeafTextView.Place`.
    var top: TextAnchor, offset: CGFloat
    var caret: TextAnchor
}

/// Where you were in a project: the open file, and your place in each file and PDF you had open, to come back to
/// when you open the file, or the project, again. Kept in `.leaf/places.json`, so on this Mac only.
/// Scripted runs neither read nor write it: they start from the same state each time.
@MainActor
final class Places {
    private struct Saved: Codable, Equatable {
        /// The file in the editor, and the one shown in its place (`ProjectStore.shownFile`).
        var open: String?, shown: String?
        var texts: [String: TextPlace] = [:]
        var pdfs: [String: LeafPDFView.Spot] = [:]
    }

    private static let file = "places.json"
    private var root: URL?
    private var now = Saved(), written = Saved()

    /// Follow the project in `root`, from where you left it (nil: none).
    func open(_ root: URL?) {
        self.root = root
        written = root.flatMap { Projects.scripted ? nil : LeafFolder.load(Saved.self, Self.file, root: $0) } ?? Saved()
        now = written
        now.texts = now.texts.filter { url($0.key) != nil }
        now.pdfs = now.pdfs.filter { url($0.key) != nil }
    }

    /// The files you left open, those still there: the editor's first.
    var left: (open: URL?, shown: URL?) { (now.open.flatMap(url), now.shown.flatMap(url)) }

    func save(open: URL?, shown: URL?) {
        guard let root, root.isFolderOnDisk == true else { return }
        now.open = open.flatMap(path)
        now.shown = shown.flatMap(path)
        guard now != written, !Projects.scripted else { return }
        LeafFolder.save(now, Self.file, root: root)
        written = now
    }

    subscript(text file: URL) -> TextPlace? {
        get { path(file).flatMap { now.texts[$0] } }
        set { if let p = path(file) { now.texts[p] = newValue } }
    }

    subscript(pdf file: URL) -> LeafPDFView.Spot? {
        get { path(file).flatMap { now.pdfs[$0] } }
        set { if let p = path(file) { now.pdfs[p] = newValue } }
    }

    private func path(_ file: URL) -> String? { root.flatMap { file.path(inside: $0) } }

    private func url(_ path: String) -> URL? {
        guard path.staysInside, let url = root?.appendingPathComponent(path), url.isFolderOnDisk == false else { return nil }
        return url
    }
}

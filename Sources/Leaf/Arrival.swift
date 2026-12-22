import Foundation

/// Files and folders on their way into a folder of the project: dropped on the sidebar, or chosen in
/// Add Files…. They are copied to a place of their own first, so a copy that fails leaves the project
/// as it was, and then moved in: a folder joins one of the same name, and a file that is there
/// already is left alone or, if you say so, goes to the Trash.
struct Arrival {
    /// What went into the project: a file, or a whole folder it didn't have.
    struct Placed {
        let url: URL
        /// Whether nothing was there before.
        let isNew: Bool
        /// The file it replaced, in the Trash (nil too where the disk has none).
        let old: URL?
    }

    private let stage: URL, folder: URL
    /// Files of the folder that others of the same name, with other contents, come for.
    private(set) var clashes: [URL] = []
    /// Items left out, as Leaf would neither show nor sync them: what TeX makes itself, and dot files.
    private(set) var leftOut: [String] = []

    /// Copy `items` to the side. It reads all of them, so not on the main thread.
    init(_ items: [URL], for folder: URL) throws {
        let fm = FileManager.default
        self.folder = folder
        // On the project's own disk, so that moving them in is one quick step.
        stage = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
        do {
            for item in items {
                let source = try URL(resolvingAliasFileAt: item)
                let isLink = try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
                let name = (isLink ? item : source).lastPathComponent
                if name.hasPrefix(".") || FileNode.isHidden(URL(fileURLWithPath: name)) { leftOut.append(name); continue }
                guard source.isFolderOnDisk == true else { try fm.copyItem(at: source, to: stage.appendingPathComponent(name)); continue }
                guard folder.path(inside: source) == nil, folder.resolvingSymlinksInPath().path != source.resolvingSymlinksInPath().path
                else { throw Refusal.insideItself(name) }
                _ = try fm.contentsOfDirectory(atPath: source.path)            // says so if it can't be read
                let copy = stage.appendingPathComponent(name)
                try fm.createDirectory(at: copy, withIntermediateDirectories: true)
                try fm.copy(Snapshot.listFiles(source), from: source, to: copy)
            }
            for (item, place) in Self.pairs(stage, folder) where place.isFolderOnDisk == false && item.isFolderOnDisk == false {
                if fm.contentsEqual(atPath: item.path, andPath: place.resolvingSymlinksInPath().path) { try fm.removeItem(at: item) }
                else { clashes.append(place) }
            }
        } catch {
            discard()
            throw error
        }
    }

    enum Refusal: LocalizedError {
        case insideItself(String), exists(String)
        var errorDescription: String? {
            switch self {
            case .insideItself(let name): "“\(name)” can't be added to a folder inside it."
            case .exists(let name): "The project already has something else named “\(name)” there."
            }
        }
    }

    /// Move everything in, all of it or nothing; without `replacing`, all but what clashes.
    func place(replacing: Bool) throws -> [Placed] {
        let fm = FileManager.default
        var placed: [Placed] = []
        do {
            for (item, place) in Self.pairs(stage, folder) {
                let there = place.isFolderOnDisk, isClash = clashes.contains(place)
                if isClash && !replacing { continue }
                // Only a file you were asked about is replaced, never a folder, or a file that came since.
                guard there == nil || isClash else { throw Refusal.exists(place.lastPathComponent) }
                let old = there == nil ? nil : try fm.discard(place)
                placed.append(Placed(url: place, isNew: there == nil, old: old))
                try fm.moveItem(at: item, to: place)
            }
        } catch {
            for p in placed { try? p.takeBack() }
            throw error
        }
        return placed
    }

    /// Remove what is left at the side.
    func discard() { try? FileManager.default.removeItem(at: stage) }

    /// Each item of `from` that can go into `to` as a whole, with its place there: a file, or a
    /// folder `to` doesn't have.
    private static func pairs(_ from: URL, _ to: URL) -> [(item: URL, place: URL)] {
        let items = (try? FileManager.default.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? []
        return items.sorted { $0.path < $1.path }.flatMap { item in
            let place = to.appendingPathComponent(item.lastPathComponent)
            return item.isFolderOnDisk == true && place.isFolderOnDisk == true ? pairs(item, place) : [(item, place)]
        }
    }
}

extension Arrival.Placed {
    /// Take it out again, to the Trash, and put back what it replaced. One whose old file is gone for
    /// good stays.
    func takeBack() throws {
        guard isNew || old != nil else { return }
        if url.isFolderOnDisk != nil { try FileManager.default.discard(url) }
        if let old { try FileManager.default.moveItem(at: old, to: url) }
    }
}

import Foundation

/// What a project folder remembers of its syncs, in `.leaf/`: the base (the files' hashes as of the
/// last sync, B in `SyncEngine`), a copy of each text file as of then, and the conflicts waiting for
/// you. The files are the truth, not any copy in memory: another copy of Leaf may have the folder
/// open too. So every change reads them, changes what it is about and writes them back (`update`).
///
/// All of it is only valid for the online copy (`ProjectConfig.link`) it was made with. A base taken
/// against another project would read every file missing there as deleted there, and remove it here.
/// So the state records its link, and a new link starts afresh: with B = ∅ a sync can only pull,
/// upload or ask, never delete.
struct SyncState: Equatable {
    var base: Snapshot.Manifest = [:]
    /// Files changed on both sides. Their paths are neither uploaded nor pulled.
    var conflicts: [SyncConflict] = []
    /// Hashes of the files on their way to Overleaf. One still listed at the next sync was cut off
    /// (a quit, a lost connection): if Overleaf holds it, it did arrive, and is the base.
    var sending: Snapshot.Manifest = [:]
    /// Moves made here and not yet online. Until then `base` has the files where they are online.
    var moves: [FileMove] = []
    /// Files you deleted here, and said yes to deleting online, that are still there; named as in `base`.
    /// Only these are ever deleted online: any other file missing here comes back.
    var deletions: Set<String> = []

    private static let baseFile = "base.json", conflictsFile = "conflicts.json", sendingFile = "sending.json", movesFile = "moves.json"
    private static let deletionsFile = "deletions.json"
    private static let copies = "base", linkFile = "link"

    // MARK: Reading and changing

    /// The state as it is on disk; empty if it belongs to another link.
    static func load(_ root: URL, link: String) -> SyncState {
        guard belongs(root, to: link) else { return SyncState() }
        func hashes(_ file: String) -> Snapshot.Manifest {
            (LeafFolder.load(Snapshot.Manifest.self, file, root: root) ?? [:]).filter(\.key.staysInside)
        }
        return SyncState(base: hashes(baseFile),
                         conflicts: (LeafFolder.load([SyncConflict].self, conflictsFile, root: root) ?? []).filter(\.path.staysInside),
                         sending: hashes(sendingFile),
                         moves: (LeafFolder.load([FileMove].self, movesFile, root: root) ?? [])
                             .filter { $0.from.staysInside && $0.to.staysInside },
                         deletions: (LeafFolder.load(Set<String>.self, deletionsFile, root: root) ?? []).filter(\.staysInside))
    }

    /// The files the online copy holds, or is being sent, that are the file `path` of this folder or in
    /// the folder `path`; named as in `base`.
    func online(_ path: String) -> Set<String> {
        let place = FileMove(from: path, to: path)
        return Set(base.keys).union(sending.keys).subtracting(deletions).filter { place.moved(moves.moved($0)) != nil }
    }

    /// The file `path` of this folder, or those in the folder `path`, are not to be deleted online after all.
    mutating func keep(_ path: String) {
        let place = FileMove(from: path, to: path), moves = self.moves
        deletions = deletions.filter { place.moved(moves.moved($0)) == nil }
    }

    /// The first move waiting is dealt with. Unless both places are taken online (not
    /// `done`), its files count as moved; else each is compared as it is.
    mutating func finishMove(_ done: Bool, root: URL) {
        let move = moves.removeFirst()
        if done { follow(move, root: root) }
    }

    /// What is known of the files that moved goes with them.
    mutating func follow(_ move: FileMove, root: URL) {
        for p in Set(base.keys).union(sending.keys) {
            guard let new = move.moved(p) else { continue }
            let text = copy(of: p, root: root)
            base[new] = base.removeValue(forKey: p)
            sending[new] = sending.removeValue(forKey: p)
            if deletions.remove(p) != nil { deletions.insert(new) }
            Self.storeCopy(nil, of: p, root: root)            // first: the two may be one file but for case
            Self.storeCopy(text, of: new, root: root)
        }
    }

    /// Change the state on disk, and files of the project with it, while no other copy of Leaf does.
    /// Returns the new state; nil, with nothing done, if the folder is linked elsewhere by now.
    static func update(_ root: URL, link: String, _ change: (inout SyncState) -> Void) -> SyncState? {
        LeafFolder.exclusively(root) {
            guard belongs(root, to: link) else { return nil }
            let old = load(root, link: link)
            var new = old
            change(&new)
            new.save(root, over: old)
            return new
        }
    }

    private func save(_ root: URL, over old: SyncState?) {
        func save<T: Encodable>(_ value: T, _ file: String, empty: Bool) {
            if empty { LeafFolder.remove(file, root: root) } else { LeafFolder.save(value, file, root: root) }
        }
        if base != old?.base { LeafFolder.save(base, Self.baseFile, root: root) }
        if conflicts != old?.conflicts { save(conflicts, Self.conflictsFile, empty: conflicts.isEmpty) }
        if sending != old?.sending { save(sending, Self.sendingFile, empty: sending.isEmpty) }
        if moves != old?.moves { save(moves, Self.movesFile, empty: moves.isEmpty) }
        if deletions != old?.deletions { save(deletions, Self.deletionsFile, empty: deletions.isEmpty) }
    }

    /// Both sides hold `data` at `p` (nil: neither has the file).
    mutating func agree(on data: Data?, at p: String, root: URL) {
        base[p] = data.map(Snapshot.hash)
        sending[p] = nil
        Self.storeCopy(data, of: p, root: root)
    }

    // MARK: The link

    private static func storedLink(_ root: URL) -> String? {
        (try? String(contentsOf: LeafFolder.url(root, linkFile), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// State from builds that didn't record the link belongs to the current one.
    private static func belongs(_ root: URL, to link: String) -> Bool { storedLink(root).map { $0 == link } ?? true }

    /// Make the state `link`'s, starting afresh if it was another's. Returns whether it was.
    static func adopt(_ link: String, root: URL) -> Bool {
        LeafFolder.exclusively(root) {
            let stored = storedLink(root)
            guard stored != link else { return false }
            if stored != nil { start(SyncState(), root: root) }
            saveLink(link, root)
            return stored != nil
        }
    }

    /// Record `source` (by default the folder itself) as the last state both sides shared with
    /// `link`: after a fresh download, or after creating the online copy from this folder.
    /// `only` limits it to the paths the online copy really holds, so a file it didn't take
    /// counts as new here (and is uploaded) rather than as deleted there (and removed here).
    static func markInSync(root: URL, link: String, source: URL? = nil, only: Set<String>? = nil) {
        let src = source ?? root
        LeafFolder.exclusively(root) {
            var state = SyncState()
            state.base = Snapshot.manifest(src).filter { only?.contains($0.key) ?? true }
            start(state, root: root)
            for p in state.base.keys { storeCopy(try? Data(contentsOf: src.appendingPathComponent(p)), of: p, root: root) }
            saveLink(link, root)
        }
    }

    private static func start(_ state: SyncState, root: URL) {
        LeafFolder.remove(copies, root: root)
        _ = makeCopiesFolder(root)
        state.save(root, over: nil)
    }

    private static func saveLink(_ link: String, _ root: URL) {
        try? Data(link.utf8).write(creatingFolderTo: LeafFolder.url(root, linkFile))
    }

    // MARK: Copies of the last-synced text

    // The common ancestor for merges. Text only (binary files can't be merged anyway), so images
    // don't double the project's size on disk.

    /// Make the copies' folder. Whether it had to: older builds kept no copies, so they are due.
    static func makeCopiesFolder(_ root: URL) -> Bool {
        let url = LeafFolder.url(root, copies)
        guard url.isFolderOnDisk == nil else { return false }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return true
    }

    /// The last-synced content of `p`, if a copy exists and still matches the base.
    func copy(of p: String, root: URL) -> Data? {
        guard let hash = base[p], let d = try? Data(contentsOf: LeafFolder.url(root, Self.copies).appendingPathComponent(p)),
              Snapshot.hash(d) == hash else { return nil }
        return d
    }

    private static func storeCopy(_ data: Data?, of p: String, root: URL) {
        let url = LeafFolder.url(root, copies).appendingPathComponent(p)
        guard let data, data.count <= 8_000_000, String(data: data, encoding: .utf8) != nil else {
            try? FileManager.default.removeItem(at: url); return
        }
        try? data.write(creatingFolderTo: url)
    }
}

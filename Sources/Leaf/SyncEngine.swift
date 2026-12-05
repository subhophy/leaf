import CryptoKit
import Foundation
import Network

/// File hashes of a project tree, keyed by "/"-separated relative path.
enum Snapshot {
    typealias Manifest = [String: String]   // path → SHA-256 hex

    static func listFiles(_ root: URL) -> [String] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        let outputs = BuildOutputs.paths(root)                     // Leaf's own, not the project's
        let prefix = root.standardizedFileURL.path + "/"           // the usual spelling: no syscalls
        for case let url as URL in e {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if FileNode.isHidden(url) { if values?.isDirectory == true { e.skipDescendants() }; continue }
            guard values?.isRegularFile == true else { continue }
            let p = url.standardizedFileURL.path
            guard let rel = p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : url.path(inside: root)
            else { continue }
            if rel.contains(SyncEngine.conflictMarker) { continue }   // copies made by older Leaf builds
            if outputs.contains(rel) { continue }
            out.append(rel)
        }
        return out.sorted()
    }

    static func manifest(_ root: URL) -> Manifest {
        var m: Manifest = [:]
        for rel in listFiles(root) {
            if let d = try? Data(contentsOf: root.appendingPathComponent(rel)) { m[rel] = hash(d) }
        }
        return m
    }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}

/// Offline-first, backend-agnostic sync using a three-way comparison.
///
/// State kept in `.leaf/base.json`: the manifest B of the last successful sync.
/// With L = local manifest and R = remote manifest, for each path p:
///
///     L(p) = R(p)                 → in sync
///     L(p) = B(p), R(p) ≠ B(p)    → remote edit   → write R into the local folder
///     R(p) = B(p), L(p) ≠ B(p)    → local edit    → upload L
///     otherwise                   → both edited   → a `SyncConflict`: nothing is written or sent;
///                                                   you pick yours, Overleaf's, or a merge
///
/// So the offline queue is implicit: it is { p : L(p) ≠ B(p) }, which survives quits and
/// crashes with no journal. Edits made offline just wait until the next successful sync.
///
/// Beside the hashes, `.leaf/base/` keeps the text of each text file as of the last sync: the
/// common ancestor a three-way merge needs.
@MainActor
final class SyncEngine: ObservableObject {
    /// Older builds saved Overleaf's side of a conflict as `name.overleaf-conflict.ext`; such
    /// leftover copies are still never uploaded.
    nonisolated static let conflictMarker = ".overleaf-conflict."

    enum State: Equatable {
        case notConfigured
        case idle
        case pending(Int)          // local edits waiting to go up
        case syncing
        case offline(Int)
        case conflict([String])
        case error(String)
    }

    @Published private(set) var state: State = .notConfigured
    @Published private(set) var isOnline = true
    @Published private(set) var lastSynced: Date?
    @Published private(set) var notes: [String] = []    // non-fatal messages (e.g. a file restored)
    /// Files changed on both sides, waiting for you. Their paths are neither uploaded nor pulled.
    @Published private(set) var conflicts: [SyncConflict] = []

    var onRemoteChange: (() -> Void)?
    /// Called when a conflict is added or found waiting on open, so it can be shown.
    var onConflict: (() -> Void)?
    /// Called first thing in `sync()` so the editor can flush unsaved text to disk.
    var willSync: (() -> Void)?

    private(set) var root: URL?
    private var backend: SyncBackend?
    private var base: Snapshot.Manifest = [:]
    private let monitor = NWPathMonitor()
    private var debounce: Task<Void, Never>?
    /// Consecutive failures; the wait before an automatic retry doubles each time (30 s … 30 min).
    private var backoff = 0
    private var busy = false
    /// A sync was asked for while one ran; run once more when it ends, so no request is lost.
    private var again = false
    /// Bumped by `open`: a sync started before a relink or another project was opened must not
    /// write its results into the new state.
    private var epoch = 0

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let online = path.status == .satisfied
                let cameBack = online && !self.isOnline
                self.isOnline = online
                if cameBack { await self.sync() } else { self.refreshState() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "leaf.netmonitor"))
    }

    // MARK: Lifecycle

    func open(root: URL) {
        self.root = root
        epoch += 1
        let config = ProjectConfig.load(root: root)
        backend = config.makeBackend()
        if let link = config.link { Self.adoptLink(link, root: root) { self.log(root, $0) } }
        base = Self.loadBase(root)
        conflicts = Self.loadConflicts(root)
        backoff = 0
        refreshState()
        if !conflicts.isEmpty { onConflict?() }
        Task { await sync() }
    }

    func reconfigure() {
        guard let root else { return }
        open(root: root)
    }

    /// The window is closing: no more syncs, and a sync under way keeps its results to itself.
    func close() {
        epoch += 1
        debounce?.cancel()
        root = nil
        backend = nil
    }

    deinit { monitor.cancel() }

    /// Called after every save. No background polling: we sync 10 s after the last save,
    /// when the network returns, on open, and when you press Sync Now.
    func noteSaved() {
        refreshState()
        scheduleSync(after: 10)
    }

    private func scheduleSync(after seconds: Double) {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            // Its own task, not this one: a later save cancels the wait, never a sync under way
            // (cancelling it mid-download used to drop pulls while you typed).
            Task { await self?.sync() }
        }
    }

    /// After a failure, retry once later with exponential backoff; give up on auth/rate-limit errors.
    private func retryLater(_ error: Error) {
        switch error {
        case SyncError.authExpired, SyncError.rateLimited: return
        default:
            backoff += 1
            scheduleSync(after: min(30 * pow(2, Double(backoff - 1)), 1800))
        }
    }

    // MARK: Sync

    func sync() async {
        guard let root, let backend else { refreshState(); return }
        guard !busy else { again = true; return }
        busy = true
        defer {
            busy = false
            if case .syncing = state { refreshState() }     // finished in step: show idle / pending
            if again { again = false; Task { await sync() } }
        }
        let started = Date(), epoch = self.epoch
        guard isOnline else { log(root, "skipped: macOS reports no network"); refreshState(); return }
        willSync?()
        state = .syncing
        notes = []

        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("leaf-\(UUID().uuidString)")
        let remoteDir = tmp.appendingPathComponent("remote")
        defer { try? fm.removeItem(at: tmp) }

        do {
            try fm.createDirectory(at: remoteDir, withIntermediateDirectories: true)
            try await backend.downloadSnapshot(into: remoteDir)
        } catch SyncError.offline {
            log(root, "offline: could not reach Overleaf")
            state = .offline(await Self.pendingCount(root, base)); return   // the network monitor will retry
        } catch {
            log(root, "download failed: \(error.localizedDescription)")
            state = .error(error.localizedDescription); retryLater(error); return
        }

        // Leaf's build output (its PDF) is left out on both sides, whatever Overleaf holds there.
        let outputs = BuildOutputs.paths(root)
        let R = await Self.manifest(remoteDir).filter { !outputs.contains($0.key) }
        let L = await Self.manifest(root)
        guard epoch == self.epoch else { return }
        let oldBase = base
        var newBase = base
        var found: [SyncConflict] = []
        var pulled = false
        var pulls = 0, uploads = 0
        var stop: SyncError?
        // Paths waiting for your choice stay exactly as they are until you make it.
        let held = Set(conflicts.map(\.path))

        paths: for p in Set(L.keys).union(R.keys).union(base.keys).sorted() {
            guard epoch == self.epoch else { return }               // relinked meanwhile: drop the rest
            if held.contains(p) || conflicts.contains(where: { $0.path == p }) { continue }
            let b = base[p], l = L[p], r = R[p]
            if l == r { newBase[p] = l; continue }

            // Leaf never deletes on Overleaf: a file deleted here that Overleaf still has (l ≠ r, so
            // r is there) comes back from it, as if only Overleaf had changed.
            let restore = l == nil && b != nil
            if l == b || l == nil {                       // only remote changed, or deleted here
                let local = root.appendingPathComponent(p)
                // Only if the file still holds what this sync read: you may have saved since (typing
                // while the sync ran). Then it is left alone, and the next sync sees both changes.
                guard Self.hashOfFile(local) == l else {
                    log(root, "left \(p) for the next sync: it changed here while this one ran"); continue
                }
                if r == nil { try? fm.removeItem(at: local) }
                else {
                    try? fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
                    // Replaced in one step, never missing in between.
                    if let d = try? Data(contentsOf: remoteDir.appendingPathComponent(p)) { try? d.write(to: local, options: .atomic) }
                }
                newBase[p] = r; pulled = true; pulls += 1
                if restore {
                    log(root, "restored \(p) from Overleaf: Leaf doesn't delete files there")
                    notes.append("“\(p)” came back from Overleaf: Leaf doesn't delete files there. Delete it on Overleaf in the browser.")
                } else {
                    log(root, "pulled \(p)")
                }
            } else if r == b {                            // only local changed
                do {
                    // The file as it is now, which may be newer than when this sync read it.
                    // What Overleaf then holds is exactly this, so that is what both sides share.
                    let data = try Data(contentsOf: root.appendingPathComponent(p))
                    try await backend.upload(relativePath: p, data: data)
                    newBase[p] = Snapshot.hash(data)
                    Self.storeBaseCopy(data, for: p, root: root)
                    log(root, "uploaded \(p)"); uploads += 1
                } catch SyncError.offline {
                    guard epoch == self.epoch else { return }
                    Self.saveBase(newBase, root); base = newBase
                    state = .offline(await Self.pendingCount(root, base)); return
                } catch let e as SyncError {
                    log(root, "upload of \(p) failed: \(e.localizedDescription)")
                    notes.append(e.localizedDescription)       // leave newBase[p] = b so it retries
                    if case .rateLimited = e { stop = e; break paths }   // stop uploading at once
                    if case .authExpired = e { stop = e; break paths }
                } catch {
                    log(root, "upload of \(p) failed: \(error.localizedDescription)")
                    notes.append(error.localizedDescription)
                }
            } else {                                      // both changed: ask, touch nothing
                var theirs: Data?
                if r != nil { theirs = try? Data(contentsOf: remoteDir.appendingPathComponent(p)) }
                found.append(SyncConflict(path: p, base: Self.baseCopy(p, hash: b, root: root), theirs: theirs))
            }
        }

        guard epoch == self.epoch else { return }
        // Held paths keep their base; one resolved while this sync ran has already set its own.
        for p in held.union(conflicts.map(\.path)) { newBase[p] = base[p] }
        let backfill = !fm.fileExists(atPath: Self.baseCopiesURL(root).path)
        Self.storeBaseCopies(newBase, changedFrom: oldBase, all: backfill, remote: R, remoteDir: remoteDir, root: root)
        base = newBase
        Self.saveBase(base, root)
        lastSynced = Date()
        backoff = 0
        log(root, String(format: "sync done in %.1f s: %d files on Overleaf, %d differ from here; pulled %d, uploaded %d, %d new conflict(s)",
                         Date().timeIntervalSince(started), R.count,
                         Set(L.keys).union(R.keys).filter { L[$0] != R[$0] }.count, pulls, uploads, found.count))
        for c in found { raise(c) }
        if pulled { onRemoteChange?() }
        if let stop { state = .error(stop.localizedDescription) }
        else if !conflicts.isEmpty { state = .conflict(conflicts.map(\.path)) } else { refreshState() }
    }

    // MARK: Conflicts

    /// Hold `c.path` until you choose a version, and show it.
    func raise(_ c: SyncConflict) {
        guard let root else { return }
        conflicts.removeAll { $0.path == c.path }
        conflicts.append(c)
        Self.saveConflicts(conflicts, root)
        log(root, "conflict on \(c.path): changed here and on Overleaf; waiting for your choice")
        if state != .syncing { state = .conflict(conflicts.map(\.path)) }
        onConflict?()
    }

    /// Put `content` in the local file (nil deletes it) and take Overleaf's side as the last
    /// common version, so the next sync uploads whatever you kept that differs from Overleaf's.
    /// If Overleaf changed the file again meanwhile, that sync raises a fresh conflict.
    func resolve(_ c: SyncConflict, with content: Data?) {
        guard let root else { return }
        let fm = FileManager.default
        let url = root.appendingPathComponent(c.path)
        if let content {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? content.write(to: url, options: .atomic)
        } else {
            try? fm.removeItem(at: url)
        }
        base[c.path] = c.theirs.map(Snapshot.hash)
        Self.saveBase(base, root)
        Self.storeBaseCopy(c.theirs, for: c.path, root: root)
        conflicts.removeAll { $0.path == c.path }
        Self.saveConflicts(conflicts, root)
        let kept = content == c.theirs ? "Overleaf's version" : content == nil ? "the deletion" : "your version or the merge"
        log(root, "resolved \(c.path): kept \(kept)")
        if conflicts.isEmpty, case .conflict = state { state = .idle }
        refreshState()
        scheduleSync(after: 2)
    }

    /// Hashing reads every file of the project, so it never runs on the main thread: it used to
    /// stall typing on each autosave (which refreshes the pending count) and each sync.
    nonisolated static func manifest(_ root: URL) async -> Snapshot.Manifest {
        await Task.detached(priority: .utility) { Snapshot.manifest(root) }.value
    }

    /// Files whose content differs from the last sync.
    nonisolated static func pendingCount(_ root: URL, _ base: Snapshot.Manifest) async -> Int {
        let L = await manifest(root), outputs = BuildOutputs.paths(root)
        return Set(L.keys).union(base.keys).filter { L[$0] != base[$0] && !outputs.contains($0) }.count
    }

    private var refreshGeneration = 0

    private func refreshState() {
        guard let root, backend != nil else { state = .notConfigured; return }
        if busy { return }                                  // the running sync sets the state
        if !conflicts.isEmpty { state = .conflict(conflicts.map(\.path)); return }
        refreshGeneration += 1
        let generation = refreshGeneration, base = self.base
        Task { [weak self] in
            let n = await Self.pendingCount(root, base)
            guard let self, generation == self.refreshGeneration else { return }   // a newer refresh won
            if !self.conflicts.isEmpty { return }
            if self.busy { return }
            if !self.isOnline { self.state = .offline(n) }
            else { self.state = n == 0 ? .idle : .pending(n) }
        }
    }

    /// Record a sync-related event from outside the engine (shown in Sync notes and the log).
    func note(_ line: String) {
        if let root { log(root, line) }
        notes.append(line)
    }

    /// One line per sync event in .leaf/sync.log (never credentials), so failures can be diagnosed.
    /// Each line is appended; past 200 kB the log keeps its last 100 kB of whole lines.
    private func log(_ root: URL, _ line: String) {
        let url = root.appendingPathComponent(".leaf/sync.log")
        let entry = Data("\(Date().ISO8601Format()) \(line)\n".utf8)
        guard let file = try? FileHandle(forWritingTo: url) else {         // the first line
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? entry.write(to: url, options: .atomic)
            return
        }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return }
        if size > 200_000, let old = try? Data(contentsOf: url) {
            let tail = old.suffix(100_000)
            let start = tail.firstIndex(of: 10).map { $0 + 1 } ?? tail.startIndex
            try? (tail[start...] + entry).write(to: url, options: .atomic)
        } else {
            try? file.write(contentsOf: entry)
        }
    }

    // MARK: Persistence

    private static func conflictsURL(_ root: URL) -> URL { root.appendingPathComponent(".leaf/conflicts.json") }

    private static func loadConflicts(_ root: URL) -> [SyncConflict] {
        guard let d = try? Data(contentsOf: conflictsURL(root)),
              let c = try? JSONDecoder().decode([SyncConflict].self, from: d) else { return [] }
        return c
    }

    private static func saveConflicts(_ c: [SyncConflict], _ root: URL) {
        let url = conflictsURL(root)
        if c.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(c) { try? d.write(to: url, options: .atomic) }
    }

    // Copies of the last-synced text, the common ancestor for merges. Text only (binary files
    // can't be merged anyway), so images don't double the project's size on disk.

    static func baseCopiesURL(_ root: URL) -> URL { root.appendingPathComponent(".leaf/base") }

    /// The last-synced content of `p`, if a copy exists and still matches the base hash.
    static func baseCopy(_ p: String, hash: String?, root: URL) -> Data? {
        guard let hash, let d = try? Data(contentsOf: baseCopiesURL(root).appendingPathComponent(p)),
              Snapshot.hash(d) == hash else { return nil }
        return d
    }

    static func storeBaseCopy(_ data: Data?, for p: String, root: URL) {
        let url = baseCopiesURL(root).appendingPathComponent(p)
        let fm = FileManager.default
        guard let data, data.count <= 8_000_000, String(data: data, encoding: .utf8) != nil else {
            try? fm.removeItem(at: url); return
        }
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Refresh the copies of paths whose base changed (or of all paths, the first time),
    /// taking each from whichever side holds exactly the new base version.
    private static func storeBaseCopies(_ newBase: Snapshot.Manifest, changedFrom old: Snapshot.Manifest, all: Bool,
                                        remote: Snapshot.Manifest, remoteDir: URL, root: URL) {
        try? FileManager.default.createDirectory(at: baseCopiesURL(root), withIntermediateDirectories: true)
        for p in Set(newBase.keys).union(old.keys) where all || newBase[p] != old[p] {
            guard let h = newBase[p] else { storeBaseCopy(nil, for: p, root: root); continue }
            let src = remote[p] == h ? remoteDir.appendingPathComponent(p) : root.appendingPathComponent(p)
            guard let d = try? Data(contentsOf: src), Snapshot.hash(d) == h else { continue }
            storeBaseCopy(d, for: p, root: root)
        }
    }

    private static func baseURL(_ root: URL) -> URL { root.appendingPathComponent(".leaf/base.json") }

    private static func hashOfFile(_ url: URL) -> String? { (try? Data(contentsOf: url)).map(Snapshot.hash) }

    private static func loadBase(_ root: URL) -> Snapshot.Manifest {
        guard let d = try? Data(contentsOf: baseURL(root)),
              let m = try? JSONDecoder().decode(Snapshot.Manifest.self, from: d) else { return [:] }
        return m
    }

    /// Record `source` (by default the folder itself) as the last state both sides shared with
    /// `link`: after a fresh download, or after creating the online copy from this folder.
    /// `only` limits it to the paths the online copy really holds, so a file it didn't take
    /// counts as new here (and is uploaded) rather than as deleted there (and removed here).
    static func markInSync(root: URL, link: String, source: URL? = nil, only: Set<String>? = nil) {
        let src = source ?? root
        var m = Snapshot.manifest(src)
        if let only { m = m.filter { only.contains($0.key) } }
        try? FileManager.default.removeItem(at: baseCopiesURL(root))
        saveBase(m, root)
        for p in m.keys { storeBaseCopy(try? Data(contentsOf: src.appendingPathComponent(p)), for: p, root: root) }
        saveConflicts([], root)
        try? link.write(to: linkURL(root), atomically: true, encoding: .utf8)
    }

    // The sync state (base, base copies, held conflicts) is only valid for the online copy it was
    // made with. B taken against another project would read every file missing there as deleted
    // there, and remove it here. So the state records its link, and a new link starts afresh:
    // with B = ∅ a sync can only pull, upload or ask, never delete.

    private static func linkURL(_ root: URL) -> URL { root.appendingPathComponent(".leaf/link") }

    private static func adoptLink(_ link: String, root: URL, log: (String) -> Void) {
        let fm = FileManager.default
        let stored = (try? String(contentsOf: linkURL(root), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // State from builds that didn't record the link belongs to the current one.
        if let stored, stored != link {
            try? fm.removeItem(at: baseURL(root))
            try? fm.removeItem(at: baseCopiesURL(root))
            saveConflicts([], root)
            log("linked to a different online copy: starting afresh (nothing is deleted on a first sync)")
        }
        if stored != link {
            try? fm.createDirectory(at: linkURL(root).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? link.write(to: linkURL(root), atomically: true, encoding: .utf8)
        }
    }

    private static func saveBase(_ m: Snapshot.Manifest, _ root: URL) {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(".leaf"),
                                                 withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(m) { try? d.write(to: baseURL(root), options: .atomic) }
    }
}

/// Per-project settings in `.leaf/config.json`. The Overleaf session cookie lives in the Keychain.
struct ProjectConfig: Codable {
    enum Kind: String, Codable, CaseIterable { case none, overleaf, folder }
    var kind: Kind = .none
    var overleafProjectId: String?
    var rootFolderId: String?
    var mirrorFolder: String?
    static let cookieAccount = "overleaf_session2"
    var engine: String = TeXEngine.pdflatex.rawValue
    var mainFile: String?

    static func url(_ root: URL) -> URL { root.appendingPathComponent(".leaf/config.json") }

    static func load(root: URL) -> ProjectConfig {
        guard let d = try? Data(contentsOf: url(root)),
              let c = try? JSONDecoder().decode(ProjectConfig.self, from: d) else { return ProjectConfig() }
        return c
    }

    func save(root: URL) {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(".leaf"),
                                                 withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(self) { try? d.write(to: Self.url(root), options: .atomic) }
    }

    /// The folder a `.folder` project mirrors to, if one is set.
    private var mirrorURL: URL? {
        guard let f = mirrorFolder, !f.isEmpty else { return nil }
        return URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
    }

    /// Which online copy the folder is linked to, e.g. "overleaf:<id>"; nil when not linked.
    var link: String? {
        switch kind {
        case .none: return nil
        case .folder:
            return mirrorURL.map { "folder:" + $0.standardizedFileURL.path }
        case .overleaf:
            guard let id = overleafProjectId, !id.isEmpty else { return nil }
            return "overleaf:" + id
        }
    }

    func makeBackend() -> SyncBackend? {
        switch kind {
        case .none: return nil
        case .folder:
            guard let url = mirrorURL else { return nil }
            return FolderBackend(remoteRoot: url)
        case .overleaf:
            guard let id = overleafProjectId, !id.isEmpty,
                  let cookie = Keychain.load(account: Self.cookieAccount), !cookie.isEmpty else { return nil }
            return OverleafWebBackend(projectId: id, sessionCookie: cookie, rootFolderId: rootFolderId)
        }
    }

    /// Accepts "https://www.overleaf.com/project/<id>" or a bare id.
    static func projectId(from s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = t.range(of: "/project/") {
            return String(t[r.upperBound...].prefix { $0.isHexDigit || $0.isLetter || $0.isNumber })
        }
        return t
    }
}

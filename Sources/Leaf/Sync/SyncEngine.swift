import Foundation
import Network

/// Offline-first, backend-agnostic sync using a three-way comparison.
///
/// State kept in `.leaf/base.json`: the manifest B of the last successful sync.
/// With L = local manifest and R = remote manifest, for each path p:
///
///     L(p) = R(p)                 → in sync
///     L(p) = B(p), R(p) ≠ B(p)    → remote edit   → write R into the local folder
///     R(p) = B(p), L(p) ≠ B(p)    → local edit    → upload L
///     L(p) = ∅, p ∈ D, R(p) = B(p) → deleted here → delete it there (D: `SyncState.deletions`)
///     L(p) = ∅, p ∉ D             → missing here  → write R into the local folder
///     otherwise                   → both edited   → a `SyncConflict`: nothing is written or sent;
///                                                   you pick yours, Overleaf's, or a merge
///
/// So the offline queue is implicit: it is { p : L(p) ≠ B(p) }, which survives quits and
/// crashes with no journal. Edits made offline just wait until the next successful sync.
///
/// Leaf's build output (`BuildOutputs`, the typeset PDF) goes one way: a new L(p) is uploaded, whatever R(p)
/// says. It is never pulled, deleted or held as a conflict, and it goes up at most once per `SyncPace.outputInterval`,
/// so big PDFs don't upload on every typeset. While L(p) = B(p), the one there is another computer's, and
/// stays: two that each put their own back would do so forever, as no two typesets give the same bytes.
///
/// Beside the hashes, `.leaf/base/` keeps the text of each text file as of the last sync: the
/// common ancestor a three-way merge needs.
///
/// Several copies of Leaf may have the folder open and sync it. One syncs at a time (`FileLock`),
/// from its download to its last upload, starting from the state on disk as the last sync left it
/// (`SyncState`). What it sends and receives is recorded as it goes, so a sync cut off anywhere
/// goes on from there, in whichever copy syncs next. A file edited live (`LiveSession`), by any
/// copy, is no sync's business.
@MainActor
final class SyncEngine: ObservableObject {
    enum State: Equatable {
        case notConfigured
        case signedOut             // linked, but without a session Overleaf accepts
        case idle
        case pending(Int)          // local edits waiting to go up
        case syncing
        case offline(Int)
        case conflict([String])
        case choice                // a text waits for you to say how it is to go up (`uneditable`)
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
    /// Texts with characters Overleaf's editor can't hold, waiting for you to say how they are to go up.
    @Published private(set) var uneditable: [String] = []
    /// Called with those a sync adds.
    var onUneditable: (([String]) -> Void)?
    /// Those of them you chose to send as files.
    private var asFiles: Set<String> = []
    /// Called first thing in `sync()` so the editor can flush unsaved text to disk.
    var willSync: (() -> Void)?

    /// Live editing of the open file.
    let live = LiveSession()

    private(set) var root: URL?
    private var backend: SyncBackend?
    private var link: String?
    /// The state on disk, as last read.
    private var saved = SyncState() {
        didSet { if saved.conflicts != conflicts { conflicts = saved.conflicts } }
    }
    private let monitor = NWPathMonitor()
    /// Whether Overleaf answered when last asked, by a sync or live. macOS can report a network that doesn't lead there.
    private var isReached = true
    private var debounce: Task<Void, Never>?
    /// Consecutive failures; the wait before an automatic retry doubles each time (30 s … 30 min).
    private var backoff = 0
    private var busy = false
    /// A sync was asked for while one ran; run once more when it ends, so no request is lost.
    private var again = false
    /// What kept the last sync from sending everything; shown for as long as something waits to go up.
    private var trouble: State?
    /// Notes from outside a sync, which the next one leaves in place.
    private var toldBefore: [String] = []
    /// Bumped by `open`: a sync started before a relink or another project was opened must not
    /// write its results into the new state.
    private var epoch = 0
    private var lastOutputUpload = Date.distantPast
    private var lastStart = Date.distantPast
    /// Overleaf asked for fewer requests: no sync by itself before then.
    private var slowUntil = Date.distantPast
    /// When the first save was made that no sync has taken up yet.
    private var waitingSince: Date?

    init() {
        live.needsSync = { [weak self] in self?.syncSoon() }
        live.isSyncing = { [weak self] in self?.busy == true }
        live.log = { [weak self] line in if let self, let root = self.root { self.log(root, line) } }
        live.rebased = { [weak self] in
            guard let self, let root = self.root, let link = self.link, !self.busy else { return }
            self.saved = SyncState.load(root, link: link)
            self.refreshState()
        }
        live.reached = { [weak self] reached in
            guard let self, reached != self.isReached else { return }
            self.isReached = reached
            self.refreshState()
        }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let online = path.status == .satisfied
                let cameBack = online && !self.isOnline
                self.isOnline = online
                if cameBack { self.live.hurry() }
                if cameBack { await self.sync() } else { self.refreshState() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "leaf.netmonitor"))
    }

    // MARK: Lifecycle

    func open(root: URL) {
        self.root = root
        epoch += 1
        connect(root)
        live.connect(root, link, backend)
        backoff = 0
        trouble = nil
        (uneditable, asFiles) = ([], [])
        isReached = true
        refreshState()
        if !conflicts.isEmpty { onConflict?() }
        Task { await sync() }
    }

    /// The folder's online copy, by its settings as they are now.
    private func connect(_ root: URL) {
        let config = ProjectConfig.load(root: root)
        backend = config.makeBackend(root: root)
        link = config.link
        saved = link.map { SyncState.load(root, link: $0) } ?? SyncState()
    }

    func reconfigure() {
        guard let root else { return }
        open(root: root)
    }

    /// The window is closing: no more syncs, and a sync under way keeps its results to itself.
    func close() {
        live.disconnect()
        epoch += 1
        debounce?.cancel()
        root = nil
        backend = nil
        link = nil
    }

    deinit { monitor.cancel() }

    /// Called after every save, but for a file edited live. A sync runs 2 s after the last save, or 10 s after
    /// the first one while you type on; as soon after a change that `live` hears of on Overleaf; when the network
    /// returns, on open, when you come back to Leaf, and when you press Sync Now.
    func noteSaved() {
        if case .idle = state { state = .pending(1) }          // until they are counted
        refreshState()
        syncSoon()
    }

    private func syncSoon() {
        let since = waitingSince ?? Date()
        waitingSince = since
        scheduleSync(after: min(2, since.addingTimeInterval(10).timeIntervalSinceNow))
    }

    /// You are back from another app, perhaps from Overleaf in the browser: fetch what changed there.
    func cameToFront() {
        live.hurry()
        if !busy, link != nil, Date() > lastStart.addingTimeInterval(15) { scheduleSync(after: 0) }
    }

    /// Files in the folder changed (the project's own if `sources`), perhaps by another copy of
    /// Leaf: show where things stand. A change made elsewhere goes up with the next sync.
    func folderChanged(sources: Bool) {
        guard let root, let link, !busy else { return }           // a sync reads the state itself
        let state = SyncState.load(root, link: link), changed = state != saved
        if changed { saved = state }
        if changed || sources { refreshState() }
    }

    /// Sync by itself in `seconds`, or as soon after as Overleaf's limits on requests allow.
    private func scheduleSync(after seconds: Double) {
        debounce?.cancel()
        let wait = max(seconds, max(lastStart.addingTimeInterval(backend?.pace.interval ?? 0), slowUntil).timeIntervalSinceNow, 0)
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            // Its own task, not this one: a later save cancels the wait, never a sync under way
            // (cancelling it mid-download used to drop pulls while you typed).
            Task { await self?.sync() }
        }
    }

    /// After a failure, retry once later with exponential backoff; not when signed out.
    private func retryLater(_ error: Error) {
        switch error {
        case SyncError.authExpired: return
        case SyncError.changedMeanwhile: scheduleSync(after: 0)        // nothing is wrong: someone is writing there
        default:
            backoff += 1
            var wait = min(30 * pow(2, Double(backoff - 1)), 1800)
            if case SyncError.offline = error { wait = min(wait, 60) }      // costs Overleaf nothing
            if case SyncError.rateLimited = error { slowUntil = Date().addingTimeInterval(2 * wait) }  // saves wait too
            scheduleSync(after: wait)
        }
    }

    /// Overleaf can't be reached, which ended a sync. It is tried again by itself: macOS may not notice when it can be.
    private func showOffline(_ root: URL) async {
        isReached = false
        retryLater(SyncError.offline)
        state = .offline(await Self.pendingCount(root, saved, live.held))
    }

    /// Show the failure that ended a sync.
    private func show(_ error: Error) {
        let shown = Self.trouble(error)
        trouble = shown
        state = shown
    }

    private static func trouble(_ error: Error) -> State {
        let why = error.localizedDescription
        switch error {
        case SyncError.authExpired: return .signedOut
        case SyncError.uneditable: return .choice
        case SyncError.refused: return .error(why)
        default: return .error(why + (why.hasSuffix(".") ? "" : ".") + " Your edits are saved here, and Leaf will try again.")
        }
    }

    // MARK: Sync

    func sync() async {
        guard let root, backend != nil else { refreshState(); return }
        guard !busy else { again = true; return }
        busy = true
        defer {
            busy = false
            if case .syncing = state { refreshState() }     // finished in step: show idle / pending
            if again { again = false; scheduleSync(after: 0) }
        }
        let started = Date(), epoch = self.epoch
        guard isOnline else { log(root, "skipped: macOS reports no network"); refreshState(); return }
        // Another copy of Leaf is syncing this folder: take a turn after it.
        guard let turn = FileLock("sync", root: root) else { scheduleSync(after: 3); return }
        defer { turn.release() }
        let liveFiles = LiveFiles.held(root).union(live.held)   // one can go live only between syncs
        lastStart = started
        willSync?()
        debounce?.cancel()                                     // what it waited to send goes now
        waitingSince = nil
        connect(root)                                          // another copy may have changed either
        guard let backend, let link else { refreshState(); return }
        if SyncState.adopt(link, root: root) {
            log(root, "linked to a different online copy: starting afresh (nothing is deleted on a first sync)")
        }
        if isReached { state = .syncing }                      // else it says Offline until Overleaf answers
        notes = toldBefore
        toldBefore = []
        trouble = nil

        let fm = FileManager.default
        let remoteDir = fm.scratchFolder("sync")
        defer { try? fm.removeItem(at: remoteDir) }
        do {
            let missing = try await backend.downloadSnapshot(into: remoteDir, here: LocalCopy(root: root, outputs: BuildOutputs.paths(root)))
            if let first = missing.first { log(root, "fetched \(missing.count) file(s) not the same here, \(first) first") }
            guard epoch == self.epoch else { return }
            if !isReached { isReached = true; state = .syncing }
        } catch SyncError.offline {
            log(root, "offline: could not reach Overleaf")
            guard epoch == self.epoch else { return }
            await showOffline(root); return
        } catch {
            log(root, "download failed: \(error.localizedDescription)")
            guard epoch == self.epoch else { return }
            isReached = true                                       // it answered, but not with the project
            show(error); retryLater(error); return
        }

        // Files moved here move there first, so that what is compared is in the same places. A move
        // cut off after it was done finds the file at its new place already.
        while let move = SyncState.load(root, link: link).moves.first {
            let there = fm.holds(move.from, in: remoteDir), verb = move.isRename ? "rename" : "move"
            do {
                let due = there && !move.isTaken(in: remoteDir)
                if due { try await backend.move(move); try fm.move(move, in: remoteDir) }
                guard epoch == self.epoch else { return }
                guard update(root, link, { if $0.moves.first == move { $0.finishMove(due || !there, root: root) } }) else { return }
                log(root, due ? "\(verb)d \(move.from) to \(move.to)" : "no \(verb) of \(move.from) needed on Overleaf")
            } catch SyncError.refused(let why) {           // the comparison then brings the file back to where it is there
                guard epoch == self.epoch, update(root, link, { if $0.moves.first == move { $0.finishMove(true, root: root) } }) else { return }
                log(root, "could not \(verb) \(move.from): \(why)")
                notes.append("“\(move.from)” couldn't be \(verb)d on Overleaf: \(why)")
            } catch {
                guard epoch == self.epoch else { return }
                log(root, "could not \(verb) \(move.from): \(error.localizedDescription)")
                if case SyncError.offline = error { await showOffline(root); return }
                show(error); retryLater(error); return
            }
        }

        // To most Macs `a.tex` and `A.tex` are one file, so one that took the other name there takes it here first.
        let respelled = await Task.detached(priority: .utility) {
            [FileMove](respelling: Snapshot.listFiles(root), as: Snapshot.listFiles(remoteDir))
        }.value
        guard epoch == self.epoch else { return }
        var pulls = 0
        update(root, link) { s in
            guard s.moves.isEmpty else { return }
            // One that is edited live, or waits for your choice, stays until it doesn't.
            let isBusy = Snapshot.listFiles(root).contains { p in
                respelled.moved(p) != p && (liveFiles.contains(LiveFiles.lock(p)) || s.conflicts.contains { $0.path == p })
            }
            for move in respelled where !isBusy {
                guard root.appendingPathComponent(move.to).isFolderOnDisk != nil, !move.isTaken(in: root),
                      (try? fm.move(move, in: root)) != nil else { break }
                s.follow(move, root: root)
                [move].record(root)
                pulls += 1
                log(root, "renamed \(move.from) to \(move.to), as on Overleaf")
            }
        }

        let outputs = BuildOutputs.paths(root)
        let R = await Self.manifest(remoteDir)
        let L = await Self.manifest(root)
        guard epoch == self.epoch else { return }
        // Taken at its word, a copy with nothing in it would send every file here to the Trash.
        guard !R.isEmpty || saved.deletions.isSuperset(of: saved.base.keys) else {
            let error = SyncError.remote("Overleaf sent this project without any files, so Leaf left yours as they are.")
            log(root, error.localizedDescription)
            show(error); retryLater(error); return
        }
        let backfill = SyncState.makeCopiesFolder(root)
        var uploads: [String] = [], deletions: [String] = [], sent = 0, found = 0, isLeft = false
        var outputWait: TimeInterval?          // build output held back by `SyncPace.outputInterval`

        // All that needs no network, in one step: agreements, pulls and conflicts.
        let unsent = live.unsent
        let compared = update(root, link) { s in
            guard s.moves.isEmpty else { again = true; return }      // moved since: the next sync compares
            func theirs(_ p: String) -> Data? { R[p] == nil ? nil : try? Data(contentsOf: remoteDir.appendingPathComponent(p)) }
            for (p, hash) in s.sending where R[p] == hash { s.agree(on: theirs(p), at: p, root: root) }   // it did arrive
            s.sending = [:]
            /// The file here as it is now, with Overleaf's changes too; nil if both changed the same lines.
            func merged(_ p: String) -> Data? {
                Self.merge(mine: try? Data(contentsOf: root.appendingPathComponent(p)), base: s.copy(of: p, root: root), theirs: theirs(p),
                           fit: unsent.contains(p))
            }
            // Paths waiting for your choice stay exactly as they are until you make it.
            let held = Set(s.conflicts.map(\.path))
            // A deleted file that is here again (Undo, or a new one of its name) is to stay.
            s.deletions = s.deletions.filter { root.appendingPathComponent($0).isFolderOnDisk == nil }
            var gone: [String: [String]] = [:], came: [String: [String]] = [:]      // on Overleaf, by hash
            func isHeld(_ p: String) -> Bool { held.contains(p) || !liveFiles.isEmpty && liveFiles.contains(LiveFiles.lock(p)) }
            for p in Set(L.keys).union(R.keys).union(s.base.keys).union(s.deletions).sorted() where !isHeld(p) {
                let b = s.base[p], l = L[p], r = R[p], deleted = l == nil && s.deletions.contains(p)
                // What is online of build output never matters, and may not have come with the download.
                if deleted, outputs.contains(p) || (r == b && r != nil) { deletions.append(p); continue }
                if l == r {
                    if b != r || backfill { s.agree(on: theirs(p), at: p, root: root) }
                    if l == nil { s.deletions.remove(p) }      // gone on both sides
                    continue
                }
                let output = outputs.contains(p)
                // Not built yet, or removed here; or typeset on another computer since: Overleaf's copy stays.
                // (That one doesn't come with the download, so `r` is nil then: see `LocalCopy.outputs`.)
                if output && (l == nil || l == b) { continue }

                // Missing here isn't deleted: such a file, if Overleaf still has it (l ≠ r, so r is there),
                // comes back from it, as if only Overleaf had changed.
                if !output && !deleted && (l == b || l == nil) {
                    let local = root.appendingPathComponent(p)
                    // Only if the file still holds what this sync read: it may have been saved since (typing
                    // while the sync ran). Then it is left alone, and the next sync sees both changes.
                    // One that is there but can't be read (it is still in iCloud, say) is not a deleted one.
                    guard Self.hashOfFile(local) == l, l != nil || local.isFolderOnDisk == nil else {
                        log(root, "left \(p) for the next sync: it changed here while this one ran, or can't be read")
                        isLeft = true; continue
                    }
                    do {
                        if r == nil { try fm.discard(local); fm.removeEmptyFolders(from: local.deletingLastPathComponent(), below: root) }
                        else { try Data(contentsOf: remoteDir.appendingPathComponent(p)).write(creatingFolderTo: local) }
                    } catch {                             // the base stays, so the next sync tries again
                        log(root, "could not write \(p): \(error.localizedDescription)")
                        notes.append(error.localizedDescription); continue
                    }
                    s.agree(on: theirs(p), at: p, root: root)
                    pulls += 1
                    if l == nil && b != nil {
                        log(root, "restored \(p) from Overleaf: it was missing here")
                        notes.append("“\(p)” was missing here and came back from Overleaf. To delete it there too, delete it in Leaf's sidebar.")
                    } else if let l, r == nil {
                        gone[l, default: []].append(p)
                        log(root, "moved \(p) to the Trash: it is gone on Overleaf")
                    } else {
                        if l == nil, let r { came[r, default: []].append(p) }
                        log(root, "pulled \(p)")
                    }
                } else if output || r == b {              // only local changed, or Leaf's own output
                    let wait = output ? lastOutputUpload.addingTimeInterval(backend.pace.outputInterval).timeIntervalSinceNow : 0
                    if wait > 0 { outputWait = wait; log(root, String(format: "\(p) goes up in %.0f s", wait)) }
                    else { uploads.append(p) }
                } else if let both = merged(p) {          // both changed, on different lines: keep all of it
                    do { try both.write(creatingFolderTo: root.appendingPathComponent(p)) } catch {
                        log(root, "could not write \(p): \(error.localizedDescription)")
                        notes.append(error.localizedDescription); continue
                    }
                    s.agree(on: theirs(p), at: p, root: root)
                    if both != theirs(p) { uploads.append(p) }
                    pulls += 1
                    log(root, "merged \(p): changed here and on Overleaf, on different lines")
                } else {                                  // both changed the same lines: ask, touch nothing
                    s.conflicts.append(SyncConflict(path: p, base: s.copy(of: p, root: root), theirs: theirs(p)))
                    s.deletions.remove(p)                 // your answer decides
                    found += 1
                    log(root, "conflict on \(p): changed here and on Overleaf; waiting for your choice")
                }
            }
            // The one file gone and the one that came with the same contents: it was renamed or moved there,
            // so whoever has it open goes on in it under its new name.
            let renamed = gone.compactMap { hash, old -> FileMove? in
                guard old.count == 1, let new = came[hash], new.count == 1 else { return nil }
                return FileMove(from: old[0], to: new[0])
            }
            if !renamed.isEmpty { renamed.record(root) }
        }
        if pulls > 0 { onRemoteChange?() }
        if found > 0 { onConflict?() }
        guard compared else { return }                         // linked elsewhere meanwhile

        uneditable.removeAll { !uploads.contains($0) }
        var asked: [String] = []
        uploads.sort { !outputs.contains($0) && outputs.contains($1) }       // your text never waits for a PDF
        var stop: SyncError?, failure: Error?, shown = pulls
        if !deletions.isEmpty {
            do {
                let files = try deletions.map { p in
                    try (path: p, seen: outputs.contains(p) ? Seen.anything : .exactly(Data(contentsOf: remoteDir.appendingPathComponent(p))))
                }
                // The folders that went with them.
                let folders = Set(deletions.flatMap { p in
                    sequence(first: (p as NSString).deletingLastPathComponent) { ($0 as NSString).deletingLastPathComponent }.prefix { !$0.isEmpty }
                }).filter { root.appendingPathComponent($0).isFolderOnDisk == nil }.sorted()
                let gone = try await backend.delete(files, folders: folders)
                guard epoch == self.epoch else { return }
                update(root, link) { s in for p in gone { s.agree(on: nil, at: p, root: root); s.deletions.remove(p) } }
                for p in deletions { log(root, gone.contains(p) ? "deleted \(p) on Overleaf" : "did not delete \(p): it changed on Overleaf while this sync ran") }
                if gone.count < deletions.count { failure = SyncError.changedMeanwhile }     // the next sync asks
            } catch SyncError.offline {
                guard epoch == self.epoch else { return }
                await showOffline(root); return
            } catch {                                          // what did go is found gone by the next sync
                guard epoch == self.epoch else { return }
                log(root, "could not delete on Overleaf: \(error.localizedDescription)")
                notes.append("Couldn't delete on Overleaf: \(error.localizedDescription)")
                failure = error
                switch error {
                case SyncError.rateLimited, SyncError.authExpired: stop = error as? SyncError
                case SyncError.refused: update(root, link) { $0.deletions.subtract(deletions) }     // so they come back
                default: break
                }
            }
        }
        var batches = backend.pace.together ? [uploads] : uploads.map { [$0] }
        while stop == nil, !batches.isEmpty {
            guard epoch == self.epoch else { return }
            let batch = batches.removeFirst().filter { root.appendingPathComponent($0).isFolderOnDisk == false }   // the others were taken away meanwhile
            if batch.isEmpty { continue }
            let names = batch.joined(separator: ", ")
            do {
                // The files as they are now, which may be newer than when this sync read them.
                // What Overleaf then holds is exactly this, so that is what both sides share.
                var data: [String: Data] = [:], read: [String: Data] = [:]
                for p in batch {
                    data[p] = try Data(contentsOf: root.appendingPathComponent(p))
                    if R[p] != nil, !outputs.contains(p) { read[p] = try Data(contentsOf: remoteDir.appendingPathComponent(p)) }
                }
                guard update(root, link, { for (p, d) in data { $0.sending[p] = Snapshot.hash(d) } }) else { return }
                let files = batch.map { Upload(path: $0, data: data[$0]!, seen: outputs.contains($0) ? .anything : .exactly(read[$0]), asFile: asFiles.contains($0)) }
                try await backend.upload(files) { p, now in
                    // Someone wrote there since this sync read it: send their edits and the file here as it is now.
                    guard epoch == self.epoch else { throw SyncError.changedMeanwhile }
                    var both: Data?
                    update(root, link) { s in
                        let local = root.appendingPathComponent(p)
                        guard let merged = Self.merge(mine: try? Data(contentsOf: local), base: read[p], theirs: now, fit: self.live.unsent.contains(p)),
                              (try? merged.write(creatingFolderTo: local)) != nil else { return }
                        s.agree(on: now, at: p, root: root)
                        s.sending[p] = Snapshot.hash(merged)
                        both = merged
                    }
                    guard let both else { throw SyncError.changedMeanwhile }
                    log(root, "merged \(p) just before sending: it had changed on Overleaf")
                    data[p] = both
                    read[p] = now
                    pulls += 1
                    return both
                }
                update(root, link) { for (p, d) in data { $0.agree(on: d, at: p, root: root) } }
                if !outputs.isDisjoint(with: batch) { lastOutputUpload = Date() }
                log(root, "uploaded \(names)"); sent += batch.count
                asFiles.subtract(batch)
                uneditable.removeAll(where: batch.contains)
            } catch SyncError.changedMeanwhile {
                log(root, "held back \(names): it changed on Overleaf while this sync ran")
                failure = SyncError.changedMeanwhile           // the next sync has both changes in view
            } catch SyncError.offline {
                guard epoch == self.epoch else { return }
                await showOffline(root); return
            } catch SyncError.refused where batch.count > 1 {   // find out which of them it is, and send the others
                batches = [Array(batch[..<(batch.count / 2)]), Array(batch[(batch.count / 2)...])] + batches
            } catch {                                          // its base stays, so it is sent again
                log(root, "upload of \(names) failed: \(error.localizedDescription)")
                failure = error
                if case SyncError.uneditable(let path) = error, !uneditable.contains(path) { uneditable.append(path); asked.append(path) }
                if trouble == nil || trouble == .choice { trouble = Self.trouble(error) } else { notes.append(error.localizedDescription) }
                switch error {                                 // stop uploading at once
                case SyncError.rateLimited, SyncError.authExpired: stop = error as? SyncError
                default: break
                }
            }
            if pulls > shown { shown = pulls; onRemoteChange?() }
        }

        guard epoch == self.epoch else { return }
        if !asked.isEmpty { onUneditable?(asked) }
        lastSynced = Date()
        if failure == nil, !isLeft { backoff = 0 }
        log(root, String(format: "sync done in %.1f s: %d sources on Overleaf, %d differ from here; pulled %d, uploaded %d, %d new conflict(s)",
                         Date().timeIntervalSince(started), Set(R.keys).subtracting(outputs).count,
                         Set(L.keys).union(R.keys).subtracting(outputs).filter { L[$0] != R[$0] }.count, pulls, sent, found))
        if let failure { retryLater(failure) } else if isLeft { retryLater(SyncError.remote("Left for the next sync")) } else if let outputWait, waitingSince == nil { scheduleSync(after: outputWait) }
        if let stop { show(stop) }
        else if !conflicts.isEmpty { state = .conflict(conflicts.map(\.path)) }      // else shown as the sync ends
        if failure == nil {                                    // now the open file may be the same on both sides
            live.synced(allBut: liveFiles)
            live.connect(root, link, backend)
            Task { live.start() }                              // once this sync has let go of the folder
        }
    }

    /// `mine` with the changes from `base` to `theirs` too; nil if one isn't text, or both changed the same lines,
    /// unless they are to be fitted together (`LiveSession.unsent`).
    nonisolated private static func merge(mine: Data?, base: Data?, theirs: Data?, fit: Bool) -> Data? {
        let texts = [mine, base, theirs].compactMap { $0.flatMap { String(data: $0, encoding: .utf8) } }
        guard texts.count == 3 else { return nil }
        let (mine, base, theirs) = (texts[0], texts[1], texts[2])
        return (Merge3.merge(mine: mine, base: base, theirs: theirs) ?? (fit ? Merge3.fit(mine: mine, base: base, theirs: theirs) : nil)).map { Data($0.utf8) }
    }

    /// `SyncState.update`, keeping what it leaves as the state shown (unless the window has moved on).
    /// Whether it was done: not if the folder has been linked elsewhere meanwhile.
    @discardableResult
    private func update(_ root: URL, _ link: String, _ change: (inout SyncState) -> Void) -> Bool {
        guard let new = SyncState.update(root, link: link, change) else { return false }
        if root == self.root, link == self.link { saved = new }
        return true
    }

    /// Whether the online copy holds the file `path`, or files in the folder `path`, as far as is known here.
    func isOnline(_ path: String) -> Bool {
        guard let root, let link else { return false }
        return !SyncState.load(root, link: link).online(path).isEmpty
    }

    /// Delete files or folders of the project: here they go to the Trash now, and online they go with the
    /// next sync, which `noteSaved` starts. Answers with where each is in the Trash.
    func delete(_ paths: [String], in root: URL) throws -> [(path: String, trashed: URL)] {
        var trashed: [(path: String, trashed: URL)] = [], failure: Error?
        func go(_ s: inout SyncState) {
            for p in paths where failure == nil {
                do {
                    if let place = try FileManager.default.discard(root.appendingPathComponent(p)) { trashed.append((p, place)) }
                    s.deletions.formUnion(s.online(p))
                } catch { failure = error }
            }
        }
        change(root, go)
        if let failure { throw failure }
        return trashed
    }

    /// Undo a `delete`: out of the Trash again. What has gone online meanwhile goes up as new.
    func putBack(_ trashed: [(path: String, trashed: URL)], in root: URL) throws {
        var failure: Error?
        func go(_ s: inout SyncState) {
            for (path, place) in trashed where failure == nil {
                let url = root.appendingPathComponent(path)
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: place, to: url)
                    s.keep(path)
                } catch { failure = error }
            }
        }
        change(root, go)
        if let failure { throw failure }
    }

    /// Move or rename files or folders of the project, here now and online with the next sync, which `noteSaved` starts.
    func move(_ moves: [FileMove], in root: URL) throws {
        var failure: Error?, claims: [String] = []
        let outputs = BuildOutputs.paths(root)
        func go(_ s: inout SyncState) {
            for m in moves where failure == nil {
                do {
                    let online = !s.online(m.from).isEmpty
                    try FileManager.default.move(m, in: root)
                    [m].record(root)
                    // Build output taken elsewhere is a file of your own from then on, and goes up as a new one;
                    // what is in a folder stays output.
                    if online, !outputs.contains(m.from) { s.moves.append(m) }
                    claims += outputs.filter { $0 != m.from }.compactMap(m.moved)
                } catch { failure = error }
            }
        }
        change(root, go)
        for path in claims { BuildOutputs.claim(path, root: root) }
        if let failure { throw failure }
    }

    /// Change files of the project and what the next sync is to do about it, if the project is linked.
    private func change(_ root: URL, _ go: (inout SyncState) -> Void) {
        if let link, root == self.root, let new = SyncState.update(root, link: link, go) { saved = new }
        else { LeafFolder.exclusively(root) { var none = SyncState(); go(&none) } }
    }

    /// The text at `path` no longer has such characters. Should they come back, by Undo say, you are asked again.
    func madeEditable(_ path: String) { uneditable.removeAll { $0 == path } }

    /// Send the text at `path` as a file, which keeps its characters, in place of Overleaf's document.
    func sendAsFile(_ path: String) {
        asFiles.insert(path)
        Task { await sync() }
    }

    // MARK: Conflicts

    /// Put `content` in the local file (nil deletes it, online too) and take Overleaf's side as the last
    /// common version, so the next sync uploads whatever you kept that differs from Overleaf's.
    /// If Overleaf changed the file again meanwhile, that sync raises a fresh conflict.
    /// False, with nothing done, if things aren't as you saw them when choosing: another copy of
    /// Leaf resolved the conflict, or the file no longer holds `mine`.
    func resolve(_ c: SyncConflict, with content: Data?, over mine: Data?) -> Bool {
        guard let root, let link else { return false }
        let url = root.appendingPathComponent(c.path)
        var done = false
        update(root, link) { s in
            guard s.conflicts.contains(c), (try? Data(contentsOf: url)) == mine else { return }
            if content != mine {
                do { if let content { try content.write(creatingFolderTo: url) } else { try FileManager.default.discard(url) } }
                catch { return log(root, "could not write \(c.path): \(error.localizedDescription)") }
            }
            s.agree(on: c.theirs, at: c.path, root: root)
            if content == nil, c.theirs != nil { s.deletions.insert(c.path) } else { s.deletions.remove(c.path) }
            s.conflicts.removeAll { $0 == c }
            done = true
        }
        guard done else { return false }
        let kept = content == c.theirs ? "Overleaf's version" : content == nil ? "the deletion" : "your version or the merge"
        log(root, "resolved \(c.path): kept \(kept)")
        refreshState()
        scheduleSync(after: 2)
        return true
    }

    /// Hashing reads every file of the project, so it never runs on the main thread: it used to
    /// stall typing on each autosave (which refreshes the pending count) and each sync.
    nonisolated static func manifest(_ root: URL) async -> Snapshot.Manifest {
        await Task.detached(priority: .utility) { Snapshot.manifest(root) }.value
    }

    /// Files whose content differs from the last sync. Missing build output isn't waiting for anything.
    /// A move waiting counts as one. Files edited live aren't counted.
    nonisolated static func pendingCount(_ root: URL, _ state: SyncState, _ held: Set<String>) async -> Int {
        let L = await manifest(root), outputs = BuildOutputs.paths(root)
        let base = Dictionary(state.base.map { (state.moves.moved($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        let differ = Set(L.keys).union(base.keys).filter { L[$0] != base[$0] && (L[$0] != nil || !outputs.contains($0)) }
        let live = differ.isEmpty ? [] : LiveFiles.held(root).union(held)
        return state.moves.count + differ.filter { live.isEmpty || !live.contains(LiveFiles.lock($0)) }.count
    }

    private var refreshGeneration = 0

    private func refreshState() {
        guard let root, backend != nil else { state = link == nil ? .notConfigured : .signedOut; return }
        if busy { return }                                  // the running sync sets the state
        if !conflicts.isEmpty { state = .conflict(conflicts.map(\.path)); return }
        refreshGeneration += 1
        let generation = refreshGeneration, saved = self.saved, held = live.held
        Task { [weak self] in
            let n = await Self.pendingCount(root, saved, held)
            guard let self, generation == self.refreshGeneration else { return }   // a newer refresh won
            if !self.conflicts.isEmpty { return }
            if self.busy { return }
            if !self.isOnline || !self.isReached { self.state = .offline(n) }
            else { self.state = n == 0 ? .idle : self.trouble ?? .pending(n) }
        }
    }

    /// Record a sync-related event from outside the engine (shown in Sync notes and the log).
    func note(_ line: String) {
        if let root { log(root, line) }
        notes.append(line)
        toldBefore.append(line)
    }

    /// One line per sync event in .leaf/sync.log (never credentials), so failures can be diagnosed.
    /// Each line is appended; past 200 kB the log keeps its last 100 kB of whole lines.
    private func log(_ root: URL, _ line: String) {
        let url = LeafFolder.url(root, "sync.log")
        let entry = Data("\(Date().ISO8601Format()) \(line)\n".utf8)
        guard let file = try? FileHandle(forWritingTo: url) else { try? entry.write(creatingFolderTo: url); return }   // the first line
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

    private static func hashOfFile(_ url: URL) -> String? { (try? Data(contentsOf: url)).map(Snapshot.hash) }
}

/// Per-project settings in `.leaf/config.json`. The Overleaf session cookie is kept apart, in `OverleafSession`.
struct ProjectConfig: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case none, overleaf, folder }
    var kind: Kind = .none
    var overleafProjectId: String?
    /// By Overleaf's Git integration, not as its web editor does. The online copy is the same, so its `link` is too.
    var usesGit: Bool?
    var rootFolderId: String?
    var mirrorFolder: String?
    var engine: String = TeXEngine.pdflatex.rawValue
    var mainFile: String?

    static func load(root: URL) -> ProjectConfig { LeafFolder.load(Self.self, "config.json", root: root) ?? ProjectConfig() }

    /// Change the settings on disk as they are now: another copy of Leaf may have changed others.
    @discardableResult
    static func update(root: URL, _ change: (inout ProjectConfig) -> Void) -> ProjectConfig {
        LeafFolder.exclusively(root) {
            var config = load(root: root)
            change(&config)
            LeafFolder.save(config, "config.json", root: root, readable: true)
            return config
        }
    }

    /// The folder a `.folder` project mirrors to, if one is set. For tests only: these settings come
    /// with the project, and a folder someone sends you must not get to name others on your Mac.
    private var mirrorURL: URL? {
        guard Projects.scripted, let f = mirrorFolder, !f.isEmpty else { return nil }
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

    func makeBackend(root: URL) -> SyncBackend? {
        switch kind {
        case .none: return nil
        case .folder:
            guard let url = mirrorURL else { return nil }
            return FolderBackend(remoteRoot: url)
        case .overleaf:
            guard let id = overleafProjectId, !id.isEmpty else { return nil }
            if usesGit == true {
                // `-LeafGitHost <url>`: a stand-in, in scripted runs only.
                let host = Projects.scripted ? UserDefaults.standard.string(forKey: "LeafGitHost").flatMap(URL.init(string:)) : nil
                return OverleafGitToken.load().flatMap { OverleafGitBackend(projectId: id, token: $0, root: root, host: host ?? OverleafGitBackend.host) }
            }
            guard let cookie = OverleafSession.load() else { return nil }
            var overleaf = OverleafWebBackend(projectId: id, sessionCookie: cookie, rootFolderId: rootFolderId)
            // `-LeafOverleafHost <url>`: a stand-in for Overleaf, in scripted runs only.
            if Projects.scripted, let host = UserDefaults.standard.string(forKey: "LeafOverleafHost").flatMap(URL.init(string:)) { overleaf.host = host }
            return overleaf
        }
    }

    /// Accepts "https://www.overleaf.com/project/<id>", "https://git.overleaf.com/<id>" (also with
    /// "git clone" before it, as Overleaf shows it) or a bare id.
    static func projectId(from s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for start in ["/project/", "git.\(OverleafSession.domain)/"] {
            if let r = t.range(of: start) { return String(t[r.upperBound...].prefix { $0.isLetter || $0.isNumber }) }
        }
        return t
    }
}

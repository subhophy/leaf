import Foundation

/// The window's side of live editing: the open file and its editor (see `ProjectStore`).
@MainActor
protocol LiveHost: AnyObject {
    /// The file whose text the editor shows, by its path in the project; nil while there is none, or it is about to change.
    var livePath: String? { get }
    var liveText: String { get }
    /// Characters are being composed (an accent, an input method): the text can't change under them.
    var isComposing: Bool { get }
    /// Whether the file on disk holds what the editor shows.
    var isSaved: Bool { get }
    /// Make a coauthor's change in the editor.
    func take(_ op: TextOp)
    /// Make a change of yours that takes back tracked ones.
    func takeBack(_ op: TextOp)
    func saveLive()
    /// The coauthors' carets in the open file.
    func show(_ carets: [Coauthor])
    /// The comments and tracked changes in it.
    func showReviews(_ reviews: [Reviewing.Item])
    /// Where the caret here is, from 0.
    var liveCaret: (row: Int, column: Int)? { get }
}

/// Someone else with the project open, and where their caret is.
struct Coauthor: Equatable {
    let id: String                     // the connection's, so a person with two windows counts twice
    let name: String
    /// Tells one person's colour from another's.
    let person: String
    var doc: String?
    /// As told: in the text as Overleaf had it then.
    var row = 0, column = 0
    /// The same place in the editor's text at that time.
    var at = 0
}

/// Which files are edited live, by any copy of Leaf: each such file has a lock in `.leaf/`, and as long as
/// it is held no sync touches the file. Live editing starts only between two syncs (it takes their lock too).
enum LiveFiles {
    static func lock(_ path: String) -> String { "live-" + Snapshot.hash(Data(path.utf8)).prefix(16) }

    /// The names of the locks held.
    static func held(_ root: URL) -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: LeafFolder.url(root, "").path)) ?? []
        return Set(files.filter { $0.hasPrefix("live-") && $0.hasSuffix(".lock") }.map { String($0.dropLast(5)) }
            .filter { FileLock($0, root: root) == nil })
    }
}

/// Live editing of the open file with whoever has it open on Overleaf, over one connection per project
/// that stays for as long as the project is open. What it hears about the project's other files makes a sync
/// due. A file goes live once it is the same here and there but for edits that merge; from then on it is
/// `LiveText`'s, and `SyncEngine` leaves it alone. `.leaf/base` follows with every save, holding the server's
/// text as far as the saved file has it, so that whatever ends the live editing (another file opened, the
/// network gone, a crash) the next sync finds the edits not sent yet, and only those.
@MainActor
final class LiveSession: ObservableObject {
    enum State: Equatable {
        case off
        case connecting              // or lost, and trying again
        case listening               // connected; the open file goes by sync
        case live(settled: Bool)     // the open file is edited live; `settled`: Overleaf has all of it
    }

    @Published private(set) var state = State.off
    /// Everyone else who has the project open.
    @Published private(set) var coauthors: [Coauthor] = []

    let reviewing = Reviewing()
    weak var host: LiveHost?
    /// Something changed on Overleaf that a sync should fetch, or here that one should send.
    var needsSync: (() -> Void)?
    /// Whether a sync is under way here. The sync's lock tells too, but not in a folder that can't be locked.
    var isSyncing: (() -> Bool)?
    /// The base of the open file is newer.
    var rebased: (() -> Void)?
    /// Overleaf answered, or could not be reached.
    var reached: ((Bool) -> Void)?
    var log: ((String) -> Void)?

    /// Whether live editing is on (Sync Settings); otherwise files go by sync alone.
    static let setting = "LeafLiveEditing"
    static var isOn: Bool { UserDefaults.standard.object(forKey: setting) as? Bool ?? true }

    /// How long typing is gathered before it is sent, when nothing is on its way.
    private static let gather = 0.15

    private struct Link: Equatable { let root: URL, link: String, project: String, cookie: String }
    private var link: Link?
    private var backend: OverleafWebBackend?
    private var connecting: Task<Void, Never>?
    private var channel: OverleafChannel?
    private var joined: OverleafChannel.Joined?
    private var files = RemoteFiles()

    private final class Open {
        let path: String
        let hold: FileLock
        var text: LiveDocument
        /// The connection it was joined on: on a new one, nothing is sent before it is joined again (`resume`).
        weak var channel: OverleafChannel?
        /// It is being caught up after a lost connection: nothing is sent.
        var resuming = false
        /// How often in a row the server gave up on the document with a change from here on its way.
        var refused = 0
        init(_ path: String, _ hold: FileLock, _ text: LiveDocument, on channel: OverleafChannel) {
            self.path = path
            self.hold = hold
            self.text = text
            self.channel = channel
        }
    }
    private var open: Open?
    /// Whose edits Overleaf tracks here, if anyone's.
    private var tracker: Tracker?
    private var starting = false
    /// Pieces of the text about to get a comment, by its id.
    private var kept: [String: NSRange] = [:]
    /// What the server said of the document being joined, until its text is here; or while the editor composes.
    private var pending: (doc: String, updates: [[String: Any]])?
    private var flushing: Task<Void, Never>?, settling: Task<Void, Never>?, trying: Task<Void, Never>?, pointing: Task<Void, Never>?
    /// The caret as last told to the others.
    private var told: (doc: String, row: Int, column: Int)?
    /// The locks held here. In a folder that can't be locked, only this tells.
    private(set) var held: Set<String> = []
    /// Files left with edits not sent. Whatever sends them fits them in as live editing would have, without asking.
    private(set) var unsent: Set<String> = []
    /// Files left with a change on its way: told once it is made.
    private var leaving: [String: (_ made: Bool) -> Void] = [:]

    // MARK: Connection

    /// Stay connected to the project at `root`; nil: to none. The same one again changes nothing.
    func connect(_ root: URL?, _ link: String?, _ backend: SyncBackend?) {
        var new: Link?
        let web = backend as? OverleafWebBackend
        if let root, let link, let web, Self.isOn {
            new = Link(root: root, link: link, project: web.projectId, cookie: web.sessionCookie)
        }
        if new == self.link, new == nil || connecting != nil { return }
        disconnect()
        guard let new, let web else { return }
        self.link = new
        self.backend = web
        reviewing.live = self
        state = .connecting
        connecting = Task { [weak self] in await self?.stayConnected(web) }
    }

    /// Answers with the connection given up, which says goodbye on its own (`OverleafChannel.close`).
    @discardableResult
    func disconnect() -> OverleafChannel? {
        let last = channel
        leave()
        unsent = []
        connecting?.cancel()
        connecting = nil
        dropped()
        link = nil
        backend = nil
        state = .off
        reviewing.forget()
        return last
    }

    private func stayConnected(_ web: OverleafWebBackend) async {
        var failures = 0, unjoined = 0
        while !Task.isCancelled {
            let began = Date()
            let (events, heard) = AsyncStream.makeStream(of: OverleafChannel.Event.self)
            let channel = OverleafChannel(web) { heard.yield($0) }
            var why: Error
            do {
                let joined = try await channel.join()
                guard !Task.isCancelled else { await channel.close(); return }
                self.channel = channel
                self.joined = joined
                unjoined = 0
                reached?(true)
                files = joined.files
                state = .listening
                Task { let _ = await channel.untilEnded(); heard.finish() }
                Task { await self.meet(channel) }
                Task { await reviewing.connected(channel, joined, web) }
                Task { try? await follow(channel) }
                if failures > 0 { needsSync?() }           // others may have changed files meanwhile
                if open != nil { Task { await self.resume() } } else { start() }
                for await event in events { hear(event) }
                guard !Task.isCancelled else { await channel.close(); return }
                why = await channel.untilEnded()
            } catch { why = error; unjoined += 1 }
            await channel.close()
            guard !Task.isCancelled else { return }
            dropped()
            state = .connecting
            log?("live: \(why.localizedDescription)")
            if case SyncError.authExpired = why { stop(); connecting = nil; state = .off; return }     // a sync that gets through starts anew
            if unjoined > 0, case SyncError.offline = why { reached?(false) }        // one that got lost may be back at once
            if Date().timeIntervalSince(began) > 10 { failures = 0 }
            failures += 1
            // Out of reach, Leaf waits with the file held; but if only this connection can't be made, sync takes over.
            if unjoined > 3 { if case SyncError.offline = why {} else { stop() } }
            // One that was there and got lost is soon tried again; one that can't be made, ever later.
            let wait = if case SyncError.rateLimited = why { 60.0 } else { min(unjoined == 0 ? 4 : 60, pow(2, Double(failures - 1))) }
            pause = Task { try? await Task.sleep(for: .seconds(wait)) }
            await pause?.value
        }
    }

    private var pause: Task<Void, Never>?

    /// The network is back, or the Mac awake: don't wait any longer to connect again, nor for a dead connection to say so.
    func hurry() {
        pause?.cancel()
        if let channel { Task { await channel.check() } }
    }

    private func dropped() {
        channel = nil
        joined = nil
        pending = nil
        reviewing.disconnected()
        told = nil
        coauthors = []
        for done in leaving.values { done(false) }
        leaving = [:]
        host?.show([])
    }

    // MARK: What the server says

    private func hear(_ event: OverleafChannel.Event) {
        let first = event.args.first
        switch event.name {
        case "otUpdateApplied":
            guard let update = first as? [String: Any], let doc = update["doc"] as? String else { return }
            if pending?.doc == doc { pending!.updates.append(update); return }
            if doc == open?.text.id { return made([update]) }
            let source = (update["meta"] as? [String: Any])?["source"] as? String
            if update["op"] == nil { leaving.removeValue(forKey: doc)?(true) }
            else if source.map(OverleafWebBackend.isOwn) != true { needsSync?() }
        case "otUpdateError":
            // It may be anyone's fault. If ours, sending it again would hang up on everyone again: sync sorts it out.
            guard let open, open.text.isSending else { return }
            open.refused += 1
            if open.refused > 1 { log?("live: Overleaf refuses the changes to \(open.path): \(first ?? "?")"); stop() }
        case "toggle-track-changes": if let channel { Task { try? await follow(channel) } }
        case "clientTracking.clientUpdated":
            guard let c = first as? [String: Any], let id = c["id"] as? String, !OverleafWebBackend.isOwn(id) else { return }
            place(Coauthor(id: id, name: c["name"] as? String ?? "", person: c["user_id"] as? String ?? id,
                           doc: c["doc_id"] as? String, row: c["row"] as? Int ?? 0, column: c["column"] as? Int ?? 0))
        case "clientTracking.clientDisconnected":
            coauthors.removeAll { $0.id == first as? String }
            showCarets()
        default:
            guard !reviewing.take(event), files.take(event) else { return }
            if let open, files.entry(at: open.path)?.id != open.text.id { stop() }          // gone there, or under another name
            needsSync?()
        }
    }

    /// Changes the server made to the open document, in order.
    private func made(_ updates: [[String: Any]], early: Int = 0) {
        guard let open else { return }
        if host?.isComposing == true {                       // wait, with all that comes after
            pending = (open.text.id, updates)
            Task {
                while host?.isComposing == true { try? await Task.sleep(for: .milliseconds(50)) }
                caughtUp(open, early: early)
            }
            return
        }
        for (i, u) in updates.enumerated() {
            guard let theirs = try? open.text.made(u, early: i < early) else {
                log?("live: out of step with \(open.path), reading it again")
                pending = (open.text.id, Array(updates[i...]))                    // nothing is taken before that is done
                Task { await resume() }
                return
            }
            for op in theirs where !op.isEmpty { took(op) }
            if u["op"] == nil { open.refused = 0 }
        }
        flush()
        showState()
        reviewing.look()
        // What someone's edit made of tracked changes can't always be known for sure here: read them again.
        if open.text.isUnsure, open.text.isSettled { Task { await resume() } }
    }

    /// Make a coauthor's change in the editor.
    private func took(_ op: TextOp) {
        kept = kept.mapValues { $0.moved(by: op) }
        host?.take(op)
    }

    /// Learn whether what is typed here is to be tracked.
    private func follow(_ channel: OverleafChannel) async throws {
        let now = try await channel.tracker()
        if channel === self.channel { tracker = now; reviewing.follow(now) }
    }

    /// Take what came in while `open` could not; the first `early` ones before its changes were read.
    private func caughtUp(_ open: Open, early: Int = 0) {
        let updates = pending?.updates ?? []
        pending = nil
        if open === self.open { made(updates, early: early) }
    }

    // MARK: Starting and ending

    /// The open file is another one, or its text was replaced as a whole.
    func fileChanged() {
        leave()
        start()
    }

    /// Edit the open file live, if it can be.
    func start() {
        trying?.cancel()
        guard open == nil, !starting, let channel, let joined, let link, ["owner", "readAndWrite", "review"].contains(joined.level),
              let path = host?.livePath, let doc = files.entry(at: path), doc.kind == .doc else { return }
        let id = doc.id
        starting = true
        Task {
            let again = await begin(path, id, link, channel)
            starting = false
            pending = nil
            if open == nil, host?.livePath != path { start() }                // another file since
            else if again { trying = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { start() } } }
        }
    }

    /// Answers whether to try again in a while.
    private func begin(_ path: String, _ id: String, _ link: Link, _ channel: OverleafChannel) async -> Bool {
        guard let turn = await FileLock.wait("sync", root: link.root) else { return false }
        defer { turn.release() }
        func isCurrent() -> Bool { self.channel === channel && host?.livePath == path && files.entry(at: path)?.id == id }
        guard isCurrent() else { return false }
        guard let hold = FileLock(LiveFiles.lock(path), root: link.root) else { return true }        // another copy of Leaf edits it live
        do {
            pending = (id, [])
            try await follow(channel)
            guard joined?.level != "review" || tracker != nil else { return false }     // a reviewer's edits are always tracked
            guard let doc = try await join(id, path, channel).doc, isCurrent(), let host else { return false }
            if host.isComposing || isSyncing?() == true { return true }
            host.saveLive()                                                       // which also takes in what others wrote on disk
            let known = SyncState.load(link.root, link: link.link)
            guard host.isSaved, known.moves.isEmpty, !known.conflicts.contains(where: { $0.path == path }),
                  let base = known.copy(of: path, root: link.root).flatMap({ String(data: $0, encoding: .utf8) }) else { return false }
            let mine = host.liveText
            // The same lines changed on both sides: a sync asks which to keep, unless they were being edited live.
            guard let both = Merge3.merge(mine: mine, base: base, theirs: doc.text)
                    ?? (unsent.contains(path) ? Merge3.fit(mine: mine, base: base, theirs: doc.text) : nil), !both.contains("\r") else { needsSync?(); return false }
            guard let edits = doc.edits(to: both) else { return false }           // the sync says what is wrong with it
            held.insert(LiveFiles.lock(path))
            unsent.remove(path)
            open = Open(path, hold, doc.live(edits: TextOp(edits, in: Array(doc.text.utf16)), tracker), on: channel)
            let old = Array(mine.utf16)
            host.take(TextOp(LineEdit.between(mine, both).map { $0.trimmed(in: old) }, in: old))
            log?("live: \(path)")
            rebase()
            reviewing.look()
            caughtUp(open!)
            showState()
            coauthors = coauthors.map(placed)                                     // who told before the text was here
            showCarets()
            tellCaret()
            return false
        } catch {
            if case SyncError.refused(let why) = error { log?("live: \(why)") }
            return false                                                          // the connection ended; the next one starts again
        }
    }

    private func join(_ id: String, _ path: String, _ channel: OverleafChannel, from version: Int? = nil) async throws
        -> (doc: OverleafDoc?, updates: [Any]) {
        let ack = try await channel.emit([("joinDoc", OverleafDoc.request(id, since: version))])[0]
        if let error = ack.first, !(error is NSNull) { throw SyncError.refused("Overleaf would not open \(path): \(error)") }
        return (OverleafDoc(id: id, ack: ack), ack.count > 3 ? ack[3] as? [Any] ?? [] : [])
    }

    /// The connection is new, or something was missed: catch up from where the open file was, and send again
    /// what may not have arrived. Overleaf remembers the last hundred changes, for an hour; from further back,
    /// catch up by comparing the texts.
    private func resume() async {
        guard let open, let channel, let joined, !open.resuming else { return }
        open.resuming = true
        if pending == nil { pending = (open.text.id, []) }
        do {
            let from = open.text.version, id = open.text.id, path = open.path
            var answer: (doc: OverleafDoc?, updates: [Any])
            try await follow(channel)
            let early = pending?.updates.count ?? 0
            do { answer = try await join(id, path, channel, from: from) }
            catch SyncError.refused { answer = try await join(id, path, channel) }
            while host?.isComposing == true { try await Task.sleep(for: .milliseconds(50)) }
            guard open === self.open, channel === self.channel else { open.resuming = false; return }
            guard let doc = answer.doc else { throw LiveTrouble.lost }
            for op in open.text.read(answer.updates, over: joined.publicId) where !op.isEmpty { took(op) }
            let known = open.text.version == doc.version && open.text.server == doc.text
            if known { open.text.adopt(doc) } else { took(try open.text.jumped(to: doc)) }
            open.text.accepted(reviewing.accepted)
            open.resuming = false
            open.channel = channel
            log?("live: \(path) again\(known ? "" : ", by comparison")")
            if let change = open.text.again(from: joined.publicId) { send(change) }
            caughtUp(open, early: early)
            showState()
            showCarets()
            tellCaret()
        } catch {
            open.resuming = false
            guard open === self.open, channel === self.channel else { return }
            switch error {
            case LiveTrouble.lost, SyncError.refused: break
            default: _ = await channel.close(); return                                  // the next connection resumes
            }
            log?("live: can't catch up with \(open.path), starting over")
            stop()
            start()
        }
    }

    /// Save the open file and stop editing it live.
    private func stop() {
        host?.saveLive()
        leave()
    }

    /// Stop editing the open file live. It has been saved, unless it couldn't be: sync has it from here.
    func leave() {
        flushing?.cancel()
        settling?.cancel()
        trying?.cancel()
        guard let open, let link else { return }
        rebase()
        self.open = nil
        pending = nil
        kept = [:]
        reviewing.look()
        host?.show([])
        if channel != nil { state = .listening }
        let settled = open.text.isSettled
        if !settled { unsent.insert(open.path) }
        if open.text.isSending, let channel, open.channel === channel, let sent = open.text.withSent {
            // A change is on its way: once it is there, it isn't waiting to be sent any more. Until then
            // the file stays held, or a sync could send it a second time.
            let isSaved = host?.isSaved == true
            let done = { (made: Bool) in
                if made, isSaved { Self.agree(on: sent, at: open.path, link) }
                self.release(open)
                self.needsSync?()
            }
            leaving[open.text.id] = done
            Task {
                try? await Task.sleep(for: .seconds(60))               // or until the connection ends
                if open.hold.isHeld { self.leaving.removeValue(forKey: open.text.id)?(false) }
            }
        } else {
            release(open)
            if !settled { needsSync?() }
        }
    }

    private func release(_ open: Open) {
        held.remove(LiveFiles.lock(open.path))
        open.hold.release()
    }

    // MARK: Sending

    /// The open file changed in the editor, by anyone here.
    func edited(_ op: TextOp) {
        guard let open else { return }
        open.text.edited(op, tracker)
        kept = kept.mapValues { $0.moved(by: op) }
        reviewing.look()
        // Overleaf can't take these as edits (see `OverleafDoc.edits`): the sync says so, or puts the line ends right.
        if op.parts.contains(where: { $0.inserts && $0.text.contains { $0 == 13 || UTF16.isSurrogate($0) } }) {
            Task { if open === self.open { stop(); needsSync?() } }
            return
        }
        showState()
        flushSoon()
    }

    private func flushSoon() {
        guard flushing == nil || flushing!.isCancelled else { return }
        flushing = Task {
            try? await Task.sleep(for: .seconds(Self.gather))
            guard !Task.isCancelled else { return }
            flushing = nil
            flush()
        }
    }

    private func flush() {
        guard let open, !open.resuming, let channel, open.channel === channel, let joined, let change = open.text.next(from: joined.publicId) else { return }
        send(change)
    }

    private func send(_ change: Outgoing) {
        guard let open, let channel else { return }
        let doc = open.text.id, path = open.path
        var update = OverleafChannel.update(doc, change.op, open.text.version, seed: change.after == nil ? nil : change.signature?.seed)
        if !change.before.isEmpty { update["dupIfSource"] = change.before }
        Task {
            // With the hash of the result, the server refuses a change made to any other text than its own.
            if let after = change.after { update["hash"] = await Task.detached { Snapshot.textHash(after()) }.value }
            // An error ends the connection, there or here; the next one catches up.
            let ack = try? await channel.emit([("applyOtUpdate", [doc, update])])[0]
            if let error = ack?.first, !(error is NSNull) { log?("live: Overleaf refused a change to \(path): \(error)") }
        }
    }

    // MARK: Comments and tracked changes

    /// The open document, its comments and changes, and whether it is of the newer form, where changes are marks in the text.
    var openId: String? { open?.text.id }
    var review: Review { open?.text.review ?? Review() }
    var isNewerForm: Bool { open?.text is LiveText<HistoryText> }

    /// A comment is going to be put on this piece of the text; `comment` does it, wherever that is by then.
    func keep(_ range: NSRange, as id: String) { if open != nil { kept[id] = range } }
    func forget(_ id: String) { kept[id] = nil }

    func comment(_ id: String) throws {
        guard let open, let host else { throw SyncError.offline }
        guard let range = kept[id], range.length > 0 else { throw SyncError.remote("The text it was about is gone.") }
        open.text.comment(id, on: (host.liveText as NSString).substring(with: range), at: range.location)
        reviewing.look()
        flushSoon()
    }

    /// Accept changes by an edit. False in the older form, where Overleaf has to be asked.
    func accept(_ changes: Set<String>) -> Bool {
        guard let open, open.text.accept(changes) else { return false }
        reviewing.look()
        flushSoon()
        return true
    }

    /// Wait until the server has these changes, or they are gone.
    func sent(_ changes: Set<String>, in doc: String) async throws {
        for _ in 0..<100 {
            guard let open, open.text.id == doc else { break }
            if open.text.has(changes.intersection(open.text.review.changes.map(\.id))) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SyncError.offline
    }

    func accepted(_ changes: Set<String>, in doc: String) {
        if doc == open?.text.id { open!.text.accepted(changes) }
    }

    // MARK: State

    private func showState() {
        guard let open, channel != nil else { return }
        let new = State.live(settled: open.text.isSettled)
        if new != state { state = new }
        settling?.cancel()
        guard open.text.isSettled else { return }
        settling = Task { try? await Task.sleep(for: .seconds(1)); if !Task.isCancelled { rebase() } }
    }

    /// The open file was saved: what the server has of it is the last text both sides share.
    func rebase() {
        guard let open, let link, host?.isSaved == true else { return }
        if Self.agree(on: open.text.server, at: open.path, link) { rebased?() }
    }

    @discardableResult
    private static func agree(on text: String, at path: String, _ link: Link) -> Bool {
        let data = Data(text.utf8), hash = Snapshot.hash(data)
        guard SyncState.load(link.root, link: link.link).base[path] != hash else { return false }
        return SyncState.update(link.root, link: link.link) { $0.agree(on: data, at: path, root: link.root) } != nil
    }

    /// A sync has sent what there was, but for the files held then.
    func synced(allBut held: Set<String>) { unsent = unsent.filter { held.contains(LiveFiles.lock($0)) } }

    /// Whether edits of the open file wait for the connection to come back.
    var isWaiting: Bool { channel == nil && open?.text.isSettled == false }

    /// Whether the file is edited live, here or by another copy of Leaf: then edits of one line fit together
    /// without asking, also those that come by way of the file on disk.
    func isLive(_ path: String) -> Bool { has(path) || link.map { LiveFiles.held($0.root).contains(LiveFiles.lock(path)) } == true }

    /// Whether the file is edited live here, so that saving it makes no sync due.
    func has(_ path: String) -> Bool { open?.path == path }

    // MARK: Carets

    /// Who is there already, and where.
    private func meet(_ channel: OverleafChannel) async {
        guard let ack = try? await channel.emit([("clientTracking.getConnectedUsers", [])])[0], ack.count > 1,
              let users = ack[1] as? [[String: Any]], channel === self.channel else { return }
        for u in users {
            guard let id = u["client_id"] as? String, !OverleafWebBackend.isOwn(id), !coauthors.contains(where: { $0.id == id }),
                  let at = u["cursorData"] as? [String: Any] else { continue }     // without: a connection that only syncs
            let name = [u["first_name"], u["last_name"]].compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " ")
            place(Coauthor(id: id, name: name, person: u["user_id"] as? String ?? id,
                           doc: at["doc_id"] as? String, row: at["row"] as? Int ?? 0, column: at["column"] as? Int ?? 0))
        }
    }

    private func place(_ c: Coauthor) {
        // The same line and column again: the caret hasn't moved, except with the text, as it does here by itself.
        // Counting them anew would be wrong, as they are often from before the last change.
        if let last = coauthors.first(where: { $0.id == c.id }), (last.doc, last.row, last.column) == (c.doc, c.row, c.column) { return }
        let c = placed(c)
        if let i = coauthors.firstIndex(where: { $0.id == c.id }) { coauthors[i] = c } else { coauthors.append(c); tellCaret() }
        showCarets()
    }

    private func placed(_ c: Coauthor) -> Coauthor {
        guard let open, c.doc == open.text.id else { return c }
        var c = c
        c.at = open.text.place(row: c.row, column: c.column)
        return c
    }

    private func showCarets() {
        guard let open else { return }
        host?.show(coauthors.filter { $0.doc == open.text.id })
    }

    /// Tell the others where the caret is, if there are any; the first time in any case, for those who come later.
    func tellCaret() {
        guard open != nil, !coauthors.isEmpty || told == nil, pointing == nil else { return }
        pointing = Task {
            try? await Task.sleep(for: .milliseconds(250))
            pointing = nil
            guard let open, let channel, let place = host?.liveCaret else { return }
            let at = (doc: open.text.id, row: place.row, column: place.column)
            guard told.map({ $0 != at }) ?? true else { return }
            told = at
            await channel.tell("clientTracking.updatePosition", [["row": at.row, "column": at.column, "doc_id": at.doc]])
        }
    }
}

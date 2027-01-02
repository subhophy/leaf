import Foundation

/// One connection to Overleaf's real-time server, as the web editor opens one per project: socket.io 0.9
/// over a WebSocket, or by polling where that can't be had (some networks let none through).
///
/// handshake  GET  /socket.io/1/?projectId=…&t=…           → "sid:heartbeat:close:transports"
/// WebSocket  /socket.io/1/websocket/{sid}?…               → each message is a packet "type:id:endpoint:data", both ways
/// poll       GET  /socket.io/1/xhr-polling/{sid}?…        → packets,
///                 several framed as U+FFFD len U+FFFD packet …; it answers when there is something to say
/// emit       POST the same URL, body 5:N+::{"name":…,"args":[…]}  → ack packet 6:::N+[…], or 6:::N; 5::: asks for none
/// Given projectId in the handshake, the server joins the project by itself and says
/// 5:::{"name":"joinProjectResponse","args":[{"publicId":…,"project":{…},"permissionsLevel":…}]}.
///
/// Whoever is in the project hears of every change to it: "otUpdateApplied" {doc, op, v, meta: {source}} for a text (for
/// one's own, {doc, v}: it is made), "reciveNewDoc" (sic) and the like for the file tree, "clientTracking.…" for carets.
/// So the tree, and each text once read, stay known for as long as the connection does, and whatever needs the
/// project (`enter`) shares the one that is open: a sync that finds nothing new asks the server just one question.
actor OverleafChannel {
    typealias Event = (name: String, args: [Any])

    /// The project's files as they were when this connection joined it, the connection's public name, and what
    /// the account may do there ("owner", "readAndWrite", "review", "readOnly").
    struct Joined {
        let files: RemoteFiles
        let publicId: String
        let level: String
        /// Whether the owner's plan has Track Changes.
        let canTrack: Bool
        /// The names of those the project is shared with, by user id.
        let people: [String: String]
    }

    private let backend: OverleafWebBackend
    private let heard: ((Event) -> Void)?
    private var affinity: [String: String] = [:]             // load-balancer cookies the channel hands out
    private var sid = ""
    private var joined: Joined?
    private var acks: [Int: [Any]] = [:]
    private var made: Set<String> = []                       // docs whose edit from here the server has made
    private var nextId = 1
    /// Why the connection ended.
    private var ended: Error?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var socket: URLSessionWebSocketTask?             // nil: by polling
    private var listening: Task<Void, Never>?, watching: Task<Void, Never>?, goodbye: Task<Void, Never>?
    /// When the server last said something; it does at least every `silence` seconds, unless the connection is gone.
    private var answered = Date()
    private var silence = 70.0
    /// Emitted, and not answered yet.
    private var asked: Set<Int> = []

    /// The files there now.
    private(set) var files = RemoteFiles()
    /// Whose edits are tracked changes there: everyone's (true) or those of some, {user id: true}.
    private(set) var tracking: Any?
    /// The id of the account.
    private var user: String?
    /// The texts read that haven't changed since, by doc id, and how often each doc has changed.
    private var texts: [String: OverleafDoc] = [:], changes: [String: Int] = [:]
    /// The texts known without having been read, by doc id (see `contents`), until they change.
    private var same: [String: String] = [:]
    /// Whether everyone in the project is told of an edit, not only those who have read the document.
    private var tellsAll = false
    /// How many questions wait for an answer at a time. Overleaf reads a project's documents one by one: whichever
    /// finds another being read tries again after 50 ms, then ever later, up to 1 s, and is refused after 10 s.
    /// So many at once are slower than a few.
    private static let atOnce = 6

    /// `heard` is told every event, in order.
    init(_ backend: OverleafWebBackend, heard: ((Event) -> Void)? = nil) {
        self.backend = backend
        self.heard = heard
    }

    /// Shared from here on: whoever else needs the project meanwhile waits for this connection (`visit`).
    func join() async throws -> Joined {
        Self.lock.withLock { Self.open.append(Open(key: Self.key(backend), listens: heard != nil, channel: self)) }
        do { return try await connect() } catch { end(error); throw error }
    }

    private func connect() async throws -> Joined {
        let web = backend.host.absoluteString
        if !(try await open(polling: Self.lock.withLock { Self.noSockets[web].map { $0.timeIntervalSinceNow > -600 } ?? false })) {
            Self.lock.withLock { Self.noSockets[web] = Date() }
            _ = try await open(polling: true)
        }
        listening = Task { await self.listen() }
        watching = Task { await self.watch() }
        do { try await wait(until: { joined != nil }, "send the project's file tree") }
        catch {
            switch error {
            case SyncError.remote, SyncError.offline:
                // It hangs up on a session it doesn't accept, often without a word of that: a page tells.
                _ = try await backend.send(backend.request("/project"))
                if case SyncError.offline = error { throw SyncError.remote("Overleaf's real-time server closed the connection") }
            default: break
            }
            throw error
        }
        return joined!
    }

    /// Shake hands, and open the WebSocket unless `polling`. False if that doesn't work here.
    private func open(polling: Bool) async throws -> Bool {
        let hello = try await call(request("/socket.io/1/?projectId=\(backend.projectId)&t=\(stamp)"))
        let parts = hello.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count > 3, !parts[0].isEmpty, parts[3].contains("xhr-polling") else {
            throw SyncError.remote("Unexpected answer from Overleaf's real-time server: \(hello.prefix(100))")
        }
        silence = (Double(parts[1]) ?? 60) + 10
        sid = String(parts[0])
        guard !polling, parts[3].contains("websocket") else { return true }
        let socket = backend.socket(request(address("websocket")))
        let limit = Task { try await Task.sleep(for: .seconds(8)); socket.cancel() }
        defer { limit.cancel() }
        do {
            for p in Self.packets(try await Self.next(socket)) { try await take(p) }       // "1::", connected
            self.socket = socket
            answered = Date()
            return true
        } catch {
            socket.cancel()
            return false
        }
    }

    /// Make sure that the connection still works, as after the Mac slept: waiting for it to fail by itself takes longer.
    func check() async {
        if joined != nil, !(await isThere()) { end(SyncError.offline) }
    }

    /// Ask something that the server answers at once, and that changes nothing: to leave a document that isn't one.
    /// All that happened there before has been heard then.
    private func isThere() async -> Bool {
        guard let root = files.root else { return false }
        return (try? await emit([("leaveDoc", [root])], within: 10)) != nil
    }

    /// Leave. What waits for an answer is told so. The server is told goodbye, or others would see the caret here
    /// for another half minute: also when the task that ends is cancelled, and again if the network is gone just now.
    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !sid.isEmpty else { return goodbye }
        let bye = packet("0::"), socket = self.socket
        sid = ""
        self.socket = nil                                    // it still has to say goodbye
        end(CancellationError())
        listening?.cancel()
        goodbye = Task.detached { [backend] in
            if let socket {                                  // if that is gone, the server knows
                try? await socket.send(.string("0::"))
                return socket.cancel(with: .normalClosure, reason: nil)
            }
            for wait in [0, 3, 6, 12] {
                try? await Task.sleep(for: .seconds(wait))
                do { _ = try await backend.send(bye); return }
                catch SyncError.offline {} catch { return }
            }
        }
        return goodbye
    }

    /// Emit events, each with its arguments; answers with their acks.
    func emit(_ events: [(String, [Any])], within limit: Double = 60) async throws -> [[Any]] {
        guard !events.isEmpty else { return [] }
        if let ended { throw ended }
        let ids = nextId..<(nextId + events.count)
        nextId = ids.upperBound
        defer { asked.subtract(ids) }
        // Side by side, a few at a time. One POST could carry them all, but the frames around them (see
        // `packets`) don't survive the server reading the body in pieces that split a U+FFFD.
        for (id, event) in zip(ids, events) {
            let body = try "5:\(id)+::" + Self.json(["name": event.0, "args": event.1])
            asked.insert(id)
            if let socket {
                do { try await socket.send(.string(body)) } catch { end(SyncError.offline); throw SyncError.offline }
            } else {
                let post = packet(body)
                Task { do { _ = try await backend.send(post) } catch { end(error) } }       // no answer would come
            }
            try await wait(until: { asked.filter(ids.contains).count < Self.atOnce }, "answer \(event.0)", within: limit)
        }
        for id in ids { try await wait(until: { acks[id] != nil }, "answer \(events[id - ids.lowerBound].0)", within: limit) }
        return ids.map { acks.removeValue(forKey: $0) ?? [] }
    }

    /// Say something that needs no answer.
    func tell(_ event: String, _ args: [Any]) async {
        guard ended == nil, let body = try? "5:::" + Self.json(["name": event, "args": args]) else { return }
        if let socket { do { try await socket.send(.string(body)) } catch { end(SyncError.offline) } }
        else { _ = try? await backend.send(packet(body)) }
    }

    // MARK: The project's texts

    /// What documents hold now. Of many, those that Overleaf's history says are the same as `here`, by path,
    /// aren't read: it takes the same few requests however large the project is.
    func contents(_ wanted: [(path: String, id: String)], here: (String) -> Data?) async throws -> [String] {
        var found = texts.mapValues(\.text).merging(same) { read, _ in read }
        let unknown = wanted.filter { found[$0.id] == nil }
        if unknown.count > Self.atOnce {
            let before = changes
            async let history = try? backend.history()
            _ = try await docs([unknown[0]])               // the answer shows `tellsAll`
            if let history = await history, tellsAll {
                for doc in unknown where changes[doc.id] == before[doc.id] {
                    guard let hash = history[doc.path], let data = here(doc.path), Snapshot.gitHash(data) == hash else { continue }
                    same[doc.id] = String(decoding: data, as: UTF8.self)
                    found[doc.id] = same[doc.id]
                }
            }
        }
        for doc in try await docs(wanted.filter { found[$0.id] == nil }) { found[doc.id] = doc.text }
        return wanted.compactMap { found[$0.id] }
    }

    /// Documents as they are now.
    func docs(_ wanted: [(path: String, id: String)]) async throws -> [OverleafDoc] {
        var found = texts, unknown = wanted.filter { found[$0.id] == nil }
        // One that someone is just making is announced a moment before it can be read, so ask for it again.
        for wait in [0.5, 1, 2, nil] where !unknown.isEmpty {
            let before = changes
            var refused: [(path: String, id: String)] = []
            let acks = try await emit(unknown.map { ("joinDoc", OverleafDoc.request($0.id)) })
            for (doc, ack) in zip(unknown, acks) {
                if let error = ack.first, !(error is NSNull) {
                    guard wait != nil else { throw SyncError.remote("Overleaf would not open \(doc.path) for reading: \(error)") }
                    refused.append(doc)
                    continue
                }
                guard let text = OverleafDoc(id: doc.id, ack: ack) else {
                    throw SyncError.remote("Overleaf sent \(doc.path) in an unexpected form")
                }
                found[doc.id] = text
                tellsAll = ack.count > 6 && (ack[6] as? [String: Any])?["canSkipLeaveDoc"] as? Bool == true
                if changes[doc.id] == before[doc.id] { texts[doc.id] = text }            // else it changed while it was read
            }
            unknown = refused
            if let wait, !unknown.isEmpty { try await Task.sleep(for: .seconds(wait)) }
        }
        return wanted.compactMap { found[$0.id] }
    }

    /// Change a document, as it was read here, and wait until that is done. Answers with why the server refuses, if it does.
    func edit(_ doc: OverleafDoc, _ op: [Any], _ tracker: Tracker?) async throws -> Any? {
        made.remove(doc.id)
        let update = Self.update(doc.id, op, doc.version, seed: doc.history == nil && tracker != nil ? Signature.seed() : nil)
        let ack = try await emit([("applyOtUpdate", [doc.id, update])])[0]
        if let error = ack.first, !(error is NSNull) { return error }
        try await wait(until: { made.contains(doc.id) }, "confirm a change")           // the ack only says that it is queued
        return nil
    }

    /// An update to send. In the older form the server marks what it changes, if that is to be tracked, with ids
    /// that begin with `seed`; in the newer the marks are in `op`.
    static func update(_ doc: String, _ op: [Any], _ version: Int, seed: String?) -> [String: Any] {
        var update: [String: Any] = ["doc": doc, "op": op, "v": version]
        if let seed { update["meta"] = ["tc": seed] }
        return update
    }

    /// Who your edits are to be tracked for; nil while Track Changes isn't on for you.
    func tracker() async throws -> Tracker? {
        let some = tracking as? [String: Any]
        guard tracking as? Bool == true || some?.values.contains(where: { $0 as? Bool == true }) == true else { return nil }
        guard let user = try await me(), some == nil || some![user] as? Bool == true else { return nil }
        return Tracker(user: user, isReviewer: joined?.level == "review")
    }

    /// Your user id. The server tells it only in the list of all who are there.
    func me() async throws -> String? {
        if user == nil, let me = joined?.publicId {
            let users = try await emit([("clientTracking.getConnectedUsers", [])])[0].last as? [[String: Any]]
            user = users?.first { $0["client_id"] as? String == me }?["user_id"] as? String
        }
        return user
    }

    /// People's names, by user id, from how Overleaf describes them; what stands before the @ for one without.
    static func names(_ people: [[String: Any]]) -> [String: String] {
        people.reduce(into: [:]) { names, p in
            guard let id = (p["_id"] ?? p["id"]) as? String else { return }
            let name = [p["first_name"], p["last_name"]].compactMap { $0 as? String }.filter { !$0.isEmpty }.joined(separator: " ")
            names[id] = name.isEmpty ? (p["email"] as? String)?.prefix { $0 != "@" }.description : name
        }
    }

    /// It was deleted from here, which the server will say too, but maybe not before it matters.
    func removed(_ entry: RemoteFiles.Entry) { files.take(("removeEntity", [entry.id])) }

    /// Until the files are as `done` says, after a change made from here: the server tells of it a moment later.
    func hear(_ done: (RemoteFiles) -> Bool) async { try? await wait(until: { done(files) }, "tell of a change", within: 5) }

    // MARK: Sharing the connection

    private struct Open { let key: String, listens: Bool; weak var channel: OverleafChannel? }
    private static let lock = NSLock()
    private static var open: [Open] = []
    /// Where no WebSocket could be opened, and when.
    private static var noSockets: [String: Date] = [:]

    private static func key(_ b: OverleafWebBackend) -> String { "\(b.host) \(b.projectId) \(b.sessionCookie)" }

    private var users = 0, visits = 0
    /// When what is known here was last sure to be all there is: on joining, or by another connection's word.
    private var checked = Date()

    /// A connection to the project, the one open now if it is there: call `leave` when done with it. Now and
    /// then it is a new one, which tells whether the old one has missed anything.
    static func enter(_ backend: OverleafWebBackend) async throws -> OverleafChannel {
        let there = lock.withLock {
            open.removeAll { $0.channel == nil }
            let fit = open.filter { $0.key == key(backend) }
            // The one that listens stays open anyway; another is left alone then, and closes.
            return (fit.filter(\.listens) + fit.filter { !$0.listens }).compactMap(\.channel)
        }
        for channel in there where await channel.visit() { return channel }
        let new = OverleafChannel(backend)
        do { _ = try await new.join() } catch { await new.close(); throw error }
        await new.count(1)
        for channel in there { await channel.compare(with: new.files) }
        return new
    }

    private func visit() async -> Bool {
        while joined == nil, ended == nil { await withCheckedContinuation { waiting.append($0) } }
        guard ended == nil, checked.timeIntervalSinceNow > -600 else { return false }
        count(1)
        if await isThere() { return true }
        count(-1)
        end(SyncError.offline)
        return false
    }

    private func compare(with now: RemoteFiles) {
        texts = [:]
        same = [:]
        if files == now { checked = Date() } else { end(SyncError.remote("Something on Overleaf went unheard")) }
    }

    private func count(_ n: Int) { users += n; visits += 1 }

    /// Done with it for now. Unless someone listens to it, it stays open just a little longer, for the next sync.
    func leave() {
        count(-1)
        guard heard == nil else { return }
        let last = visits
        Task {
            try? await Task.sleep(for: .seconds(20))
            if last == visits { close() }
        }
    }

    // MARK: Waiting

    /// Until `done`, or for `limit` seconds: others' edits may come in any number meanwhile.
    private func wait(until done: () -> Bool, _ what: String, within limit: Double = 60) async throws {
        guard !done() else { return }
        let end = Date().addingTimeInterval(limit)
        let late = Task { try await Task.sleep(for: .seconds(limit)); wake() }
        defer { late.cancel() }
        while !done() {
            if let ended { throw ended }
            guard Date() < end else { throw SyncError.remote("Overleaf's real-time server did not \(what)") }
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func wake() {
        let all = waiting
        waiting = []
        for w in all { w.resume() }
    }

    private func end(_ error: Error) {
        guard ended == nil else { return }
        ended = error
        watching?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        Self.lock.withLock { Self.open.removeAll { $0.channel == nil || $0.channel === self } }
        wake()
    }

    /// Wait for the connection to end, and learn why.
    func untilEnded() async -> Error {
        while ended == nil { await withCheckedContinuation { waiting.append($0) } }
        return ended!
    }

    // MARK: Requests

    private var stamp: Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func request(_ path: String, method: String = "GET", body: String? = nil) -> URLRequest {
        var r = backend.request(path, method: method, extraCookies: affinity)
        r.setValue(backend.host.appendingPathComponent("project/\(backend.projectId)").absoluteString, forHTTPHeaderField: "Referer")
        if let body {
            r.httpBody = Data(body.utf8)
            r.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func address(_ transport: String) -> String { "/socket.io/1/\(transport)/\(sid)?projectId=\(backend.projectId)&t=\(stamp)" }
    private func packet(_ body: String) -> URLRequest { request(address("xhr-polling"), method: "POST", body: body) }

    /// The next message.
    private static func next(_ socket: URLSessionWebSocketTask) async throws -> String {
        switch try await socket.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    /// JSON in ASCII alone: the server reads a body in pieces, and would spoil a character split between two.
    private static func json(_ value: Any) throws -> String {
        let plain = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        guard !plain.utf8.allSatisfy({ $0 < 128 }) else { return plain }
        return plain.utf16.reduce(into: "") { s, u in
            if u < 128 { s.unicodeScalars.append(Unicode.Scalar(UInt8(u))) } else { s += "\\u" + String(0x10000 + Int(u), radix: 16).dropFirst() }
        }
    }

    private func call(_ r: URLRequest) async throws -> String {
        let (data, http) = try await backend.sendFull(r)
        let fields = http.allHeaderFields.reduce(into: [String: String]()) { d, kv in
            if let k = kv.key as? String, let v = kv.value as? String { d[k] = v }
        }
        for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: http.url ?? backend.host)
        where c.name != OverleafSession.cookieName { affinity[c.name] = c.value }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Listening

    private func listen() async {
        while ended == nil {
            do {
                let batch: String
                if let socket { do { batch = try await Self.next(socket) } catch { throw SyncError.offline } }
                else { batch = try await call(request(address("xhr-polling"))) }
                answered = Date()
                for p in Self.packets(batch) { try await take(p) }
                wake()
            } catch { end(error) }
        }
    }

    /// A connection can be gone without a word: hang up when the server has been silent for too long.
    private func watch() async {
        while ended == nil {
            try? await Task.sleep(for: .seconds(10))
            if answered.timeIntervalSinceNow < (asked.isEmpty ? -silence : -45) { end(SyncError.offline) }
        }
    }

    private func take(_ packet: String) async throws {
        let parts = packet.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        let data = parts.count == 4 ? String(parts[3]) : ""
        switch parts.first {
        case "5":
            guard let ev = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                  let name = ev["name"] as? String else { return }
            let args = ev["args"] as? [Any] ?? []
            switch name {
            case "joinProjectResponse":
                guard let answer = args.first as? [String: Any], let project = answer["project"] as? [String: Any] else { return }
                let me = answer["publicId"] as? String ?? ""
                OverleafWebBackend.claim(me)
                files = RemoteFiles(project)
                tracking = project["trackChangesState"]
                let everyone = (project["members"] as? [[String: Any]] ?? []) + [project["owner"] as? [String: Any] ?? [:]]
                joined = Joined(files: files, publicId: me, level: answer["permissionsLevel"] as? String ?? "",
                                canTrack: (project["features"] as? [String: Any])?["trackChanges"] as? Bool == true, people: Self.names(everyone))
            case "otUpdateApplied":
                guard let edit = args.first as? [String: Any], let doc = edit["doc"] as? String else { break }
                texts[doc] = nil
                same[doc] = nil
                changes[doc, default: 0] += 1
                if edit["op"] == nil { made.insert(doc) }
            case "otUpdateError":                          // it hangs up on everyone in the document
                heard?((name, args))
                throw SyncError.remote("Overleaf could not make a change: \(args.first ?? "?")")
            case "connectionRejected":
                let why = ((args.first as? [String: Any])?["message"] as? String) ?? "\(args)"
                if why.lowercased().contains("auth") || why.lowercased().contains("session") { throw SyncError.authExpired }
                if why.lowercased().contains("rate-limit") { throw SyncError.rateLimited }
                throw SyncError.remote("Overleaf's real-time server refused the connection: \(why)")
            case "toggle-track-changes": tracking = args.first
            default:
                files.take((name, args))
                if ["reciveEntityRename", "reciveEntityMove"].contains(name) { same = [:] }      // the history goes by path
            }
            heard?((name, args))
        case "6":                                      // ack "N+[…]"
            let digits = data.prefix { $0.isNumber }
            guard let id = Int(digits) else { return }
            let answer = Data(data.dropFirst(digits.count + 1).utf8)                    // none: nothing to say
            guard asked.contains(id) else { return }       // given up on
            asked.remove(id)
            acks[id] = (try? JSONSerialization.jsonObject(with: answer) as? [Any]) ?? []
        case "2":                                      // heartbeat: answer it
            if let socket { try? await socket.send(.string("2::")) } else { _ = try? await backend.send(self.packet("2::")) }
        case "7":
            throw SyncError.remote("Overleaf's real-time server reported an error: \(data)")
        case "0":
            throw SyncError.remote("Overleaf's real-time server closed the connection")
        default: break
        }
    }

    /// Split an xhr-polling body into socket.io packets. Several packets come framed as
    /// U+FFFD length U+FFFD packet …, where length counts UTF-16 code units (JavaScript's).
    static func packets(_ body: String) -> [String] {
        let u = Array(body.utf16), mark: UInt16 = 0xFFFD
        guard u.first == mark else { return body.isEmpty ? [] : [body] }
        var out: [String] = [], i = 0
        while i < u.count, u[i] == mark {
            var j = i + 1, n = 0
            while j < u.count, (48...57).contains(u[j]) { n = n * 10 + Int(u[j]) - 48; j += 1 }
            guard j < u.count, u[j] == mark else { break }
            let start = j + 1, end = min(start + n, u.count)
            out.append(String(decoding: u[start..<end], as: UTF16.self))
            i = end
        }
        return out
    }
}

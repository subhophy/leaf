import Foundation

/// One connection to Overleaf's real-time server, as the web editor opens one per project: socket.io 0.9
/// over xhr-polling.
///
/// handshake  GET  /socket.io/1/?projectId=…&t=…           → "sid:heartbeat:close:transports"
/// poll       GET  /socket.io/1/xhr-polling/{sid}?…        → packets "type:id:endpoint:data",
///                 several framed as U+FFFD len U+FFFD packet …; it answers when there is something to say
/// emit       POST the same URL, body 5:N+::{"name":…,"args":[…]}  → ack packet 6:::N+[…], or 6:::N
/// Given projectId in the handshake, the server joins the project by itself and says
/// 5:::{"name":"joinProjectResponse","args":[{"publicId":…,"project":{…},"permissionsLevel":…}]}.
///
/// Whoever is in the project hears of every change to it: "otUpdateApplied" {doc, op, v, meta: {source}} for a text (for
/// one's own, {doc, v}: it is made), "reciveNewDoc" (sic) and the like for the file tree, "clientTracking.…" for carets.
actor OverleafChannel {
    typealias Event = (name: String, args: [Any])

    /// The project as it was when this connection joined it, the connection's public name, and what the
    /// account may do there ("owner", "readAndWrite", "review", "readOnly").
    struct Joined {
        let project: [String: Any]
        let publicId: String
        let level: String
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
    private var polling: Task<Void, Never>?, goodbye: Task<Void, Never>?
    /// When the server last answered; it does so at least every 20 s or so, unless the connection is gone.
    private var answered = Date()

    /// `heard` is told every event, in order.
    init(_ backend: OverleafWebBackend, heard: ((Event) -> Void)? = nil) {
        self.backend = backend
        self.heard = heard
    }

    func join() async throws -> Joined {
        let hello = try await call(request("/socket.io/1/?projectId=\(backend.projectId)&t=\(stamp)"))
        sid = String(hello.prefix { $0 != ":" })
        guard !sid.isEmpty, hello.contains("xhr-polling") else {
            throw SyncError.remote("Unexpected answer from Overleaf's real-time server: \(hello.prefix(100))")
        }
        polling = Task { await self.listen() }
        do { try await wait(until: { joined != nil }, "send the project's file tree") }
        catch SyncError.remote(let why) {
            // It hangs up on a session it doesn't accept, often without a word of that: a page tells.
            _ = try await backend.send(backend.request("/project"))
            throw SyncError.remote(why)
        }
        return joined!
    }

    /// End the connection if the server has been silent for too long, as after the Mac slept: waiting for
    /// the request under way to fail takes longer.
    func check() async {
        if joined != nil, Date().timeIntervalSince(answered) > 30 { close() }
    }

    /// Leave. What waits for an answer is told so. The server is told goodbye, or others would see the caret here
    /// for another half minute: also when the task that ends is cancelled, and again if the network is gone just now.
    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !sid.isEmpty else { return goodbye }
        let bye = packet("0::")
        sid = ""
        end(CancellationError())
        polling?.cancel()
        goodbye = Task.detached { [backend] in
            for wait in [0, 3, 6, 12] {
                try? await Task.sleep(for: .seconds(wait))
                do { _ = try await backend.send(bye); return }
                catch SyncError.offline {} catch { return }
            }
        }
        return goodbye
    }

    /// Emit events, each with its arguments; answers with their acks.
    func emit(_ events: [(String, [Any])]) async throws -> [[Any]] {
        guard !events.isEmpty else { return [] }
        if let ended { throw ended }
        let ids = nextId..<(nextId + events.count)
        nextId = ids.upperBound
        // Side by side, a few at a time. One POST could carry them all, but the frames around them (see
        // `packets`) don't survive the server reading the body in pieces that split a U+FFFD.
        var posts = try zip(ids, events).map { try packet("5:\($0)+::" + Self.json(["name": $1.0, "args": $1.1])) }[...]
        try await withThrowingTaskGroup(of: Void.self) { group in
            func next() { if let post = posts.popFirst() { group.addTask { [backend] in _ = try await backend.send(post) } } }
            for _ in 0..<6 { next() }
            while try await group.next() != nil { next() }
        }
        for id in ids { try await wait(until: { acks[id] != nil }, "answer \(events[id - ids.lowerBound].0)") }
        return ids.map { acks.removeValue(forKey: $0) ?? [] }
    }

    /// Wait until the server has made the edit sent to `doc`.
    func applied(_ doc: String) async throws {
        try await wait(until: { made.contains(doc) }, "confirm a change")
        made.remove(doc)
    }

    /// Until `done`, for a minute at most: others' edits may come in any number meanwhile.
    private func wait(until done: () -> Bool, _ what: String) async throws {
        let end = Date().addingTimeInterval(60)
        while !done() {
            if let ended { throw ended }
            guard Date() < end else { throw SyncError.remote("Overleaf's real-time server did not \(what)") }
            await withCheckedContinuation { waiting.append($0) }           // each poll wakes it, and one takes 20 s at most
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

    private var channel: String { "/socket.io/1/xhr-polling/\(sid)?projectId=\(backend.projectId)&t=\(stamp)" }
    private func packet(_ body: String) -> URLRequest { request(channel, method: "POST", body: body) }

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
                let batch = try await call(request(channel))
                answered = Date()
                for p in Self.packets(batch) { try await take(p) }
                wake()
            } catch { end(error) }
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
                joined = Joined(project: project, publicId: me, level: answer["permissionsLevel"] as? String ?? "")
            case "otUpdateApplied":
                if let edit = args.first as? [String: Any], edit["op"] == nil, let doc = edit["doc"] as? String { made.insert(doc) }
            case "otUpdateError":                          // it hangs up on everyone in the document
                heard?((name, args))
                throw SyncError.remote("Overleaf could not make a change: \(args.first ?? "?")")
            case "connectionRejected":
                let why = ((args.first as? [String: Any])?["message"] as? String) ?? "\(args)"
                if why.lowercased().contains("auth") || why.lowercased().contains("session") { throw SyncError.authExpired }
                if why.lowercased().contains("rate-limit") { throw SyncError.rateLimited }
                throw SyncError.remote("Overleaf's real-time server refused the connection: \(why)")
            default: break
            }
            heard?((name, args))
        case "6":                                      // ack "N+[…]"
            let digits = data.prefix { $0.isNumber }
            guard let id = Int(digits) else { return }
            let answer = Data(data.dropFirst(digits.count + 1).utf8)                    // none: nothing to say
            acks[id] = (try? JSONSerialization.jsonObject(with: answer) as? [Any]) ?? []
        case "2":                                      // heartbeat: answer it
            _ = try? await backend.send(self.packet("2::"))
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

import Foundation

/// UNOFFICIAL adapter for Overleaf's web app, for accounts without the Git bridge (free plan).
///
/// It calls the same HTTP endpoints the Overleaf editor uses, authenticated with the
/// `overleaf_session2` cookie copied from your browser. Overleaf does not document these
/// endpoints and may change them; using them may go against Overleaf's terms.
///
///   read     : text docs by their live text via joinDoc, which answers in either of Overleaf's two
///              document forms, see `OverleafDoc`. The tree gives other files' git hashes; only if one
///              isn't the same here: GET /project/{id}/download/zip  → whole project as .zip
///   csrf     : GET  /project/{id}  → <meta name="ol-csrfToken" content="…">, once per session
///   edit     : a text doc that is there is changed by "applyOtUpdate", as typing in the editor is
///   upload   : any other file, and a new one: POST /project/{id}/upload?folder_id={rootFolderId}  multipart field "qqfile",
///              plus "relativePath" for files in sub-folders; same name overwrites
///   tree     : the editor's real-time channel (socket.io 0.9 over xhr-polling) answers
///              "joinProject" with the project, whose rootFolder[0]._id is the root folder id
///   move     : POST /project/{id}/{doc|file|folder}/{entity id}/move  {"folder_id":…}, ids from that tree
///   folder   : POST /project/{id}/folder  {"name":…,"parent_folder_id":…}  → {"_id":…}
///   delete   : DELETE /project/{id}/{doc|file|folder}/{entity id}
///
/// The root folder id can be set in Sync Settings; otherwise it is read from the real-time
/// channel once per launch.
struct OverleafWebBackend: SyncBackend {
    let projectId: String
    let sessionCookie: String
    let rootFolderId: String?
    var host = URL(string: "https://www.overleaf.com")!

    var displayName: String { "Overleaf (web session, unofficial)" }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil                          // every download must be Overleaf's current state
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 45          // above socket.io's 20 s long poll
        return URLSession(configuration: cfg, delegate: Redirects(), delegateQueue: nil)
    }()

    /// A redirect that leaves Overleaf is followed as a plain request, without the session cookie.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            request.url.map { OverleafSession.isOverleaf($0) ? request : URLRequest(url: $0) }
        }
    }

    /// A request carrying the session cookie, plus any `extraCookies` (the real-time channel's
    /// load-balancer affinity cookies).
    private func request(_ path: String, method: String = "GET", extraCookies: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: host)!)
        r.httpMethod = method
        let cookies = ["\(OverleafSession.cookieName)=\(sessionCookie)"] + extraCookies.map { "\($0.key)=\($0.value)" }
        r.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        return r
    }

    private func send(_ r: URLRequest) async throws -> Data { try await sendFull(r).0 }

    /// `allowing`: statuses to answer with as they are, for the caller to deal with.
    private func sendFull(_ r: URLRequest, allowing: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await Self.session.data(for: r) }
        catch let e as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                                       .timedOut, .cannotConnectToHost, .dnsLookupFailed].contains(e.code) {
            throw SyncError.offline
        }
        guard let http = resp as? HTTPURLResponse else { throw SyncError.remote("Bad response from Overleaf") }
        if allowing.contains(http.statusCode) { return (data, http) }
        // An expired session is redirected to the login page rather than given a 401.
        // A 403 to a change is usually a CSRF or permission refusal, not a lapsed session.
        if http.statusCode == 401 || (http.statusCode == 403 && r.httpMethod == "GET")
            || http.url?.path.hasPrefix("/login") == true {
            throw SyncError.authExpired
        }
        if http.statusCode == 429 { throw SyncError.rateLimited }
        if http.statusCode == 404, r.url?.path.hasPrefix("/project/") == true {
            throw SyncError.refused("Overleaf can't find this project. It may have been deleted there, or belong to another account.")
        }
        if http.statusCode >= 500 { throw SyncError.remote("Overleaf is having trouble (HTTP \(http.statusCode)). Leaf will try again.") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(decoding: data.prefix(200), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = detail.hasPrefix("<") || detail.isEmpty ? "" : ": \(detail)"
            throw SyncError.refused("Overleaf returned HTTP \(http.statusCode) for \(r.httpMethod ?? "GET") \(r.url?.path ?? "?")\(shown)")
        }
        return (data, http)
    }

    // MARK: SyncBackend

    @discardableResult
    func downloadSnapshot(into dir: URL, here: LocalCopy?) async throws -> [String] {
        let (docs, files) = try await live()
        var same: [String: Data] = [:]
        for (path, hash) in files {
            guard let here, let data = try? Data(contentsOf: here.root.appendingPathComponent(path)),
                  Snapshot.gitHash(data) == hash else { continue }
            same[path] = data
        }
        let missing = files.keys.filter { same[$0] == nil && here?.outputs.contains($0) != true }.sorted()
        if missing.isEmpty {
            for (path, data) in same { try data.write(creatingFolderTo: dir.appendingPathComponent(path)) }
        } else {
            try await unzip(into: dir)
        }
        // Text docs: their live text, in place of the zip's stored copies (see `live`).
        for (path, text) in docs { try Data(text.utf8).write(creatingFolderTo: dir.appendingPathComponent(path)) }
        return missing
    }

    /// The whole project as Overleaf has it stored.
    private func unzip(into dir: URL) async throws {
        let data = try await send(request("/project/\(projectId)/download/zip"))
        guard data.starts(with: [0x50, 0x4B]) else {               // "PK" zip signature
            throw SyncError.remote("Expected a zip from Overleaf but got something else (session expired?)")
        }
        let zip = dir.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).zip")
        try data.write(to: zip)
        defer { try? FileManager.default.removeItem(at: zip) }
        let r = await Shell.run("ditto", ["-x", "-k", zip.path, dir.path], cwd: dir)
        guard r.ok else { throw SyncError.remote("Could not unzip Overleaf snapshot: \(r.stderr)") }
    }

    /// All that an upload needs is fetched before the file is looked at again, so that hardly any time
    /// is left between the look and the upload. A text document there is edited, not uploaded over, so
    /// what others type in that time stays too.
    func upload(relativePath: String, data: Data, over seen: Seen, merging: Merging) async throws {
        let folder = try await rootFolder()
        _ = try await csrfToken()
        let name = (relativePath as NSString).lastPathComponent
        var fields = [("name", name)]
        if relativePath.contains("/") { fields.append(("relativePath", relativePath)) }
        // The editor's uploader answers {"success":true,"entity_id":…}.
        func send() async throws {
            _ = try await postForm("/project/\(projectId)/upload?folder_id=\(folder)", fields: fields,
                                   file: (name, "application/octet-stream", data),
                                   failure: "Overleaf did not accept \(relativePath)")
        }
        guard case .exactly(let old) = seen else { return try await send() }
        try await withRealtime { project, emit, applied in
            guard let old, let doc = try await doc(at: relativePath, in: rootFolder(of: project).tree, emit) else {
                guard try holds(old, at: relativePath, in: rootFolder(of: project).tree) else { throw SyncError.changedMeanwhile }
                return try await send()
            }
            let now = Data(doc.text.utf8), new = now == old ? data : try await merging(now)
            guard let text = String(data: new, encoding: .utf8) else {
                throw SyncError.refused("“\(relativePath)” is no longer text in UTF-8, so Leaf can't send it to Overleaf's document.")
            }
            guard let op = doc.operation(to: text) else {
                throw SyncError.refused("Overleaf can't take in a character you added to “\(relativePath)”, such as 𝔸 or an emoji. Write it as a command, and the file goes up.")
            }
            guard !op.isEmpty else { return }
            // The ack only says that it is queued.
            let ack = try await emit([("applyOtUpdate", [doc.id, ["doc": doc.id, "op": op, "v": doc.version] as [String: Any]])])[0]
            if let error = ack.first, !(error is NSNull) {
                throw SyncError.refused("Overleaf did not accept the changes to “\(relativePath)”: \((error as? [String: Any])?["message"] ?? error)")
            }
            try await applied(doc.id)
        }
    }

    func move(_ move: FileMove) async throws {
        let tree = try await withRealtime { project, _, _ in try rootFolder(of: project).tree }
        let to = move.to.split(separator: "/")
        guard let address = entity(at: move.from, in: tree)?.address else { throw SyncError.refused("Overleaf has no “\(move.from)”") }

        var folder: [String: Any]? = tree, target = tree["_id"] as? String
        for name in to.dropLast() {
            folder = named(name, folder?["folders"])
            if let there = folder?["_id"] as? String { target = there; continue }
            let made = try await postJSON("/project/\(projectId)/folder", ["name": String(name), "parent_folder_id": target ?? ""])
            target = (try? JSONSerialization.jsonObject(with: made) as? [String: Any])?["_id"] as? String
        }
        guard let place = target else { throw SyncError.refused("Overleaf did not make the folder for “\(move.to)”") }
        _ = try await postJSON("\(address)/move", ["folder_id": place])
        Self.cacheLock.withLock {                    // the moved files' versions go with them, for `holds`
            Self.fileVersions[projectId] = Self.fileVersions[projectId].map { versions in
                Dictionary(versions.map { (move.moved($0.key) ?? $0.key, $0.value) }, uniquingKeysWith: { _, new in new })
            }
        }
    }

    func delete(_ files: [(path: String, seen: Seen)], folders: [String]) async throws -> Set<String> {
        let gone = try await withRealtime { project, emit, _ in
            let tree = try rootFolder(of: project).tree
            var gone = Set<String>()
            for (path, seen) in files {
                if let address = entity(at: path, in: tree)?.address {
                    if case .exactly(let old) = seen {
                        let doc = try await self.doc(at: path, in: tree, emit)
                        guard doc.map({ Data($0.text.utf8) == old }) ?? holds(old, at: path, in: tree) else { continue }
                    }
                    _ = try await change(request(address, method: "DELETE"))
                }
                gone.insert(path)
            }
            return gone
        }
        // Looked at afresh: someone may have added a file to one of them, which would go with it.
        guard !folders.isEmpty else { return gone }
        let tree = try await withRealtime { project, _, _ in try rootFolder(of: project).tree }
        func isEmpty(_ folder: [String: Any]) -> Bool {
            func list(_ kind: String) -> [[String: Any]] { folder[kind] as? [[String: Any]] ?? [] }
            return list("docs").isEmpty && list("fileRefs").isEmpty && list("folders").allSatisfy(isEmpty)
        }
        var taken: [String] = []
        for folder in folders where !taken.contains(where: { folder.hasPrefix($0 + "/") }) {
            guard let found = entity(at: folder, in: tree), isEmpty(found.entry) else { continue }
            _ = try await change(request(found.address, method: "DELETE"))
            taken.append(folder)
        }
        return gone
    }

    /// The text document at `path` as it is now, if there is one.
    private func doc(at path: String, in tree: [String: Any], _ emit: Emit) async throws -> OverleafDoc? {
        guard let found = entity(at: path, in: tree), found.kind == "doc" else { return nil }
        return try await liveDocs([(path, found.id)], emit)[0]
    }

    /// Whether what is at `path`, no text document, is as it was: the file of the last download, or with `old` nil, nothing.
    private func holds(_ old: Data?, at path: String, in tree: [String: Any]) -> Bool {
        let found = entity(at: path, in: tree)
        guard old != nil else { return found == nil }
        guard let found, found.kind == "file" else { return false }
        return Self.version(found.entry) == Self.cacheLock.withLock { Self.fileVersions[projectId]?[path] }
    }

    /// The "doc", "file" or "folder" at `path` in the tree, and the address it is moved and deleted by.
    private func entity(at path: String, in tree: [String: Any]) -> (kind: String, id: String, entry: [String: Any], address: String)? {
        let parts = path.split(separator: "/")
        let holder = parts.dropLast().reduce(tree as [String: Any]?) { named($1, $0?["folders"]) }
        guard let holder, let name = parts.last else { return nil }
        for (kind, list) in [("doc", "docs"), ("file", "fileRefs"), ("folder", "folders")] {
            if let entry = named(name, holder[list]), let id = entry["_id"] as? String {
                return (kind, id, entry, "/project/\(projectId)/\(kind)/\(id)")
            }
        }
        return nil
    }

    /// What tells one upload of a file that isn't a doc from the next: its entity id and its hash.
    private static func version(_ file: [String: Any]) -> String { "\(file["_id"] ?? "") \(file["hash"] ?? "")" }

    /// The entry called `name` in one of the lists of a folder in the tree.
    private func named(_ name: Substring, _ list: Any?) -> [String: Any]? { (list as? [[String: Any]])?.first { $0["name"] as? String == String(name) } }

    // MARK: Helpers

    /// POST `body` as JSON, as the editor's file tree does.
    private func postJSON(_ path: String, _ body: [String: String]) async throws -> Data {
        var r = request(path, method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await change(r)
    }

    /// POST a multipart form as Overleaf's own uploader sends it: `fields`, then one file as
    /// "qqfile". Overleaf answers JSON with "success": true; anything else throws `failure` with the
    /// answer's start.
    private func postForm(_ path: String, fields: [(String, String)], file: (name: String, type: String, data: Data),
                          failure: String) async throws -> [String: Any] {
        let boundary = "LeafBoundary-\(UUID().uuidString)"
        var body = Data()
        func append(_ s: String) { body.append(Data(s.utf8)) }
        for (k, v) in fields {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n")
        }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"qqfile\"; filename=\"\(file.name)\"\r\n")
        append("Content-Type: \(file.type)\r\n\r\n")
        body.append(file.data)
        append("\r\n--\(boundary)--\r\n")

        var r = request(path, method: "POST")
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.httpBody = body
        let resp = try await change(r)
        guard let json = try? JSONSerialization.jsonObject(with: resp) as? [String: Any],
              json["success"] as? Bool == true else {
            throw SyncError.remote("\(failure): \(String(decoding: resp.prefix(200), as: UTF8.self))")
        }
        return json
    }

    /// Send a request that changes something, with the `csrfToken`. What is to be deleted may be gone
    /// already (404). A 403 may mean the token has changed, so then once more with a new one.
    private func change(_ r: URLRequest) async throws -> Data {
        var r = r
        r.setValue(try await csrfToken(), forHTTPHeaderField: "X-Csrf-Token")
        let fine: Set<Int> = r.httpMethod == "DELETE" ? [404] : []
        let (data, http) = try await sendFull(r, allowing: fine.union([403]))
        guard http.statusCode == 403 else { return data }
        r.setValue(try await csrfToken(fresh: true), forHTTPHeaderField: "X-Csrf-Token")
        return try await sendFull(r, allowing: fine).0
    }

    /// The token Overleaf's pages carry in <meta name="ol-csrfToken">, required on every change. It belongs to
    /// the sign-in, so it is read once: Overleaf's server lets an account open a project 15 times a minute.
    private func csrfToken(fresh: Bool = false) async throws -> String {
        if !fresh, let token = Self.cacheLock.withLock({ Self.csrfTokens[sessionCookie] }) { return token }
        let html = String(decoding: try await send(request("/project" + (projectId.isEmpty ? "" : "/\(projectId)"))), as: UTF8.self)
        let re = try! NSRegularExpression(pattern: #"name="ol-csrfToken"\s+content="([^"]+)""#)
        guard let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else {
            throw SyncError.remote("Could not find Overleaf's CSRF token")
        }
        let token = String(html[r])
        Self.cacheLock.withLock { Self.csrfTokens[sessionCookie] = token }
        return token
    }

    // MARK: Root folder (real-time channel)

    private static let cacheLock = NSLock()
    private static var csrfTokens: [String: String] = [:]                // by session
    private static var rootFolderCache: [String: String] = [:]
    /// Each project's files that aren't docs, by path, with their `version` at the last download.
    private static var fileVersions: [String: [String: String]] = [:]

    /// The project's root folder id: from Sync Settings, else from the real-time channel.
    func rootFolder() async throws -> String {
        if let id = rootFolderId?.trimmingCharacters(in: .whitespaces), !id.isEmpty { return id }
        if let id = Self.cacheLock.withLock({ Self.rootFolderCache[projectId] }) { return id }
        return try await withRealtime { project, _, _ in try rootFolder(of: project).id }
    }

    /// The root folder of a joined project's file tree, with its id remembered for uploads.
    private func rootFolder(of project: [String: Any]) throws -> (id: String, tree: [String: Any]) {
        guard let root = (project["rootFolder"] as? [[String: Any]])?.first,
              let id = root["_id"] as? String, !id.isEmpty else {
            throw SyncError.remote("Overleaf's project data has no root folder")
        }
        Self.cacheLock.withLock { Self.rootFolderCache[projectId] = id }
        return (id, root)
    }

    /// Every doc's current text, keyed by path, read the way the editor reads it ("joinDoc"), and the
    /// other files' hashes (`Snapshot.gitHash`).
    ///
    /// The zip download comes from Overleaf's stored copy, which lags the live document while
    /// someone has it open in the browser: edits stay in the real-time layer until it flushes,
    /// minutes later or when the last editor leaves. Reading through joinDoc gets those edits
    /// too, so Leaf neither misses them nor uploads over them.
    private func live() async throws -> (docs: [String: String], files: [String: String]) {
        try await withRealtime { project, emit, _ in
            let root = try rootFolder(of: project).tree
            var docs: [(path: String, id: String)] = [], versions: [String: String] = [:], files: [String: String] = [:]
            func walk(_ folder: [String: Any], _ prefix: String) {
                for d in folder["docs"] as? [[String: Any]] ?? [] {
                    if let id = d["_id"] as? String, let name = d["name"] as? String { docs.append((prefix + name, id)) }
                }
                for f in folder["fileRefs"] as? [[String: Any]] ?? [] {
                    guard let name = f["name"] as? String else { continue }
                    versions[prefix + name] = Self.version(f)
                    files[prefix + name] = f["hash"] as? String ?? ""
                }
                for f in folder["folders"] as? [[String: Any]] ?? [] {
                    if let name = f["name"] as? String { walk(f, prefix + name + "/") }
                }
            }
            walk(root, "")
            Self.cacheLock.withLock { Self.fileVersions[projectId] = versions }
            let texts = try await liveDocs(docs, emit).map(\.text)
            return (Dictionary(zip(docs.map(\.path), texts), uniquingKeysWith: { _, new in new }), files)
        }
    }

    /// Documents as they are now, asked for all at once.
    private func liveDocs(_ docs: [(path: String, id: String)], _ emit: Emit) async throws -> [OverleafDoc] {
        // Announcing history-ot support is required: without it the server refuses documents in that form.
        let acks = try await emit(docs.map { ("joinDoc", [$0.id, ["supportsHistoryOT": true]]) })
        return try zip(docs, acks).map { doc, ack in
            if let err = ack.first, !(err is NSNull) {
                throw SyncError.remote("Overleaf would not open \(doc.path) for reading: \(err)")
            }
            guard let live = OverleafDoc(id: doc.id, ack: ack) else {
                throw SyncError.remote("Overleaf sent \(doc.path) in an unexpected form")
            }
            return live
        }
    }

    /// Emits events, each with its arguments, and answers with their acks.
    typealias Emit = ([(String, [Any])]) async throws -> [[Any]]
    /// Waits until the server has made the edit sent to a document, by its id.
    typealias Applied = (String) async throws -> Void

    /// Join the project the way the editor does (socket.io 0.9, xhr-polling), run `body` with
    /// the project object, a function that emits events and waits for their acks, and one that waits
    /// for an edit to be made, then disconnect.
    ///
    /// handshake  GET  /socket.io/1/?projectId=…&t=…           → "sid:heartbeat:close:transports"
    /// poll       GET  /socket.io/1/xhr-polling/{sid}?…        → packets "type:id:endpoint:data",
    ///                 several framed as U+FFFD len U+FFFD packet …
    /// emit       POST the same URL, body 5:N+::{"name":…,"args":[…]}  → ack packet 6:::N+[…], or 6:::N
    /// edit       emit "applyOtUpdate" [doc id, {doc, op, v}]  → "otUpdateApplied" {doc, v} once it is made
    ///                 (someone else's edit has an "op" too), or "otUpdateError"
    /// The server says 5:::{"name":"connectionAccepted"} and, given projectId in the handshake,
    /// 5:::{"name":"joinProjectResponse","args":[{"project":{…}}]}. Servers that do not join on
    /// their own are sent "joinProject" and answer with the ack [err, project, …].
    func withRealtime<T>(_ body: ([String: Any], Emit, Applied) async throws -> T)
        async throws -> T {
        var affinity: [String: String] = [:]                 // load-balancer cookies the channel hands out
        func req(_ path: String, method: String = "GET", body: String? = nil) -> URLRequest {
            var r = request(path, method: method, extraCookies: affinity)
            r.setValue(host.appendingPathComponent("project/\(projectId)").absoluteString, forHTTPHeaderField: "Referer")
            if let body {
                r.httpBody = Data(body.utf8)
                r.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
            return r
        }
        func call(_ r: URLRequest) async throws -> String {
            let (data, http) = try await sendFull(r)
            let fields = http.allHeaderFields.reduce(into: [String: String]()) { d, kv in
                if let k = kv.key as? String, let v = kv.value as? String { d[k] = v }
            }
            for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: http.url ?? host)
            where c.name != OverleafSession.cookieName { affinity[c.name] = c.value }
            return String(decoding: data, as: UTF8.self)
        }
        func stamp() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

        let hello = try await call(req("/socket.io/1/?projectId=\(projectId)&t=\(stamp())"))
        let sid = String(hello.prefix { $0 != ":" })
        guard !sid.isEmpty, hello.contains("xhr-polling") else {
            throw SyncError.remote("Unexpected answer from Overleaf's real-time server: \(hello.prefix(100))")
        }
        let channel = "/socket.io/1/xhr-polling/\(sid)?projectId=\(projectId)"

        var accepted = false, quiet = false                  // quiet: the last poll brought no event
        var project: [String: Any]?
        var acks: [Int: [Any]] = [:]
        var made: Set<String> = []                           // docs whose edit from here the server has made
        var nextId = 1

        /// One long poll (≤ ~20 s); records what arrived.
        func poll() async throws {
            let batch = try await call(req(channel + "&t=\(stamp())"))
            quiet = true
            for packet in Self.packets(batch) {
                let parts = packet.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
                guard let type = parts.first else { continue }
                let data = parts.count == 4 ? String(parts[3]) : ""
                switch type {
                case "5":
                    quiet = false
                    guard let ev = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                          let name = ev["name"] as? String else { continue }
                    let args = ev["args"] as? [Any] ?? []
                    switch name {
                    case "connectionAccepted": accepted = true
                    case "joinProjectResponse":
                        if let p = (args.first as? [String: Any])?["project"] as? [String: Any] { project = p }
                    case "otUpdateApplied":
                        if let edit = args.first as? [String: Any], edit["op"] == nil, let doc = edit["doc"] as? String { made.insert(doc) }
                    case "otUpdateError":
                        throw SyncError.remote("Overleaf could not make a change: \(args.first ?? "?")")
                    case "connectionRejected":
                        let why = ((args.first as? [String: Any])?["message"] as? String) ?? "\(args)"
                        if why.lowercased().contains("auth") || why.lowercased().contains("login") { throw SyncError.authExpired }
                        if why.lowercased().contains("rate-limit") { throw SyncError.rateLimited }
                        throw SyncError.remote("Overleaf's real-time server refused the connection: \(why)")
                    default: continue                          // other people's edits etc.
                    }
                case "6":                                      // ack "N+[…]"
                    let digits = data.prefix { $0.isNumber }
                    guard let id = Int(digits) else { continue }
                    let answer = Data(data.dropFirst(digits.count + 1).utf8)                    // none: nothing to say
                    acks[id] = (try? JSONSerialization.jsonObject(with: answer) as? [Any]) ?? []
                case "2":                                      // heartbeat: answer it
                    _ = try? await call(req(channel + "&t=\(stamp())", method: "POST", body: "2::"))
                case "7":
                    throw SyncError.remote("Overleaf's real-time server reported an error: \(data)")
                case "0":
                    throw SyncError.remote("Overleaf's real-time server closed the connection")
                default: continue
                }
            }
        }

        /// Polls until `done`, for a minute at most: others' edits may come in any number meanwhile.
        func poll(until done: () -> Bool, _ what: String) async throws {
            let end = Date().addingTimeInterval(60)
            while !done() {
                guard Date() < end else { throw SyncError.remote("Overleaf's real-time server did not \(what)") }
                try await poll()
            }
        }

        func emit(_ events: [(String, [Any])]) async throws -> [[Any]] {
            guard !events.isEmpty else { return [] }
            let ids = nextId..<(nextId + events.count)
            nextId = ids.upperBound
            // Side by side, a few at a time. One POST could carry them all, but the frames around them (see
            // `packets`) don't survive the server reading the body in pieces that split a U+FFFD.
            var posts = try zip(ids, events).map { id, event in
                let json = try JSONSerialization.data(withJSONObject: ["name": event.0, "args": event.1])
                return req(channel + "&t=\(stamp())", method: "POST", body: "5:\(id)+::" + String(decoding: json, as: UTF8.self))
            }[...]
            try await withThrowingTaskGroup(of: Void.self) { group in
                func next() { if let post = posts.popFirst() { group.addTask { _ = try await send(post) } } }
                for _ in 0..<6 { next() }
                while try await group.next() != nil { next() }
            }
            for id in ids { try await poll(until: { acks[id] != nil }, "answer \(events[id - ids.lowerBound].0)") }
            return ids.map { acks.removeValue(forKey: $0) ?? [] }
        }

        func applied(_ doc: String) async throws {
            try await poll(until: { made.contains(doc) }, "confirm a change")
            made.remove(doc)
        }

        func join() async throws -> [String: Any] {
            try await poll(until: { project != nil || (accepted && quiet) }, "send the project's file tree")
            if let project { return project }
            // It did not join on its own.
            let r = try await emit([("joinProject", [["project_id": projectId]])])[0]
            if r.count > 1, let p = r[1] as? [String: Any] { return p }
            throw SyncError.remote("Overleaf refused to open the project: \(r.first.map { "\($0)" } ?? "?")")
        }

        let outcome: Result<T, Error>
        do { outcome = .success(try await body(try await join(), emit, applied)) } catch { outcome = .failure(error) }
        _ = try? await call(req(channel + "&t=\(stamp())", method: "POST", body: "0::"))   // disconnect
        return try outcome.get()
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

// MARK: - Project list and download (for "Open from Overleaf…")

struct OverleafProject: Identifiable, Hashable {
    let id: String
    let name: String
    let lastUpdated: Date?
}

extension OverleafWebBackend {
    /// Your Overleaf projects. Tries the JSON endpoint the dashboard uses (GUESS: GET /user/projects
    /// → {"projects":[{"_id","name",…}]}), then the JSON the dashboard page embeds in
    /// <meta name="ol-prefetchedProjectsBlob" content="…"> (GUESS).
    static func listProjects(cookie: String) async throws -> [OverleafProject] {
        let b = OverleafWebBackend(projectId: "", sessionCookie: cookie, rootFolderId: nil)
        if let data = try? await b.send(b.request("/user/projects")),
           let list = parseProjects(data), !list.isEmpty {
            return list
        }
        let html = String(decoding: try await b.send(b.request("/project")), as: UTF8.self)
        let re = try! NSRegularExpression(pattern: #"name="ol-prefetchedProjectsBlob"[^>]*content="([^"]*)""#)
        guard let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else {
            throw SyncError.remote("Couldn't read your project list from Overleaf.")
        }
        let json = String(html[r])
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
        guard let list = parseProjects(Data(json.utf8)) else {
            throw SyncError.remote("Overleaf's project list was in an unexpected format.")
        }
        return list
    }

    /// Create a project from a zip, as the dashboard's "Upload Project" does:
    /// POST /project/new/upload, multipart "name" + "qqfile" → {"success":true,"project_id":…}.
    /// Overleaf unpacks the zip into the root folder (descending into a lone top-level folder)
    /// and picks the main document itself. It names the project after that document's \title, so
    /// POST /project/{id}/rename {"newProjectName":…} follows. Returns the new project's id, and its name,
    /// which is Overleaf's choice if it refuses this one.
    static func createProject(name: String, zip: URL, cookie: String) async throws -> (id: String, name: String) {
        let b = OverleafWebBackend(projectId: "", sessionCookie: cookie, rootFolderId: nil)
        let file = name.replacingOccurrences(of: "\"", with: "'") + ".zip"
        let json = try await b.postForm("/project/new/upload", fields: [("name", file)],
                                        file: (file, "application/zip", try Data(contentsOf: zip)),
                                        failure: "Overleaf did not create the project")
        guard let id = json["project_id"] as? String, !id.isEmpty else {
            throw SyncError.remote("Overleaf did not create the project: it named no project.")
        }
        do {
            _ = try await b.postJSON("/project/\(id)/rename", ["newProjectName": name])
            return (id, name)
        } catch {                                                  // the project is there all the same
            return (id, (try? await listProjects(cookie: cookie))?.first { $0.id == id }?.name ?? name)
        }
    }

    private static func parseProjects(_ data: Data) -> [OverleafProject]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["projects"] as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return arr.compactMap { p in
            guard let id = (p["_id"] ?? p["id"]) as? String, let name = p["name"] as? String else { return nil }
            if p["archived"] as? Bool == true || p["trashed"] as? Bool == true { return nil }
            let date = (p["lastUpdated"] as? String).flatMap { iso.date(from: $0) }
            return OverleafProject(id: id, name: name, lastUpdated: date)
        }
        .sorted { ($0.lastUpdated ?? .distantPast) > ($1.lastUpdated ?? .distantPast) }
    }
}

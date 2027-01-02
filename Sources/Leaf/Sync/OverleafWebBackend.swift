import Foundation

/// UNOFFICIAL adapter for Overleaf's web app: works on every plan, and is what live editing needs.
///
/// It calls the same HTTP endpoints the Overleaf editor uses, authenticated with the
/// `overleaf_session2` cookie copied from your browser. Overleaf does not document these
/// endpoints and may change them; using them may go against Overleaf's terms.
///
///   read     : text docs by their live text via joinDoc, which answers in either of Overleaf's two
///              document forms, see `OverleafDoc`. The tree gives other files' git hashes; one that
///              isn't the same here: GET /project/{id}/file/{entity id}
///   csrf     : GET  /project/{id}  → <meta name="ol-csrfToken" content="…">, once per session
///   edit     : a text doc that is there is changed by "applyOtUpdate", as typing in the editor is
///   upload   : any other file, and a new one: POST /project/{id}/upload?folder_id={rootFolderId}  multipart field "qqfile",
///              plus "relativePath" for files in sub-folders; same name overwrites
///   history  : POST /project/{id}/flush, then GET /project/{id}/latest/history  → `ProjectHistory`
///   tree     : the editor's real-time channel (`OverleafChannel`) hands it out, with every id
///   move     : POST /project/{id}/{doc|file|folder}/{entity id}/move  {"folder_id":…}, ids from that tree
///   rename   : POST /project/{id}/{doc|file|folder}/{entity id}/rename  {"name":…}
///   folder   : POST /project/{id}/folder  {"name":…,"parent_folder_id":…}  → {"_id":…}
///   delete   : DELETE /project/{id}/{doc|file|folder}/{entity id}
///
/// The root folder id can be set in Sync Settings; otherwise it comes from the real-time
/// channel.
struct OverleafWebBackend: SyncBackend {
    let projectId: String
    let sessionCookie: String
    let rootFolderId: String?
    var host = OverleafSession.server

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
    func request(_ path: String, method: String = "GET", extraCookies: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: host)!)
        r.httpMethod = method
        let cookies = ["\(OverleafSession.cookieName)=\(sessionCookie)"] + extraCookies.map { "\($0.key)=\($0.value)" }
        r.setValue(cookies.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        return r
    }

    /// A WebSocket at the same address as `r`, not open yet.
    func socket(_ r: URLRequest) -> URLSessionWebSocketTask {
        var r = r, at = URLComponents(url: r.url!, resolvingAgainstBaseURL: true)!
        at.scheme = at.scheme == "http" ? "ws" : "wss"
        r.url = at.url
        r.setValue(host.absoluteString, forHTTPHeaderField: "Origin")
        r.timeoutInterval = 120                     // the server says something at least every minute or so
        let task = Self.session.webSocketTask(with: r)
        task.maximumMessageSize = 64 << 20          // a message holds a whole text, and the default is 1 MB
        task.resume()
        return task
    }

    func send(_ r: URLRequest) async throws -> Data { try await sendFull(r).0 }

    /// `allowing`: statuses to answer with as they are, for the caller to deal with.
    func sendFull(_ r: URLRequest, allowing: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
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
        if http.statusCode >= 500 { throw SyncError.remote("Overleaf is having trouble (HTTP \(http.statusCode)).") }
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
        let (docs, files) = try await live(here)
        var same: [String: Data] = [:]
        for (path, file) in files {
            guard let here, let data = try? Data(contentsOf: here.root.appendingPathComponent(path)),
                  Snapshot.gitHash(data) == file.hash else { continue }
            same[path] = data
        }
        let missing = files.keys.filter { same[$0] == nil && here?.outputs.contains($0) != true }.sorted()
        for (path, data) in same { try data.write(creatingFolderTo: dir.appendingPathComponent(path)) }
        for (path, text) in docs { try Data(text.utf8).write(creatingFolderTo: dir.appendingPathComponent(path)) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (i, path) in missing.enumerated() {
                if i >= 10 { try await group.next() }       // as many at a time as Overleaf's editor asks for
                group.addTask { try await fetch(files[path]!).write(creatingFolderTo: dir.appendingPathComponent(path)) }
            }
            try await group.waitForAll()
        }
        return missing
    }

    /// What a file that isn't a doc holds.
    private func fetch(_ file: RemoteFiles.Entry) async throws -> Data {
        let (data, http) = try await sendFull(request(address(file)), allowing: [404])
        guard http.statusCode != 404 else { throw SyncError.changedMeanwhile }       // deleted or replaced since
        guard file.hash.isEmpty || Snapshot.gitHash(data) == file.hash else { throw SyncError.remote("“\(file.name)” didn't arrive whole from Overleaf") }
        return data
    }

    /// All that an upload needs is fetched before the file is looked at again, so that hardly any time
    /// is left between the look and the upload. A text document there is edited, not uploaded over, so
    /// what others type in that time stays too.
    func upload(_ files: [Upload], merging: Merging) async throws {
        for file in files { try await upload(file, merging) }
    }

    private func upload(_ file: Upload, _ merging: Merging) async throws {
        let relativePath = file.path, data = file.data
        _ = try await csrfToken()
        let name = (relativePath as NSString).lastPathComponent
        var fields = [("name", name)]
        if relativePath.contains("/") { fields.append(("relativePath", relativePath)) }
        // The editor's uploader answers {"success":true,"entity_id":…}.
        func send(_ data: Data, _ channel: OverleafChannel) async throws {
            let folder = try await rootFolder(channel)
            _ = try await postForm("/project/\(projectId)/upload?folder_id=\(folder)", fields: fields,
                                   file: (name, "application/octet-stream", data),
                                   failure: "Overleaf did not accept \(relativePath)")
        }
        try await withRealtime { channel in
            guard case .exactly(let old) = file.seen else { return try await send(data, channel) }
            guard let old, let doc = try await doc(at: relativePath, channel) else {
                guard holds(old, at: relativePath, in: await channel.files) else { throw SyncError.changedMeanwhile }
                guard old != nil || file.asFile || !RareCharacters.areIn(data, of: relativePath) else { throw SyncError.uneditable(path: relativePath) }
                return try await send(data, channel)
            }
            let now = Data(doc.text.utf8), new = now == old ? data : try await merging(relativePath, now)
            guard let text = String(data: new, encoding: .utf8) else {
                throw SyncError.refused("“\(relativePath)” is no longer text in UTF-8, so Leaf can't send it to Overleaf's document.")
            }
            let tracker = try await channel.tracker()
            guard let op = doc.operation(to: text, tracker) else {
                guard file.asFile else { throw SyncError.uneditable(path: relativePath) }
                return try await send(new, channel)             // a file takes the document's place
            }
            if !op.isEmpty, let error = try await channel.edit(doc, op, tracker) {
                throw SyncError.refused("Overleaf did not accept the changes to “\(relativePath)”: \((error as? [String: Any])?["message"] ?? error)")
            }
        }
    }

    func move(_ move: FileMove) async throws {
        try await withRealtime { channel in
            let files = await channel.files
            guard let entry = files.entry(at: move.from), let name = move.to.split(separator: "/").last else { throw SyncError.refused("Overleaf has no “\(move.from)”") }
            if !move.isRename {
                var target = files.root, path = ""
                for name in move.to.split(separator: "/").dropLast() {
                    path += (path.isEmpty ? "" : "/") + name
                    if let there = files.entry(at: path) { target = there.id; continue }
                    let made = try await postJSON("/project/\(projectId)/folder", ["name": String(name), "parent_folder_id": target ?? ""])
                    target = (try? JSONSerialization.jsonObject(with: made) as? [String: Any])?["_id"] as? String
                }
                guard let place = target else { throw SyncError.refused("Overleaf did not make the folder for “\(move.to)”") }
                _ = try await postJSON("\(address(entry))/move", ["folder_id": place])
            }
            if name != entry.name { _ = try await postJSON("\(address(entry))/rename", ["name": String(name)]) }
            await channel.hear { $0.entry(at: move.to)?.id == entry.id }
        }
        Self.cacheLock.withLock {                    // the moved files' versions go with them, for `holds`
            Self.fileVersions[projectId] = Self.fileVersions[projectId].map { versions in
                Dictionary(versions.map { (move.moved($0.key) ?? $0.key, $0.value) }, uniquingKeysWith: { _, new in new })
            }
        }
    }

    func delete(_ files: [(path: String, seen: Seen)], folders: [String]) async throws -> Set<String> {
        try await withRealtime { channel in
            var gone = Set<String>()
            for (path, seen) in files {
                let files = await channel.files
                if let entry = files.entry(at: path) {
                    if case .exactly(let old) = seen {
                        let doc = try await self.doc(at: path, channel)
                        guard doc.map({ Data($0.text.utf8) == old }) ?? holds(old, at: path, in: files) else { continue }
                    }
                    try await remove(entry, channel)
                }
                gone.insert(path)
            }
            // The folders as they are now: someone may have added a file to one of them, which would go with it.
            for folder in folders {
                let files = await channel.files
                guard let entry = files.entry(at: folder), entry.kind == .folder, files.isEmpty(entry.id) else { continue }
                try await remove(entry, channel)
            }
            return gone
        }
    }

    /// Where the entry is moved, renamed and deleted.
    private func address(_ entry: RemoteFiles.Entry) -> String { "/project/\(projectId)/\(entry.kind.rawValue)/\(entry.id)" }

    private func remove(_ entry: RemoteFiles.Entry, _ channel: OverleafChannel) async throws {
        _ = try await change(request(address(entry), method: "DELETE"))
        await channel.removed(entry)
    }

    /// The text document at `path` as it is now, if there is one.
    private func doc(at path: String, _ channel: OverleafChannel) async throws -> OverleafDoc? {
        guard let entry = await channel.files.entry(at: path), entry.kind == .doc else { return nil }
        return try await channel.docs([(path, entry.id)]).first
    }

    /// Whether what is at `path`, no text document, is as it was: the file of the last download, or with `old` nil, nothing.
    private func holds(_ old: Data?, at path: String, in files: RemoteFiles) -> Bool {
        let found = files.entry(at: path)
        guard old != nil else { return found == nil }
        guard let found, found.kind == .file else { return false }
        return found.version == Self.cacheLock.withLock { Self.fileVersions[projectId]?[path] }
    }

    // MARK: Comments and tracked changes

    /// Ask for, or change, something beside the project's texts, at `path` within the project.
    func ask(_ path: String) async throws -> Any {
        try JSONSerialization.jsonObject(with: await send(request("/project/\(projectId)/\(path)")))
    }
    func tell(_ path: String, _ body: [String: Any] = [:], method: String = "POST") async throws {
        _ = try await postJSON("/project/\(projectId)/\(path)", body, method: method)
    }

    // MARK: Helpers

    /// POST `body` as JSON, as the editor's file tree does.
    private func postJSON(_ path: String, _ body: [String: Any], method: String = "POST") async throws -> Data {
        var r = request(path, method: method)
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

    // MARK: Real-time channel

    private static let cacheLock = NSLock()
    private static var csrfTokens: [String: String] = [:]                // by session
    private static var own: Set<String> = []                             // the public names of this app's connections
    /// Each project's files that aren't docs, by path, with their `version` at the last download.
    private static var fileVersions: [String: [String: String]] = [:]

    /// The project's root folder id: from Sync Settings, else from the real-time channel.
    private func rootFolder(_ channel: OverleafChannel) async throws -> String {
        if let id = rootFolderId?.trimmingCharacters(in: .whitespaces), !id.isEmpty { return id }
        guard let id = await channel.files.root else { throw SyncError.remote("Overleaf's project data has no root folder") }
        return id
    }

    /// Every doc's current text, keyed by path, read the way the editor reads it ("joinDoc"), and the
    /// other files.
    ///
    /// Overleaf's zip download comes from Overleaf's stored copy, which lags the live document while
    /// someone has it open in the browser: edits stay in the real-time layer until it flushes,
    /// minutes later or when the last editor leaves. Reading through joinDoc gets those edits
    /// too, so Leaf neither misses them nor uploads over them. Documents that are the same in `here` needn't be read.
    private func live(_ here: LocalCopy?) async throws -> (docs: [String: String], files: [String: RemoteFiles.Entry]) {
        try await withRealtime { channel in
            let all = await channel.files
            guard all.root != nil else { throw SyncError.remote("Overleaf's project data has no root folder") }
            let docs = all.files.filter { $0.value.kind == .doc }.map { (path: $0.key, id: $0.value.id) }
            let files = all.files.filter { $0.value.kind == .file }
            Self.cacheLock.withLock { Self.fileVersions[projectId] = files.mapValues(\.version) }
            let texts = try await channel.contents(docs) { path in here.flatMap { try? Data(contentsOf: $0.root.appendingPathComponent(path)) } }
            return (Dictionary(zip(docs.map(\.path), texts), uniquingKeysWith: { _, new in new }), files)
        }
    }

    /// The files' hashes as of this moment, as far as the project's history has them.
    func history() async throws -> [String: String]? {
        let limit = 8.0                                     // by then the documents could have been read
        var flush = request("/project/\(projectId)/flush", method: "POST"), latest = request("/project/\(projectId)/latest/history")
        flush.timeoutInterval = limit
        latest.timeoutInterval = limit
        _ = try await change(flush)
        return ProjectHistory.hashes(try await send(latest))
    }

    /// Run `body` with a connection to the project (see `OverleafChannel.enter`).
    private func withRealtime<T>(_ body: (OverleafChannel) async throws -> T) async throws -> T {
        let channel = try await OverleafChannel.enter(self)
        let outcome: Result<T, Error>
        do { outcome = .success(try await body(channel)) } catch { outcome = .failure(error) }
        await channel.leave()
        return try outcome.get()
    }

    /// Whether the connection `publicId` is or was one of this app's own: what it changed is no news, and it is no coauthor.
    static func isOwn(_ publicId: String) -> Bool { cacheLock.withLock { own.contains(publicId) } }
    static func claim(_ publicId: String) { cacheLock.withLock { _ = own.insert(publicId) } }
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

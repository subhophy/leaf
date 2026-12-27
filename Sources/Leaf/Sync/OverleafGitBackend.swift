import Foundation

/// Overleaf's own Git integration, for projects whose owner has a paid plan:
/// https://docs.overleaf.com/integrations-and-add-ons/git-integration-and-github-synchronization/git-integration
///
/// A project is a repository at git.overleaf.com/{id} with one branch and no forced pushes; the password is
/// a token made in Overleaf's account settings. Leaf keeps a bare copy of it beside its settings, outside the
/// project folder, whose files could otherwise tell git to run things. Commits are built from the files to send
/// alone, in an index of their own, on the version last fetched. If someone changed the project since, Overleaf
/// turns the push down and Leaf builds the commit again on what is there now, so nobody's edits are written over.
actor OverleafGitBackend: SyncBackend {
    nonisolated let displayName = "Overleaf (Git)"
    nonisolated var pace: SyncPace { .git }

    static let host = URL(string: "https://git.\(OverleafSession.domain)")!
    /// How often a push goes again because the project changed meanwhile, before the next sync takes over.
    private static let attempts = 5

    private let remote: String, token: String, repository: URL
    /// The branch, and the version last fetched or pushed; nil while the project has none.
    private var branch = "main", head: String?

    /// `root`: the project folder, as each has a copy of the repository to itself.
    /// nil if `projectId`, which comes with the folder, can't be one.
    init?(projectId: String, token: String, root: URL, host: URL = OverleafGitBackend.host) {
        guard !projectId.isEmpty, projectId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        remote = host.appendingPathComponent(projectId).absoluteString
        self.token = token
        let folder = Snapshot.hash(Data(root.standardizedFileURL.path.utf8)).prefix(16)
        repository = AppCopy.folder.appendingPathComponent("git/\(projectId)-\(folder)")
    }

    // MARK: SyncBackend

    @discardableResult
    func downloadSnapshot(into dir: URL, here: LocalCopy?) async throws -> [String] {
        try await fetch()
        guard let head else { return [] }
        try await withIndex(on: head) { index in
            _ = try await self.git(["-c", "core.symlinks=false", "checkout-index", "--all", "--force"], in: dir, index: index)
        }
        return []
    }

    func upload(_ files: [Upload], merging: Merging) async throws {
        var files = files
        let names = files.map { "“\(($0.path as NSString).lastPathComponent)”" }
        try await push(names.count == 1 ? "Update \(names[0])" : "Update \(names.count) files") { there in
            for i in files.indices {
                guard case .exactly(let old) = files[i].seen else { continue }
                let path = files[i].path, now = there[path]?.hash
                if now == old.map(Snapshot.gitHash) || now == Snapshot.gitHash(files[i].data) { continue }
                guard old != nil, let now, let text = try await self.text(now) else { throw SyncError.changedMeanwhile }
                files[i] = Upload(path: path, data: try await merging(path, text), seen: .exactly(text))
            }
            return Change(put: files.map { ($0.path, $0.data) })
        }
    }

    func move(_ move: FileMove) async throws {
        try await push("\(move.isRename ? "Rename" : "Move") “\(move.from)” to “\(move.to)”") { there in
            let moved = there.compactMap { path, entry in move.moved(path).map { (from: path, to: $0, entry: entry) } }
            guard !moved.contains(where: { there[$0.to] != nil }) else { throw SyncError.refused("Overleaf already has “\(move.to)”") }
            return Change(remove: moved.map(\.from), link: moved.map { ($0.to, $0.entry) })
        }
    }

    /// Git knows no empty folders, so those of `folders` stay on Overleaf, empty.
    func delete(_ files: [(path: String, seen: Seen)], folders: [String]) async throws -> Set<String> {
        var gone = Set<String>()
        try await push("Delete \(files.count) file\(files.count == 1 ? "" : "s")") { there in
            gone = Set(files.filter { file in
                guard let entry = there[file.path], case .exactly(let old) = file.seen else { return true }
                return entry.hash == old.map(Snapshot.gitHash)
            }.map(\.path))
            return Change(remove: gone.filter { there[$0] != nil })
        }
        return gone
    }

    // MARK: Fetching

    /// A file in a version of the project: its mode and git's hash of its contents.
    private struct Entry { let mode: String, hash: String }

    private func fetch() async throws {
        guard await Self.isInstalled() else {
            throw SyncError.refused("Git isn't installed on this Mac. Run “xcode-select --install” in Terminal, then sync again.")
        }
        let r: ShellResult
        do {
            try await prepare()
            r = await run(["fetch", "--quiet", "--prune", "--no-tags", "origin"])
            if let error = Self.trouble(r) { throw error }
            if !r.ok, let why = Self.said(r) { throw SyncError.refused("Overleaf's Git integration says: \(why)") }
            guard r.ok else { throw failure(r) }
            let refs = try await git(["for-each-ref", "--format=%(refname:lstrip=3) %(objectname)", "refs/remotes/origin"])
                .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }.filter { $0.count == 2 }
            // One branch: "main", or "master" in older projects.
            let found = refs.first { $0[0] == "main" } ?? refs.first { $0[0] == "master" } ?? refs.first
            branch = found?[0] ?? "main"
            head = found?[1]
        } catch let error as LocalTrouble {
            // The copy is only that: with something wrong in it (a crash while writing, say), the next sync starts a new one.
            try? FileManager.default.removeItem(at: repository)
            throw SyncError.remote("Git: \(error.why)")
        }
    }

    private func prepare() async throws {
        if repository.appendingPathComponent("HEAD").isFolderOnDisk == nil {
            try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
            try await git(["init", "--quiet", "--bare"])
            var values = URLResourceValues(), url = repository
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
        // Files come out as they are, whatever the project's .gitattributes or your git settings say.
        try Data("* -text -eol -ident -filter -working-tree-encoding\n".utf8)
            .write(creatingFolderTo: repository.appendingPathComponent("info/attributes"))
    }

    private func entries(_ version: String?) async throws -> [String: Entry] {
        guard let version else { return [:] }
        let lines = try await git(["ls-tree", "-r", "-z", version]).split(separator: "\0")
        return Dictionary(lines.compactMap { line in                     // "<mode> <type> <hash>\t<path>"
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            let info = line[..<tab].split(separator: " ")
            guard info.count == 3 else { return nil }
            return (String(line[line.index(after: tab)...]), Entry(mode: String(info[0]), hash: String(info[2])))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// A file's contents, if they are text in UTF-8.
    private func text(_ hash: String) async throws -> Data? {
        let r = await run(["cat-file", "blob", hash])
        guard r.ok else { throw failure(r) }
        let data = Data(r.stdout.utf8)
        return Snapshot.gitHash(data) == hash ? data : nil
    }

    // MARK: Pushing

    /// What a commit does to the version it is built on.
    private struct Change {
        var remove: [String] = []
        var put: [(path: String, data: Data)] = []
        var link: [(path: String, entry: Entry)] = []
    }

    /// Send the change that `make` answers with for the files there now. It is asked again if the project changed meanwhile.
    private func push(_ message: String, _ make: ([String: Entry]) async throws -> Change) async throws {
        for _ in 0..<Self.attempts {
            let base = head
            guard let commit = try await commit(message, try await make(entries(base)), on: base) else { return }
            let r = await run(["push", "--porcelain", "origin", "\(commit):refs/heads/\(branch)"])
            if r.ok { head = commit; return }
            if let error = Self.trouble(r) { throw error }
            try await fetch()
            if head == base { throw SyncError.refused("Overleaf did not accept the changes: \(Self.said(r) ?? failure(r).why)") }
        }
        throw SyncError.changedMeanwhile
    }

    /// The commit's hash; nil if it would change nothing.
    private func commit(_ message: String, _ change: Change, on base: String?) async throws -> String? {
        let fm = FileManager.default, scratch = fm.scratchFolder("commit")
        defer { try? fm.removeItem(at: scratch) }
        var link = change.link
        if !change.put.isEmpty {
            let names = change.put.indices.map(String.init)
            for (name, file) in zip(names, change.put) { try file.data.write(to: scratch.appendingPathComponent(name)) }
            let hashes = try await git(["hash-object", "-w", "--no-filters"] + names, in: scratch).split(separator: "\n")
            link += zip(change.put, hashes).map { ($0.path, Entry(mode: "100644", hash: String($1))) }
        }
        let tree = try await withIndex(on: base) { index in
            if !change.remove.isEmpty { try await self.git(["update-index", "--force-remove", "--"] + change.remove, in: scratch, index: index) }
            if !link.isEmpty {
                try await self.git(["update-index", "--add", "--replace"]
                    + link.flatMap { ["--cacheinfo", "\($0.entry.mode),\($0.entry.hash),\($0.path)"] }, in: scratch, index: index)
            }
            return try await self.git(["write-tree"], index: index)
        }
        if let base, try await git(["rev-parse", "\(base)^{tree}"]) == tree { return nil }
        return try await git(["commit-tree", tree, "-m", message] + (base.map { ["-p", $0] } ?? []))
    }

    // MARK: Running git

    /// Something went wrong here, not on the way or on Overleaf.
    private struct LocalTrouble: Error { let why: String }

    private func withIndex<T>(on version: String?, _ body: (URL) async throws -> T) async throws -> T {
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("leaf-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        try await git(["read-tree", version ?? "--empty"], index: index)
        return try await body(index)
    }

    /// Run a command that needs no network. Answers with what it printed, without the last line break.
    @discardableResult
    private func git(_ args: [String], in dir: URL? = nil, index: URL? = nil) async throws -> String {
        let r = await run(args, in: dir, index: index)
        guard r.ok else { throw failure(r) }
        return r.stdout.hasSuffix("\n") ? String(r.stdout.dropLast()) : r.stdout
    }

    /// The token goes to git by its environment, which only your account can read, and never into a file or
    /// an argument. No one is asked for a password, and your Keychain isn't told this one.
    private func run(_ args: [String], in dir: URL? = nil, index: URL? = nil) async -> ShellResult {
        let settings = [
            "core.hooksPath=/dev/null", "core.quotePath=false",
            "remote.origin.url=\(remote)", "remote.origin.fetch=+refs/heads/*:refs/remotes/origin/*",
            "credential.helper=", #"credential.helper=!f() { printf 'username=git\npassword=%s\n' "$LEAF_GIT_TOKEN"; }; f"#,
            "http.lowSpeedLimit=1", "http.lowSpeedTime=60",
        ]
        var env = ["GIT_DIR": repository.path, "GIT_ASKPASS": "", "SSH_ASKPASS": "", "LC_ALL": "C", "LEAF_GIT_TOKEN": token]
        for who in ["AUTHOR", "COMMITTER"] { env["GIT_\(who)_NAME"] = "Leaf"; env["GIT_\(who)_EMAIL"] = "leaf@localhost" }
        if let dir { env["GIT_WORK_TREE"] = dir.path }
        if let index { env["GIT_INDEX_FILE"] = index.path }
        return await Shell.run("git", settings.flatMap { ["-c", $0] } + args, cwd: dir ?? FileManager.default.temporaryDirectory, env: env)
    }

    /// macOS has a stand-in for git that only offers to install it, in a window, each time it is run.
    private static func isInstalled() async -> Bool {
        guard let git = Shell.which("git") else { return false }
        guard git.path == "/usr/bin/git", Shell.which("xcode-select") != nil else { return true }
        return await Shell.run("xcode-select", ["-p"], cwd: FileManager.default.temporaryDirectory).ok
    }

    /// What kept git from getting through to the project; nil if that isn't the trouble.
    private static func trouble(_ r: ShellResult) -> SyncError? {
        guard !r.ok else { return nil }
        let text = r.stderr.lowercased()
        func says(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if says("authentication failed", "could not read username", "could not read password", "returned error: 401") { return .authExpired }
        if says("returned error: 429", "too many requests", "rate limit") { return .rateLimited }
        if says("returned error: 403", "returned error: 404", "repository not found") || text.contains("repository '") && text.contains("not found") {
            return .refused("Overleaf doesn't offer Git for this project. Its owner needs a paid plan, and the token must be from an account that can open it.")
        }
        if says("returned error: 5") { return .remote("Overleaf is having trouble. Leaf will try again.") }
        if says("could not resolve", "failed to connect", "couldn't connect", "timed out", "too slow", "unreachable", "unable to access",
                "rpc failed", "hung up", "early eof", "connection reset") { return .offline }
        return nil
    }

    /// What Overleaf had to say, in its own words.
    private static func said(_ r: ShellResult) -> String? {
        let lines = r.stderr.split(separator: "\n").compactMap { line -> String? in
            for start in ["remote:", "fatal: remote error:"] where line.hasPrefix(start) {
                return line.dropFirst(start.count).trimmingCharacters(in: .whitespaces)
            }
            return nil
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private func failure(_ r: ShellResult) -> LocalTrouble {
        LocalTrouble(why: r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " "))
    }
}

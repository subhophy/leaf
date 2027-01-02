import Foundation

/// Anything that can hold the "online" copy of a project.
///
/// The engine only needs four primitives: fetch a full snapshot, upload files, move one, and delete
/// the files you said yes to deleting. Any other file missing here comes back from the remote copy.
/// Swap implementations without touching the offline logic:
///   • `FolderBackend`        — mirrors to another folder; for testing the engine offline.
///   • `OverleafWebBackend`   — unofficial, uses your browser session (works on the free plan).
///   • `OverleafGitBackend`   — Overleaf's own Git integration (the project's owner needs a paid plan).
protocol SyncBackend: Sendable {
    var displayName: String { get }
    var pace: SyncPace { get }

    /// Write the complete current remote project into the empty directory `dir`. A file that is the same
    /// in the copy `here` may be taken from there instead of being fetched, and build output that isn't
    /// the same may be left out: what is there of it never matters. Answers with the files other
    /// than text that weren't the same and had to be fetched, for the log.
    @discardableResult
    func downloadSnapshot(into dir: URL, here: LocalCopy?) async throws -> [String]

    /// Create or overwrite files: one, or with `pace.together` all or none of several.
    /// Each is looked at again just before. Text someone changed there since it was `seen` goes to `merging`,
    /// which answers with what to send in place of `data`; any other change throws `SyncError.changedMeanwhile`.
    /// What someone types in a text while it is being sent must stay.
    func upload(_ files: [Upload], merging: Merging) async throws

    /// Move or rename a file or folder that is there to a place where nothing else is, making the folders it needs.
    func move(_ move: FileMove) async throws

    /// Delete files for good, and then those of `folders`, the outer ones first, that hold no file any more.
    /// Each file is looked at again just before, and stays if it isn't as it was `seen`. Answers with those
    /// that are gone, whoever deleted them.
    func delete(_ files: [(path: String, seen: Seen)], folders: [String]) async throws -> Set<String>
}

/// The project as it is on this Mac, with the paths of its build output.
struct LocalCopy {
    let root: URL
    let outputs: Set<String>
}

/// A file to send. `path` uses "/" separators, e.g. "chapters/intro.tex".
struct Upload {
    let path: String, data: Data, seen: Seen
    /// Put it there as a file if Overleaf's editor can't hold its characters (see `SyncError.uneditable`).
    var asFile = false
}

/// Joins what is online now at a path with the edits made here.
typealias Merging = @MainActor (_ path: String, _ now: Data) throws -> Data

/// How often an online copy may be asked, and how it takes files.
struct SyncPace {
    /// The shortest time from one sync's start to the next's, unless you ask for one.
    var interval: TimeInterval
    /// The shortest time between two uploads of build output; a newer PDF waits for the next slot.
    var outputInterval: TimeInterval
    /// All files of a sync go up at once, as one change.
    var together = false

    /// Overleaf's server lets an account join a project 45 times a minute; two copies of Leaf may be at it.
    static let files = SyncPace(interval: 8, outputInterval: 120)
    /// Overleaf limits automatic Git use without saying to how much, and keeps every PDF ever sent in the
    /// project's history, which it wants below 100 MB.
    static let git = SyncPace(interval: 30, outputInterval: 1800, together: true)
}

extension SyncBackend {
    var pace: SyncPace { .files }
}

/// What an upload may replace, or a deletion take away.
enum Seen {
    case anything
    /// Only what the sync read there; nil if there was no such file.
    case exactly(Data?)
}

enum SyncError: LocalizedError {
    case offline
    case authExpired
    case rateLimited
    case remote(String)
    /// The request itself was turned down: asking again wouldn't help.
    case refused(String)
    /// The file online isn't as it was when this sync read it. Nothing was sent.
    case changedMeanwhile
    /// The text brings characters Overleaf's editor can't hold (see `OverleafDoc.edits`). Nothing was sent.
    case uneditable(path: String)

    var errorDescription: String? {
        switch self {
        case .offline: return "No connection to Overleaf."
        case .authExpired: return "Overleaf didn't accept your sign-in or Git token. Sign in again, or paste a new token."
        case .rateLimited: return "Overleaf asked Leaf to slow down. Your edits are saved here and go up a little later."
        case .remote(let msg), .refused(let msg): return msg
        case .changedMeanwhile: return "The file was just changed on Overleaf."
        case .uneditable(let path): return "Overleaf's editor can't hold some characters in “\(path)”, such as emoji. It waits for you to choose how to send it."
        }
    }
}

/// Mirrors the project into another local folder. Useful to exercise conflicts and the
/// offline queue without touching Overleaf (`scripts/share-test.sh`).
struct FolderBackend: SyncBackend {
    let remoteRoot: URL
    /// Seconds each call takes, to act like a network (`-LeafFolderLatency 2` for scripted runs).
    var latency = UserDefaults.standard.double(forKey: "LeafFolderLatency")
    var displayName: String { "Folder: \(remoteRoot.lastPathComponent)" }

    private func wait() async { if latency > 0 { try? await Task.sleep(for: .seconds(latency)) } }

    /// A folder that isn't there (its disk is unplugged, say) is out of reach, not empty.
    private func reach() async throws {
        await wait()
        guard remoteRoot.isFolderOnDisk == true else { throw SyncError.offline }
    }

    @discardableResult
    func downloadSnapshot(into dir: URL, here: LocalCopy?) async throws -> [String] {
        try await reach()
        let files = Snapshot.listFiles(remoteRoot).filter { p in
            guard let here, here.outputs.contains(p) else { return true }
            return FileManager.default.contentsEqual(atPath: here.root.appendingPathComponent(p).path,
                                                     andPath: remoteRoot.appendingPathComponent(p).path)
        }
        try FileManager.default.copy(files, from: remoteRoot, to: dir)
        return []
    }

    func upload(_ files: [Upload], merging: Merging) async throws {
        try await reach()
        for upload in files {
            let file = remoteRoot.appendingPathComponent(upload.path), now = try? Data(contentsOf: file)
            var data = upload.data
            if case .exactly(let old) = upload.seen, now != old {
                guard old != nil, let now else { throw SyncError.changedMeanwhile }
                data = try await merging(upload.path, now)
            }
            try data.write(creatingFolderTo: file)
        }
    }

    func move(_ move: FileMove) async throws {
        try await reach()
        try FileManager.default.move(move, in: remoteRoot)
    }

    func delete(_ files: [(path: String, seen: Seen)], folders: [String]) async throws -> Set<String> {
        try await reach()
        let fm = FileManager.default
        var gone = Set<String>()
        for (path, seen) in files {
            let file = remoteRoot.appendingPathComponent(path)
            if file.isFolderOnDisk != nil {
                if case .exactly(let old) = seen, try Data(contentsOf: file) != old { continue }
                try fm.removeItem(at: file)
            }
            gone.insert(path)
        }
        for folder in folders.map({ remoteRoot.appendingPathComponent($0) }) where folder.isFolderOnDisk == true {
            let holdsFile = try fm.subpathsOfDirectory(atPath: folder.path)
                .contains { !$0.hasSuffix(".DS_Store") && folder.appendingPathComponent($0).isFolderOnDisk == false }
            if !holdsFile { try fm.removeItem(at: folder) }
        }
        return gone
    }
}

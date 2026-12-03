import Foundation

/// Anything that can hold the "online" copy of a project.
///
/// The engine only needs two primitives: fetch a full snapshot, and upload one file.
/// Swap implementations without touching the offline logic:
///   • `FolderBackend`        — mirrors to another folder; for testing the engine offline.
///   • `OverleafWebBackend`   — unofficial, uses your browser session (works on the free plan).
///   • A Git backend can be added later if you move to a plan with Overleaf's Git bridge.
protocol SyncBackend: Sendable {
    var displayName: String { get }

    /// Write the complete current remote project into the empty directory `dir`.
    func downloadSnapshot(into dir: URL) async throws

    /// Create or overwrite one file. `relativePath` uses "/" separators, e.g. "chapters/intro.tex".
    func upload(relativePath: String, data: Data) async throws

    /// Delete one file remotely. Backends that can't should throw `SyncError.unsupported`.
    func delete(relativePath: String) async throws
}

enum SyncError: LocalizedError {
    case offline
    case authExpired
    case rateLimited
    case unsupported(String)
    case remote(String)

    var errorDescription: String? {
        switch self {
        case .offline: return "No connection to Overleaf."
        case .authExpired: return "Your Overleaf session has expired. Paste a fresh session cookie in Sync Settings."
        case .rateLimited: return "Overleaf is rate-limiting requests. Sync paused; try Sync Now later."
        case .unsupported(let what): return "Not supported yet: \(what)."
        case .remote(let msg): return msg
        }
    }
}

/// Mirrors the project into another local folder. Useful to exercise conflicts and the
/// offline queue without touching Overleaf (point two Leaf windows at it).
struct FolderBackend: SyncBackend {
    let remoteRoot: URL
    /// Seconds each call takes, to act like a network (`-LeafFolderLatency 2` for scripted runs).
    var latency = UserDefaults.standard.double(forKey: "LeafFolderLatency")
    var displayName: String { "Folder: \(remoteRoot.lastPathComponent)" }

    private func wait() async { if latency > 0 { try? await Task.sleep(for: .seconds(latency)) } }

    func downloadSnapshot(into dir: URL) async throws {
        await wait()
        let fm = FileManager.default
        for rel in Snapshot.listFiles(remoteRoot) {
            let dst = dir.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: remoteRoot.appendingPathComponent(rel), to: dst)
        }
    }

    func upload(relativePath: String, data: Data) async throws {
        await wait()
        let dst = remoteRoot.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: dst, options: .atomic)
    }

    func delete(relativePath: String) async throws {
        try FileManager.default.removeItem(at: remoteRoot.appendingPathComponent(relativePath))
    }
}

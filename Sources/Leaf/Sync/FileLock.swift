import Foundation

/// A lock between copies of Leaf working in one project folder: `flock` on `.leaf/<name>.lock`.
/// macOS lets go of it when the holder quits or crashes, so a lock is never left behind. Where
/// a folder can't be locked (it is read-only, or its disk has no locks), everyone gets the lock.
final class FileLock {
    private var file: Int32
    private(set) var isHeld = true

    /// The lock, if no one else holds it.
    init?(_ name: String, root: URL) {
        let url = LeafFolder.url(root, name + ".lock")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let file = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)      // a TeX run never inherits it
        if file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { close(file); return nil }
        self.file = file          // only now: `deinit` would close a refused lock's again, by then perhaps another file's
    }

    func release() {
        if file >= 0 { close(file) }
        file = -1
        isHeld = false
    }

    deinit { release() }

    /// The lock, once it is free; nil if the task is cancelled first.
    static func wait(_ name: String, root: URL) async -> FileLock? {
        while !Task.isCancelled {
            if let lock = FileLock(name, root: root) { return lock }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

extension LeafFolder {
    /// Run `body`, which reads files of the project and writes them by what it read, while no other
    /// copy of Leaf does so. It must be brief and never nested; a copy that hangs in its own is
    /// waited for two seconds at most.
    static func exclusively<T>(_ root: URL, _ body: () throws -> T) rethrows -> T {
        let patience = Date().addingTimeInterval(2)
        var lock = FileLock("files", root: root)
        while lock == nil, Date() < patience {
            usleep(2_000)
            lock = FileLock("files", root: root)
        }
        defer { lock?.release() }
        return try body()
    }
}

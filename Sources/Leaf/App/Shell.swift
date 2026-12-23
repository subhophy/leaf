import Foundation

/// Result of running an external command.
struct ShellResult {
    let status: Int32
    let stdout: String
    let stderr: String
    var ok: Bool { status == 0 }
    var combined: String { stdout + (stderr.isEmpty ? "" : "\n" + stderr) }
}

enum Shell {
    /// GUI apps launched from Finder do not inherit the login shell's PATH,
    /// so we add the usual places of MacTeX, Homebrew, MacPorts and TinyTeX explicitly.
    static let searchPath: String = {
        let extra = [
            "/Library/TeX/texbin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/local/bin",
            NSHomeDirectory() + "/Library/TinyTeX/bin/universal-darwin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        let inherited = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":").map(String.init) ?? []
        var seen = Set<String>()
        return (extra + inherited).filter { seen.insert($0).inserted }.joined(separator: ":")
    }()

    /// Locate an executable on `searchPath`.
    static func which(_ name: String) -> URL? {
        for dir in searchPath.split(separator: ":") {
            let url = URL(fileURLWithPath: String(dir)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    /// Run `tool args…` in `cwd`, off the main thread. `background`: at low priority, so it never
    /// competes with typing or a typeset. Cancelling the task stops the process. `reading` takes
    /// what it prints piece by piece, as it comes, for output too long to keep (`stdout` is then empty).
    static func run(_ tool: String,
                    _ args: [String],
                    cwd: URL,
                    env: [String: String] = [:],
                    background: Bool = false,
                    reading: (@Sendable (Data) -> Void)? = nil) async -> ShellResult {
        let p = Process()
        p.qualityOfService = background ? .utility : .userInitiated
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                DispatchQueue.global(qos: background ? .utility : .userInitiated).async {
                    cont.resume(returning: run(p, tool, args, cwd: cwd, env: env, reading: reading))
                }
            }
        } onCancel: {
            if p.isRunning { p.terminate() }
        }
    }

    private static func run(_ p: Process, _ tool: String, _ args: [String], cwd: URL, env: [String: String],
                            reading: (@Sendable (Data) -> Void)?) -> ShellResult {
        guard let exe = which(tool) else {
            return ShellResult(status: 127, stdout: "", stderr: "\(tool): not found on PATH (\(searchPath))")
        }
        p.executableURL = exe
        p.arguments = args
        p.currentDirectoryURL = cwd
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = searchPath
        environment["GIT_TERMINAL_PROMPT"] = "0"   // never block on a password prompt
        for (k, v) in env { environment[k] = v }
        p.environment = environment

        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        // Drain pipes concurrently so a chatty process (latexmk!) cannot deadlock on a full buffer.
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            if let reading {
                while case let piece = out.fileHandleForReading.availableData, !piece.isEmpty { reading(piece) }
            } else { outData = out.fileHandleForReading.readDataToEndOfFile() }
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        do {
            try p.run()
        } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            group.wait()
            return ShellResult(status: -1, stdout: "", stderr: error.localizedDescription)
        }
        p.waitUntilExit()
        group.wait()
        return ShellResult(status: p.terminationStatus,
                           stdout: String(decoding: outData, as: UTF8.self),
                           stderr: String(decoding: errData, as: UTF8.self))
    }
}

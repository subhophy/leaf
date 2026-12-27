// Checks syncing by Git (`OverleafGitBackend`) against a repository in a scratch folder in place of Overleaf.
//   swiftc -o /tmp/gitcheck scripts/gitcheck/main.swift Sources/Leaf/Sync/{OverleafGitBackend,SyncBackend,Snapshot,OverleafSession}.swift Sources/Leaf/App/{Shell,FileNode,FileMoves}.swift Sources/Leaf/TeX/TeXText.swift && /tmp/gitcheck
import Foundation

let fm = FileManager.default
let root = fm.scratchFolder("gitcheck")
var failures = 0
func check(_ what: String, _ ok: Bool) { print(ok ? "ok    " : "FAILED", what); if !ok { failures += 1 } }

@discardableResult
func git(_ args: String..., in folder: String) async -> String {
    let dir = root.appendingPathComponent(folder)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let r = await Shell.run("git", ["-c", "user.name=Coauthor", "-c", "user.email=coauthor@localhost", "-c", "core.autocrlf=false"] + args, cwd: dir)
    if !r.ok { print("git \(args.joined(separator: " ")): \(r.stderr)") }
    return r.stdout
}
func online(_ path: String) async -> String { await git("show", "main:\(path)", in: "server/p1") }
func files() async -> [String] { await git("ls-tree", "-r", "--name-only", "main", in: "server/p1").split(separator: "\n").map(String.init) }

/// A coauthor's edit, made in the browser meanwhile.
func coauthor(_ path: String, _ text: String) async {
    await git("pull", "-q", "origin", "main", in: "coauthor")
    try! Data(text.utf8).write(creatingFolderTo: root.appendingPathComponent("coauthor/\(path)"))
    await git("add", "-A", in: "coauthor")
    await git("commit", "-q", "-m", "x", in: "coauthor")
    await git("push", "-q", "origin", "HEAD:main", in: "coauthor")
}

await git("init", "-q", "--bare", "-b", "main", in: "server/p1")
await git("init", "-q", "-b", "main", in: "coauthor")
try! Data("* -text\n".utf8).write(creatingFolderTo: root.appendingPathComponent("coauthor/.git/info/attributes"))
await git("remote", "add", "origin", root.appendingPathComponent("server/p1").path, in: "coauthor")
await git("commit", "-q", "--allow-empty", "-m", "x", in: "coauthor")
await git("push", "-q", "origin", "HEAD:main", in: "coauthor")
await coauthor("main.tex", "one\r\ntwo\n")
await coauthor(".gitattributes", "* text eol=lf\n")

let backend = OverleafGitBackend(projectId: "p1", token: "secret", root: root, host: root.appendingPathComponent("server"))!
func fetched() async throws -> URL {
    let dir = root.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try await backend.downloadSnapshot(into: dir, here: nil)
    return dir
}
func send(_ files: [String: String], over seen: [String: String] = [:], merging: @escaping Merging = { _, now in now }) async throws {
    try await backend.upload(files.sorted { $0.key < $1.key }.map { path, text in
        Upload(path: path, data: Data(text.utf8), seen: .exactly(seen[path].map { Data($0.utf8) }))
    }, merging: merging)
}

do {
    let main = "one\r\ntwo\n"
    var copy = try await fetched()
    check("files come as they are, whatever .gitattributes says", (try? Data(contentsOf: copy.appendingPathComponent("main.tex"))) == Data(main.utf8))

    let before = await git("rev-list", "--count", "main", in: "server/p1")
    try await send(["a, b.tex": "a", "in/ψ.tex": "psi"])
    let (a, psi, after) = (await online("a, b.tex"), await online("in/ψ.tex"), await git("rev-list", "--count", "main", in: "server/p1"))
    check("files go up together, in one commit", a == "a" && psi == "psi" && Int(after.dropLast())! == Int(before.dropLast())! + 1)

    await coauthor("other.tex", "theirs")
    try await send(["a, b.tex": "aa"], over: ["a, b.tex": "a"])
    let (mine, theirs) = (await online("a, b.tex"), await online("other.tex"))
    check("a coauthor's edit elsewhere stays", mine == "aa" && theirs == "theirs")

    await coauthor("main.tex", "one\r\ntwo\nthree\n")
    try await send(["main.tex": "zero\none\r\ntwo\n"], over: ["main.tex": main]) { _, now in Data("zero\n".utf8) + now }
    let merged = await online("main.tex")
    check("one in the same file is merged", merged == "zero\none\r\ntwo\nthree\n")

    await coauthor("new.tex", "theirs")
    do { try await send(["new.tex": "mine"]); check("a new file never replaces theirs", false) }
    catch SyncError.changedMeanwhile { check("a new file never replaces theirs", await online("new.tex") == "theirs") }

    copy = try await fetched()
    try await backend.move(FileMove(from: "in", to: "chapters/one"))
    let moved = await files()
    check("a folder moves", moved.contains { $0.contains("chapters/one/") } && !moved.contains { $0.contains("in/") })
    try await backend.move(FileMove(from: "other.tex", to: "Other.tex"))
    let renamed = await files()
    check("a new name that differs only in case arrives", renamed.contains("Other.tex") && !renamed.contains("other.tex"))
    try await backend.move(FileMove(from: "Other.tex", to: "other.tex"))
    await coauthor("other.tex", "edited")
    let gone = try await backend.delete([("other.tex", .exactly(Data("theirs".utf8))), ("a, b.tex", .exactly(Data("aa".utf8)))], folders: [])
    let left = await files()
    check("a file edited there since isn't deleted", gone == ["a, b.tex"] && left.contains("other.tex") && !left.contains("a, b.tex"))
} catch { check("no error: \(error)", false) }

check("an id that leads elsewhere is refused", OverleafGitBackend(projectId: "../p1", token: "", root: root) == nil)
try? fm.removeItem(at: root)
try? fm.removeItem(at: AppCopy.folder)                 // this check's own, named "no bundle"
print(failures == 0 ? "passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)

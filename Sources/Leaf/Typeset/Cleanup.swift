import Foundation

/// Code Cleanup: finds the code of a project that never reaches its PDF, and proves it can go.
///
/// TeX says what it used (`CleanupTrace`); what it didn't, nothing in the project needs to be able
/// to miss. The proof is the PDF: without a set of pieces, a copy of the project must typeset without
/// an error, settled (its cross-references and bibliography made anew), into the same PDF. A set
/// that fails is halved until the pieces that matter are out of it (delta debugging, after Zeller and
/// Hildebrandt, 2002). Everything runs in a copy, at low priority; cancelling the task stops it.
struct Cleanup: Sendable {
    /// Code that can go, in the order of the kinds, then of the files.
    var items: [CleanupItem] = []
    var clashes: [CommandClash] = []
    /// Documents that don't typeset by themselves: what they read is left alone.
    var skipped: [String] = []
    /// Those that do, the main one first.
    var documents: [String] = []
    /// The sources all of this was read from.
    var sources = CleanupSources([:])

    enum Failure: Error, Equatable {
        /// The main document has errors: there is no right PDF to compare with.
        case doesNotTypeset(String)
        /// The PDF differs without the chosen pieces.
        case changesPDF
    }

    /// The project's sources as they are on disk.
    static func read(_ root: URL) -> [String: String] {
        var texts: [String: String] = [:]
        for file in Snapshot.listFiles(root) where CleanupSources.extensions.contains((file as NSString).pathExtension.lowercased()) {
            texts[file] = String(textFile: root.appendingPathComponent(file))
        }
        return texts
    }

    /// Look through the project in `root`, whose main document is `main`.
    static func find(in root: URL, main: String, engine: TeXEngine) async throws -> Cleanup {
        let sources = CleanupSources(read(root))
        let documents = [main] + sources.documents.filter { $0 != main && ($0 as NSString).pathExtension.lowercased() == "tex" }
        let bench = try await CleanupBench(root: root, documents: documents, engine: engine)
        defer { bench.close() }
        guard bench.documents.first?.file == main else { throw Failure.doesNotTypeset(main) }
        let traces = await bench.traces()
        try Task.checkCancellation()
        var found = Cleanup(skipped: documents.filter { d in !bench.documents.contains { $0.file == d } },
                            documents: bench.documents.map(\.file), sources: sources)
        let candidates = Self.candidates(sources, Array(zip(traces, bench.documents.map(\.read))), kept: bench.kept, documents: documents, files: Snapshot.listFiles(root),
                                         outputs: BuildOutputs.paths(root))
        found.items = try await prove(candidates, sources, on: bench)
        found.clashes = traces.first.map { CommandClash.all(in: $0, sources) } ?? []
        return found
    }

    /// Whether exactly `chosen` can go: a part of what can go together need not.
    static func check(_ chosen: [CleanupItem], of found: Cleanup, in root: URL, engine: TeXEngine) async throws {
        let bench = try await CleanupBench(root: root, documents: found.documents, engine: engine)
        defer { bench.close() }
        guard bench.documents.count == found.documents.count else { throw Failure.changesPDF }
        let isExact = chosen.allSatisfy(\.isExact)
        guard let same = await bench.compare(found.sources.edits(without: chosen)), same == .bytes || !isExact else { throw Failure.changesPDF }
    }

    // MARK: What TeX didn't use

    private static func candidates(_ sources: CleanupSources, _ passes: [(trace: CleanupTrace, read: Set<String>)], kept: Set<String>,
                                   documents: [String], files: [String], outputs: Set<String>) -> [CleanupItem] {
        func all(_ part: ((trace: CleanupTrace, read: Set<String>)) -> Set<String>) -> Set<String> { passes.reduce(into: []) { $0.formUnion(part($1)) } }
        let used = all(\.trace.used), fixed = all(\.trace.fixed), read = all(\.read)
        let citesAll = sources.texts.values.contains { $0.contains("\\nocite{*}") }
        let here = sources.items.filter { !kept.contains($0.file) && read.contains($0.file) }
        let definitions = here.filter { item in
            guard item.kind == .command || item.kind == .environment, !used.contains(item.name) else { return false }
            // TeX expands no symbol or length, so its trace can't tell: such a name counts as used if written.
            return !fixed.contains(item.name) || !sources.writes(item.name, outside: [item])
        }
        // A package is needed if a document that loads it writes a command that came with it.
        let packages = here.filter { $0.kind == .package }
        var needed: Set<CleanupItem.ID> = []
        for (trace, read) in passes {
            let loaded = Dictionary(grouping: packages.filter { read.contains($0.file) }, by: \.name), names = Set(loaded.keys)
            for name in trace.makers.keys where sources.writes(name, outside: definitions) {
                if let package = trace.package(of: name, among: names) { needed.formUnion(loaded[package]!.map(\.id)) }
            }
        }
        var spare: [CleanupItem] = []
        for (k, item) in packages.enumerated() {
            // Loaded before, in every document that reads this file.
            let twin = packages[..<k].first { p in
                p.name == item.name && passes.allSatisfy { !$0.read.contains(item.file) || $0.read.contains(p.file) }
            }
            guard twin != nil || !needed.contains(item.id) else { continue }
            var item = item
            if let twin { item.reason = .repeated(file: twin.file, line: twin.line) }
            spare.append(item)
        }
        let keys = here.filter { item in
            (item.kind == .label || item.kind == .reference && !citesAll) && !sources.mentions(item.name)
        }
        let ownPDFs = Set(documents.map { ($0 as NSString).deletingPathExtension + ".pdf" }).union(outputs)
        let unread = files.filter { file in
            CleanupSources.readable.contains((file as NSString).pathExtension.lowercased()) && !documents.contains(file)
                && !read.contains(file) && !kept.contains(file) && !ownPDFs.contains(file) && !sources.names(file: file)
        }.map { CleanupItem(kind: .file, name: $0, file: $0, range: NSRange(location: 0, length: 0), line: 0) }
        return sources.explain(definitions) + spare + keys + unread
    }

    // MARK: Proof

    private static func prove(_ candidates: [CleanupItem], _ sources: CleanupSources, on bench: CleanupBench) async throws -> [CleanupItem] {
        // Packages change most, so each is tried alone first; the rest seldom matters and goes at once.
        let packages = candidates.filter { $0.kind == .package }, rest = candidates.filter { $0.kind != .package }
        let groups = (rest.isEmpty ? [] : [rest]) + packages.map { [$0] }
        let alone = await bench.inParallel(groups) { group in await largest(group, with: [], sources, on: bench) }
        try Task.checkCancellation()
        // Then all together: first what leaves the PDF's bytes alone, then what only looks the same.
        let safe = alone.flatMap { $0 }
        let exact = await largest(safe.filter(\.isExact), with: [], sources, on: bench)
        let together = await largest(safe.filter { !$0.isExact }, with: exact, sources, on: bench)
        try Task.checkCancellation()
        let order = Dictionary(candidates.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (exact + together).sorted { ($0.kind.rawValue, order[$0.id] ?? 0) < ($1.kind.rawValue, order[$1.id] ?? 0) }
    }

    /// The pieces of `set` that can go along with `gone`, found by halving a set that can't.
    private static func largest(_ set: [CleanupItem], with gone: [CleanupItem], _ sources: CleanupSources, on bench: CleanupBench) async -> [CleanupItem] {
        guard !set.isEmpty, !Task.isCancelled else { return [] }
        if let same = await bench.compare(sources.edits(without: gone + set)) {
            // Several that only look the same: halve on, to know which of them do.
            if same == .bytes || set.count == 1 || set.contains(where: { !$0.isExact }) {
                return set.map { var item = $0; item.isExact = item.isExact && same == .bytes; return item }
            }
        } else if set.count == 1 { return [] }
        let half = set.count / 2
        let first = await largest(Array(set[..<half]), with: gone, sources, on: bench)
        return first + (await largest(Array(set[half...]), with: gone + first, sources, on: bench))
    }
}

/// A command that two sides define, without a word from TeX: the later one wins.
struct CommandClash: Identifiable, Hashable, Sendable {
    let name: String
    let winner: CleanupTrace.Source, loser: CleanupTrace.Source
    /// What the project gets, and what it would have had, as TeX prints them; empty if that says nothing.
    let now: String, was: String
    /// Where the project defines it last, or first writes it.
    let file: String, line: Int
    var id: String { name }

    /// The clashes over commands the project writes, in the order TeX met them.
    static func all(in trace: CleanupTrace, _ sources: CleanupSources) -> [CommandClash] {
        var found: [CommandClash] = []
        for change in trace.changes where !change.name.contains("@") && !trace.unsettled.contains(change.name) {
            let mine = sources.definitions[change.name] ?? []
            guard sources.writes(change.name, outside: mine.map(\.item)), isClash(change, mine, trace) else { continue }
            let place = mine.last.map { ($0.item.file, $0.item.line) } ?? sources.firstUse(of: change.name) ?? ("", 0)
            found.removeAll { $0.name == change.name }
            found.append(CommandClash(name: change.name, winner: change.to, loser: change.from,
                                      now: plain(change.new, of: change.name), was: plain(change.old, of: change.name), file: place.0, line: place.1))
        }
        return found
    }

    private static func isClash(_ change: CleanupTrace.Change, _ mine: [CleanupSources.Definition], _ trace: CleanupTrace) -> Bool {
        switch (change.from, change.to) {
        case (_, .project):
            // On purpose with \renewcommand, or when it builds on the old one.
            return mine.last?.how == .silent && !change.isExtension
        case (.latex, .package):
            return change.isLostSymbol && !change.isExtension        // improving on LaTeX is what packages are for
        case (.package(let a), .package(let b)):
            return a != b && !change.isExtension && !trace.isLoaded(a, with: b)
        case (.project, .package):
            return !change.isExtension
        case (_, .latex):
            return false
        }
    }

    /// A meaning worth showing: written out in full, and not by way of LaTeX's inner commands.
    private static func plain(_ meaning: String, of name: String) -> String {
        guard let arrow = meaning.range(of: "->"), !meaning.contains("\\ETC."), !meaning.contains("@"), !meaning.contains("\\__"),
              !meaning[arrow.upperBound...].contains("\\" + name + " ") else { return "" }
        return String(meaning[arrow.upperBound...]).trimmingCharacters(in: .whitespaces)
    }
}

/// A copy of the project to typeset without some of its code, and its documents' PDFs as they are.
final class CleanupBench: @unchecked Sendable {            // set up once, then only read
    /// Whether a PDF is the same file, or another whose pages look the same.
    enum Sameness { case bytes, look }

    struct Document {
        let file: String
        let pdf: Data
        let look: PDFLook?
        /// The project's files that TeX and its tools read for it.
        let read: Set<String>
    }

    private let copy: URL
    private let engine: TeXEngine
    private(set) var documents: [Document] = []
    /// The documents that don't typeset, and what they read: left as they are.
    private(set) var kept: Set<String> = []

    init(root: URL, documents files: [String], engine: TeXEngine) async throws {
        self.engine = engine
        copy = FileManager.default.temporaryDirectory.appendingPathComponent("leaf-cleanup-" + UUID().uuidString)
        try FileManager.default.copyItem(at: root, to: copy)
        for file in files {
            let pdf = await typeset(file, in: copy, anew: true)
            let read = Self.filesRead(for: file, in: copy)
            if let pdf { documents.append(Document(file: file, pdf: pdf, look: PDFLook(pdf), read: read)) } else { kept.formUnion(read.union([file])) }
            if Task.isCancelled { close(); throw CancellationError() }
        }
    }

    func close() { try? FileManager.default.removeItem(at: copy) }

    /// How the documents' PDFs compare with `edits` made; nil if one fails to typeset, or differs.
    func compare(_ edits: [String: String?]) async -> Sameness? {
        let fm = FileManager.default
        let trial = fm.temporaryDirectory.appendingPathComponent("leaf-cleanup-" + UUID().uuidString)
        defer { try? fm.removeItem(at: trial) }
        guard !Task.isCancelled, (try? fm.copyItem(at: copy, to: trial)) != nil else { return nil }
        for (file, text) in edits {
            let url = trial.appendingPathComponent(file)
            guard (try? text.map { try $0.write(textFile: url) } ?? fm.removeItem(at: url)) != nil else { return nil }
        }
        var same = Sameness.bytes
        for document in documents {
            guard let pdf = await typeset(document.file, in: trial) else { return nil }
            if pdf == document.pdf { continue }
            guard let look = document.look, look == PDFLook(pdf) else { return nil }
            same = .look
        }
        return same
    }

    /// `work` on each of `list`, a few at a time, in order.
    func inParallel<T: Sendable, R: Sendable>(_ list: [T], _ work: @escaping @Sendable (T) async -> R) async -> [R] {
        let width = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        return await withTaskGroup(of: (Int, R).self) { group in
            var results: [Int: R] = [:], next = 0
            func start() { if next < list.count { let k = next; next += 1; group.addTask { (k, await work(list[k])) } } }
            for _ in 0..<width { start() }
            for await (k, result) in group { results[k] = result; start() }
            return list.indices.compactMap { results[$0] }
        }
    }

    /// What TeX says it did, for each document.
    func traces() async -> [CleanupTrace] {
        await inParallel(documents.map(\.file)) { [copy, engine] file in
            let reader = CleanupTrace.Reader(), job = "leaf-trace-" + UUID().uuidString
            // The trace is long, and read as it comes: its copy in the log goes nowhere.
            let build = copy.appendingPathComponent(Compiler.buildDirName), stem = Self.stem(file)
            try? FileManager.default.createSymbolicLink(at: build.appendingPathComponent(job + ".log"), withDestinationURL: URL(fileURLWithPath: "/dev/null"))
            for ending in ["aux", "bbl"] {
                try? FileManager.default.copyItem(at: build.appendingPathComponent(stem + "." + ending), to: build.appendingPathComponent(job + "." + ending))
            }
            _ = await Shell.run(engine.rawValue, [engine == .xelatex ? "-no-pdf" : "-draftmode", "-interaction=nonstopmode",
                                                  "-output-directory=\(Compiler.buildDirName)", "-jobname=\(job)",
                                                  CleanupTrace.probe + "\\input{\(file)}"],
                                cwd: copy, env: Self.environment, background: true, reading: { reader.read($0) })
            return reader.finish()
        }
    }

    // MARK: Typesetting

    /// The same project gives the same bytes, wherever and whenever it is typeset.
    private static let environment = TeXLog.environment.merging(["SOURCE_DATE_EPOCH": "0", "FORCE_SOURCE_DATE": "1"]) { $1 }
    /// LuaTeX names each PDF by where it is made, unless told not to.
    private static let nameless = #"\ifdefined\directlua\pdfvariable suppressoptionalinfo 512 \fi "#

    private static func stem(_ file: String) -> String { ((file as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The PDF of `file`, settled; nil if TeX or one of its tools reports an error.
    private func typeset(_ file: String, in folder: URL, anew: Bool = false) async -> Data? {
        let pdf = Compiler.pdf(for: folder.appendingPathComponent(file), in: folder)
        let result = await Shell.run("latexmk", [engine.latexmkFlag] + (anew ? ["-g"] : []) + Compiler.latexmkSetup(folder)
            + ["-interaction=nonstopmode", "-halt-on-error", "-usepretex", "-pretex=" + Self.nameless, file],
                                     cwd: folder, env: Self.environment, background: true)
        return result.ok && !Task.isCancelled ? try? Data(contentsOf: pdf) : nil
    }

    /// The project's files that went into `file`'s PDF: what TeX read (`.fls`) and what its tools did (`.fdb_latexmk`).
    private static func filesRead(for file: String, in folder: URL) -> Set<String> {
        let build = folder.appendingPathComponent(Compiler.buildDirName).appendingPathComponent(stem(file))
        let read = (String(textFile: build.appendingPathExtension("fls")) ?? "").split(separator: "\n")
            .filter { $0.hasPrefix("INPUT ") }.map { String($0.dropFirst(6)) }
        let made = (String(textFile: build.appendingPathExtension("fdb_latexmk")) ?? "").split(separator: "\n")
            .compactMap { line in line.hasPrefix("  \"") ? line.dropFirst(3).split(separator: "\"").first.map(String.init) : nil }
        return Set((read + made).compactMap { path in
            (path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)).path(inside: folder)
        })
    }
}

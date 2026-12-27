import Foundation

/// What TeX itself did in one pass: every command it expanded on the pages, and which package
/// gave each command its meaning. Read from TeX's own trace, as it is printed.
struct CleanupTrace: Sendable {
    /// Where a command got its meaning.
    enum Source: Hashable, Sendable {
        case latex, project
        case package(String)
    }

    /// A command that had a meaning and was quietly given another.
    struct Change: Sendable {
        let name: String
        let from: Source, to: Source
        /// Both meanings, as TeX prints them.
        let old: String, new: String
        /// The new meaning uses the old one, which its maker kept under another name: it builds on it.
        let isExtension: Bool
        /// A single symbol before (`\div`, ÷), and no longer.
        var isLostSymbol: Bool { Self.isSymbol(old) && !Self.isSymbol(new) }
        static func isSymbol(_ meaning: String) -> Bool { meaning.hasPrefix("\\mathchar") || meaning.hasPrefix("\\Umathchar") }
    }

    /// The commands (and environments) TeX expanded from `\begin{document}` on.
    private(set) var used: Set<String> = []
    /// The commands that stand for something TeX doesn't expand (a symbol, a length): `used` never has them.
    private(set) var fixed: Set<String> = []
    /// Who gave each command the meaning it has as the document begins.
    private(set) var makers: [String: Source] = [:]
    /// The package or class each package was first loaded by; "" for one the project loads.
    private(set) var loaders: [String: String] = [:]
    private(set) var changes: [Change] = []
    /// Changed once more as the document began, by packages TeX doesn't name then.
    private(set) var unsettled: Set<String> = []

    /// Put before the document: TeX prints each new meaning in the preamble, then each command it expands.
    static let probe = #"\tracingonline=1 \tracingassigns=1 \tracinggroups=1 "#
        + #"\AddToHook{begindocument/before}{\def\LeafBegins{}}"#
        + #"\AddToHook{begindocument/end}{\tracingassigns=0 \tracinggroups=0 \tracingmacros=1 }"#

    /// The packages the project loads itself that `name`'s meaning came with.
    func package(of name: String, among loaded: Set<String>) -> String? {
        guard case .package(var package)? = makers[name] else { return nil }
        while !loaded.contains(package) {
            guard let loader = loaders[package], !loader.isEmpty else { return nil }
            package = loader
        }
        return package
    }

    /// Whether loading `a` loads `b`, directly or not, or the other way round.
    func isLoaded(_ a: String, with b: String) -> Bool {
        func leads(_ from: String, _ to: String) -> Bool {
            var package = from
            while let loader = loaders[package] { if loader == to { return true }; package = loader }
            return false
        }
        return leads(a, b) || leads(b, a)
    }

    // MARK: Reading the trace

    /// Takes the trace piece by piece; `finish` gives what it says.
    final class Reader: @unchecked Sendable {              // one pipe feeds it, then its one owner reads it
        private var trace = CleanupTrace()
        private var rest = Data()
        private var depth = 0, hasBegun = false
        /// The packages being loaded, innermost last; "" is the project.
        private var stack = [""]
        private var assignment: (name: String, old: String, isGlobal: Bool)?
        private var meanings: [String: (maker: Source, meaning: String)] = [:]
        /// The names each package gave each meaning, to tell a copy it kept.
        private var copies: [String: [String: Set<String>]] = [:]

        func read(_ data: Data) {
            rest.append(data)
            guard let end = rest.lastIndex(of: 10) else { return }
            rest[..<end].split(separator: 10).forEach(line)
            rest = Data(rest[rest.index(after: end)...])
        }

        func finish() -> CleanupTrace {
            if !rest.isEmpty { line(rest) }
            return trace
        }

        private func line(_ line: Data.SubSequence) {
            switch line.first {
            case 92: expansion(line)                         // \foo #1->…
            case 123: event(String(decoding: line, as: UTF8.self))     // {changing \foo=…}
            default: break
            }
        }

        private func expansion(_ line: Data.SubSequence) {
            let name = line.dropFirst().prefix { TeXChar.isLetter(UInt16($0)) }
            guard !name.isEmpty, line[name.endIndex...].firstRange(of: Data("->".utf8)) != nil else { return }
            trace.used.insert(String(decoding: name, as: UTF8.self))
        }

        private func event(_ line: String) {
            if line.hasPrefix("{into \\") {
                if let assignment, let (name, meaning) = Self.parts(line.dropFirst(6)), name == assignment.name {
                    assigned(name, old: assignment.old, new: meaning, isGlobal: assignment.isGlobal)
                }
                assignment = nil
            } else if line.hasPrefix("{changing \\"), let (name, meaning) = Self.parts(line.dropFirst(10)) {
                assignment = (name, meaning, false)
            } else if line.hasPrefix("{globally changing \\"), let (name, meaning) = Self.parts(line.dropFirst(19)) {
                assignment = (name, meaning, true)
            } else if line.hasPrefix("{entering ") {
                depth += 1
            } else if line.hasPrefix("{leaving ") {
                depth = max(0, depth - 1)
            }
        }

        /// `\foo=meaning}`: the name with what LaTeX adds to it (`\foo `, `\foo code`), and the meaning.
        private static func parts(_ s: Substring) -> (String, String)? {
            guard let equals = s.firstIndex(of: "=") else { return nil }
            let name = s[s.index(after: s.startIndex)..<equals]
            guard let first = name.utf16.first, TeXChar.isLetter(first) else { return nil }
            return (String(name), String(s[s.index(after: equals)...].dropLast()))
        }

        private func assigned(_ key: String, old: String, new: String, isGlobal: Bool) {
            if key == "@currname" { return load(new) }
            if key == "LeafBegins" { hasBegun = true; return }
            guard isGlobal || depth == 0 else { return }
            let package = stack.last!, isMeaning = { $0 != "undefined" && $0 != "\\relax" }
            // The command itself; `\foo ` and `\foo code` hold a robust one's real meaning.
            let name = String(key.prefix { $0 != " " })
            guard name.utf16.allSatisfy(TeXChar.isLetter) else { return }
            if meanings[key] == nil, isMeaning(old) { meanings[key] = (.latex, old) }
            guard isMeaning(new) else { return }
            defer { copies[package, default: [:]][new, default: []].insert(name) }
            let before = meanings[key]
            if hasBegun {
                if before != nil { trace.unsettled.insert(name) }
                return
            }
            let maker: Source = package.isEmpty ? .project : .package(package)
            trace.makers[name] = maker
            if new.contains("macro:") { trace.fixed.remove(name) } else { trace.fixed.insert(name) }
            guard let before, before.meaning != new else { return meanings[key] = (before?.maker ?? maker, new) }
            let kept = (copies[package]?[before.meaning] ?? []).subtracting([name])
            // TeX cuts a long meaning short: then a copy is taken as used, but for a symbol, which nothing builds on unseen.
            let isCut = new.contains("\\ETC.") && !Change.isSymbol(before.meaning)
            let change = Change(name: name, from: before.maker, to: maker, old: before.meaning, new: new,
                                isExtension: kept.contains { new.contains("\\" + $0 + " ") || isCut })
            trace.changes.append(change)
            // LaTeX's own command stays LaTeX's when a package improves it.
            let improves = before.maker == .latex && maker != .project && (!change.isLostSymbol || change.isExtension)
            meanings[key] = (improves ? .latex : maker, new)
        }

        /// LaTeX names the package it is reading in `\@currname`, and goes back to the one before.
        private func load(_ meaning: String) {
            let name = meaning.hasPrefix("macro:->") ? String(meaning.dropFirst(8)) : ""
            if let open = stack.firstIndex(of: name) { return stack.removeSubrange((open + 1)...) }
            if trace.loaders[name] == nil { trace.loaders[name] = stack.last! }
            stack.append(name)
        }
    }
}

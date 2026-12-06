import Combine
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// An issue's line as the editor has it now, with the lines around it, and a way to replace one.
struct IssueLine {
    /// 1-based, where the issue's line is now.
    let number: Int
    /// The number of the first of `lines`.
    let first: Int
    /// The issue's line, with up to four lines before it and three after.
    let lines: [String]
    /// Replaces a line (by number) with new text, as one undoable edit.
    let replace: (Int, String) -> Void

    var text: String { lines[number - first] }
    func text(at n: Int) -> String? { lines.indices.contains(n - first) ? lines[n - first] : nil }
}

/// Finds a fix for an issue, and offers only one that is known to work:
/// - a misspelt name (command, environment, label, citation key, file) becomes the name the
///   project knows that is a typo away (`NameFixes`);
/// - otherwise Apple Intelligence, on this Mac, proposes a few small edits of the lines around the
///   issue, and Leaf typesets a copy of the project with each until one makes the error go away
///   without adding another.
@MainActor
final class IssueAdvisor: ObservableObject {
    enum State: Equatable {
        case working
        /// Fixes to choose from, and whether Apple Intelligence found them.
        case found([IssueFix], byModel: Bool)
        case none
    }

    /// By issue and the lines around it, so an edited line is looked at afresh.
    @Published private(set) var states: [String: State] = [:]
    private let names: () async -> ProjectNames?
    private let typesets: (IssueFix, CompileIssue) async -> Bool

    /// `names`: what the project knows, from its last typeset. `typesets`: whether a copy of the
    /// project with the fix typesets without the issue and without any new error.
    init(names: @escaping () async -> ProjectNames?, typesets: @escaping (IssueFix, CompileIssue) async -> Bool) {
        self.names = names
        self.typesets = typesets
    }

    func state(_ issue: CompileIssue, _ line: IssueLine) -> State? { states[Self.key(issue, line)] }

    /// Forget every answer: the project was typeset again.
    func reset() { states = [:] }

    func advise(_ issue: CompileIssue, line: IssueLine) {
        let key = Self.key(issue, line)
        guard states[key] == nil else { return }
        states[key] = .working
        Task {
            if let names = await names() {
                let fixes = NameFixes.fixes(for: issue, line: line.text, number: line.number, names: names)
                if !fixes.isEmpty { states[key] = .found(fixes, byModel: false); return }
            }
            if issue.severity == .error {
                for fix in await Self.proposals(issue, line) where await typesets(fix, issue) {
                    states[key] = .found([fix], byModel: true)
                    return
                }
            }
            states[key] = State.none
        }
    }

    private static func key(_ issue: CompileIssue, _ line: IssueLine) -> String {
        issue.id + "\n" + line.lines.joined(separator: "\n")
    }

    // MARK: Apple Intelligence

    /// Apple Intelligence's edits, as fixes, keeping only small ones that keep every word: a fix
    /// adds or changes a few characters, and never removes the writer's text.
    private static func proposals(_ issue: CompileIssue, _ line: IssueLine) async -> [IssueFix] {
        #if canImport(FoundationModels)
        guard #available(macOS 26, *), SystemLanguageModel.default.isAvailable,
              let answers = try? await OnDevice.answer(prompt(issue, line)) else { return [] }
        var seen = Set<String>()
        return answers.compactMap { answer -> IssueFix? in
            let parts = answer.split(separator: "|", maxSplits: 1)
            guard parts.count == 2,
                  let n = Int(parts[0].replacingOccurrences(of: ">>>", with: "").trimmingCharacters(in: .whitespaces)),
                  let old = line.text(at: n) else { return nil }
            let new = old.prefix { $0 == " " || $0 == "\t" } + parts[1].trimmingCharacters(in: .whitespaces)
            guard new != old, seen.insert("\(n)|\(new)").inserted, isSmall(old, new) else { return nil }
            return IssueFix(number: n, line: new, label: "")
        }
        #else
        return []
        #endif
    }

    /// A few characters changed, and every word of the old line still there, in order, and still
    /// outside a comment.
    private static func isSmall(_ old: String, _ new: String) -> Bool {
        func code(_ s: String) -> String {
            var escaped = false
            for (i, c) in s.enumerated() {
                if c == "%" && !escaped { return String(s.prefix(i)) }
                escaped = c == "\\" && !escaped
            }
            return s
        }
        func keeps(_ old: String, in new: String) -> Bool {
            func words(_ s: String) -> [Substring] { s.split { !$0.isLetter && !$0.isNumber } }
            var rest = words(new)[...]
            for word in words(old) {
                guard let i = rest.firstIndex(of: word) else { return false }
                rest = rest[(i + 1)...]
            }
            return true
        }
        return keeps(old, in: new) && keeps(code(old), in: code(new)) && ProjectNames.distance(old, new) <= 12
    }

    /// What the model reads: the message, TeX's help, and the numbered lines around the issue, its
    /// line marked with >>> and the exact spot with ⟦ ⟧.
    private static func prompt(_ issue: CompileIssue, _ line: IssueLine) -> String {
        func clip(_ s: String) -> String { s.count > 400 ? String(s.prefix(400)) + "…" : s }
        let source = line.lines.enumerated().map { i, text -> String in
            let n = line.first + i
            guard n == line.number else { return "    \(n) | \(clip(text))" }
            var marked = text as NSString
            if let span = issue.span, let token = issue.token, NSMaxRange(span) <= marked.length,
               marked.substring(with: span) == token {
                marked = marked.replacingCharacters(in: span, with: "⟦\(token)⟧") as NSString
            }
            return ">>> \(n) | \(clip(marked as String))"
        }
        return """
            TeX error in \(issue.file): \(issue.message)
            \(issue.help.isEmpty ? "" : "TeX's help: \(issue.help)\n")
            Source:
            \(source.joined(separator: "\n"))
            """
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum OnDevice {
    static let instructions = """
        You fix LaTeX errors. You get TeX's error message, its help text, and numbered source lines. \
        The line TeX points at starts with >>>, and ⟦ ⟧ surround where TeX noticed the problem. The \
        actual mistake is often just before that spot, or on a line above: a missing $, a missing or \
        extra brace, a missing \\right, a & outside an alignment.
        """

    /// The answer's shape, built at run time: the @Generable macro needs Xcode's plugin.
    static func schema() throws -> GenerationSchema {
        let line = DynamicGenerationSchema(type: String.self)
        return try GenerationSchema(root: DynamicGenerationSchema(name: "Fixes", description: nil, properties: [
            .init(name: "lines", description: """
                Up to three different fixes, most likely first. Each is one source line, written as \
                its number, " | " and the corrected text, for example "12 | $x^2$ is small". Change \
                only a few characters, such as adding or removing a $, a brace or a \\right; never \
                remove or reword the text.
                """, schema: DynamicGenerationSchema(arrayOf: line, minimumElements: 1, maximumElements: 3)),
        ]), dependencies: [])
    }

    static func answer(_ prompt: String) async throws -> [String] {
        let session = LanguageModelSession(instructions: instructions)
        let r = try await session.respond(to: prompt, schema: schema(), options: GenerationOptions(sampling: .greedy))
        guard case .array(let lines) = try r.content.value(GeneratedContent.self, forProperty: "lines").kind else { return [] }
        return try lines.map { try $0.value(String.self) }
    }
}
#endif

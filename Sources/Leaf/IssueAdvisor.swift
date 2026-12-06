import Combine
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// An issue's line as the editor has it now, with the lines around it, and a way to replace it.
struct IssueLine {
    /// 1-based, where the line is now.
    let number: Int
    let text: String
    let before: [String]
    let after: [String]
    let replace: (String) -> Void
}

/// Explains a compile issue in plain words and suggests a corrected line, with Apple Intelligence
/// on this Mac. Nothing leaves the Mac. Where Apple Intelligence isn't available, the card shows
/// TeX's own help instead.
@MainActor
final class IssueAdvisor: ObservableObject {
    struct Advice: Equatable {
        let explanation: String
        /// The issue's line rewritten, if the model changed it.
        let fixedLine: String?
    }
    enum State: Equatable { case working, done(Advice), failed }

    /// By issue and line text, so an edited line is looked at afresh.
    @Published private(set) var states: [String: State] = [:]

    func state(_ issue: CompileIssue, _ line: IssueLine) -> State? { states[issue.id + "\n" + line.text] }

    private static var available: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }

    func advise(_ issue: CompileIssue, line: IssueLine) {
        let key = issue.id + "\n" + line.text
        guard Self.available, states[key] == nil else { return }
        states[key] = .working
        let prompt = Self.prompt(issue, line)
        Task {
            #if canImport(FoundationModels)
            if #available(macOS 26, *), let answer = try? await OnDevice.answer(prompt) {
                states[key] = .done(Advice(explanation: answer.explanation, fixedLine: Self.fix(answer.fixedLine, for: line.text)))
                return
            }
            #endif
            states[key] = .failed
        }
    }

    /// What the model reads: the message, TeX's help, and the lines around the issue, its line
    /// marked with >>> and the exact spot with ⟦ ⟧.
    private static func prompt(_ issue: CompileIssue, _ line: IssueLine) -> String {
        func clip(_ s: String) -> String { s.count > 400 ? String(s.prefix(400)) + "…" : s }
        var marked = line.text as NSString
        if let span = issue.span, let token = issue.token, NSMaxRange(span) <= marked.length,
           marked.substring(with: span) == token {
            marked = marked.replacingCharacters(in: span, with: "⟦\(token)⟧") as NSString
        }
        let first = line.number - line.before.count
        let source = line.before.enumerated().map { "    \(first + $0.offset) | \(clip($0.element))" }
            + [">>> \(line.number) | \(clip(marked as String))"]
            + line.after.enumerated().map { "    \(line.number + 1 + $0.offset) | \(clip($0.element))" }
        return """
            \(issue.severity == .error ? "Error" : "Warning") in \(issue.file): \(issue.message)
            \(issue.help.isEmpty ? "" : "TeX's help: \(issue.help)\n")
            Source:
            \(source.joined(separator: "\n"))
            """
    }

    /// The model's line as a fix, with the original's indentation; nil if it made no change.
    private static func fix(_ answer: String, for original: String) -> String? {
        let line = answer.replacingOccurrences(of: "⟦", with: "").replacingOccurrences(of: "⟧", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.contains("\n"), line != original.trimmingCharacters(in: .whitespaces) else { return nil }
        return original.prefix { $0 == " " || $0 == "\t" } + line
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum OnDevice {
    static let instructions = """
        You help a scientist fix a problem that TeX, LaTeX or BibTeX reported while typesetting \
        their document. You get the message, TeX's own help text when there is one, and the source \
        lines around the problem. The line TeX points at starts with >>>, and ⟦ ⟧ surround the exact \
        spot when it is known. TeX reports a problem where it noticed it, which can be after the \
        actual mistake: a missing $ or } earlier on the line or on a line above, for example.
        """

    /// The answer's shape, built at run time: the @Generable macro needs Xcode's plugin.
    static func schema() throws -> GenerationSchema {
        let text = DynamicGenerationSchema(type: String.self)
        return try GenerationSchema(root: DynamicGenerationSchema(name: "Advice", description: nil, properties: [
            .init(name: "explanation", description: "One or two short, plain sentences: what is wrong and how to fix it, naming the exact command, character or key. No Markdown.", schema: text),
            .init(name: "fixedLine", description: "The >>> line rewritten so the problem is gone, changing as little as possible and keeping all its text, without the line number, >>> or ⟦ ⟧. If that line is correct and the fix belongs elsewhere, or you are not sure, the line unchanged.", schema: text),
        ]), dependencies: [])
    }

    static func answer(_ prompt: String) async throws -> (explanation: String, fixedLine: String) {
        let session = LanguageModelSession(instructions: instructions)
        let r = try await session.respond(to: prompt, schema: schema(), options: GenerationOptions(sampling: .greedy))
        return (try r.content.value(String.self, forProperty: "explanation"),
                try r.content.value(String.self, forProperty: "fixedLine"))
    }
}
#endif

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

/// Who explains compile issues and suggests fixes (Settings ▸ Issues): Apple Intelligence on this
/// Mac, or Claude or ChatGPT through your own API key, kept in the Keychain.
enum IssueHelper: String, CaseIterable, Identifiable {
    case appleIntelligence, claude, chatGPT
    static let key = "issueHelper"
    static var current: IssueHelper {
        UserDefaults.standard.string(forKey: key).flatMap(IssueHelper.init) ?? .appleIntelligence
    }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .appleIntelligence: return "Apple Intelligence"
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        }
    }
    /// Who runs a cloud model; nil for the one on this Mac.
    var company: String? {
        switch self {
        case .appleIntelligence: return nil
        case .claude: return "Anthropic"
        case .chatGPT: return "OpenAI"
        }
    }
    var symbol: String { self == .appleIntelligence ? "apple.intelligence" : "sparkles" }
    var working: String { self == .appleIntelligence ? "Looking into it on this Mac…" : "Asking \(label)…" }

    /// The Keychain account of the API key.
    var keyAccount: String { rawValue + "-api-key" }
    var apiKey: String? { company == nil ? nil : Keychain.load(account: keyAccount).flatMap { $0.isEmpty ? nil : $0 } }
    var modelKey: String { "issueHelperModel." + rawValue }
    var defaultModel: String {
        switch self {
        case .appleIntelligence: return ""
        case .claude: return "claude-opus-5-5"
        case .chatGPT: return "gpt-6.2-astra"
        }
    }
    var model: String {
        UserDefaults.standard.string(forKey: modelKey).flatMap { $0.isEmpty ? nil : $0 } ?? defaultModel
    }

    /// Why it can't help now, or nil when it can.
    var unavailable: String? {
        if let company { return apiKey == nil ? "Add your \(company) API key in Settings ▸ Issues for explanations and fixes." : nil }
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return OnDevice.unavailable }
        #endif
        return "Explanations and fixes need Apple Intelligence (macOS 26 or later), or Claude or ChatGPT in Settings ▸ Issues."
    }
}

/// Explains compile issues in plain words and suggests a corrected line, with the chosen
/// `IssueHelper`. Without one, the card shows TeX's own help.
@MainActor
final class IssueAdvisor: ObservableObject {
    struct Advice: Equatable {
        let explanation: String
        /// The issue's line rewritten, if the model changed it.
        let fixedLine: String?
    }
    enum State: Equatable { case working, done(Advice), failed(String) }

    /// By helper, issue and line text, so an edited line is looked at afresh.
    @Published private(set) var states: [String: State] = [:]

    func state(_ issue: CompileIssue, _ line: IssueLine) -> State? { states[Self.key(issue, line)] }

    func advise(_ issue: CompileIssue, line: IssueLine) {
        let key = Self.key(issue, line), helper = IssueHelper.current
        guard helper.unavailable == nil else { return }
        switch states[key] { case .working?, .done?: return; default: break }   // a failed one is tried again
        states[key] = .working
        let prompt = Self.prompt(issue, line)
        Task {
            do {
                let answer = try await Self.answer(prompt, from: helper)
                states[key] = .done(Advice(explanation: answer.explanation, fixedLine: Self.fix(answer.fixedLine, for: line.text)))
            } catch {
                states[key] = .failed("\(helper.label) couldn't explain this one: \(error.localizedDescription)")
            }
        }
    }

    private static func key(_ issue: CompileIssue, _ line: IssueLine) -> String {
        IssueHelper.current.rawValue + "\n" + issue.id + "\n" + line.text
    }

    private static func answer(_ prompt: String, from helper: IssueHelper) async throws -> Answer {
        if let key = helper.apiKey { return try await Cloud.answer(prompt, from: helper, key: key) }
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return try await OnDevice.answer(prompt) }
        #endif
        throw AdviceError("not available")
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
        guard !line.isEmpty, line != original.trimmingCharacters(in: .whitespaces) else { return nil }
        return original.prefix { $0 == " " || $0 == "\t" } + line
    }
}

// MARK: - What every model is asked

private typealias Answer = (explanation: String, fixedLine: String)

private struct AdviceError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private enum Ask {
    static let instructions = """
        You help a scientist fix a problem that TeX, LaTeX or BibTeX reported while typesetting \
        their document. You get the message, TeX's own help text when there is one, and the source \
        lines around the problem. The line TeX points at starts with >>>, and ⟦ ⟧ surround the exact \
        spot when it is known. TeX reports a problem where it noticed it, which can be after the \
        actual mistake: a missing $ or } earlier on the line or on a line above, for example.
        """
    static let explanation = "One or two short, plain sentences: what is wrong and how to fix it, naming the exact command, character or key. No Markdown."
    static let fixedLine = "The >>> line rewritten so the problem is gone, changing as little as possible, without the line number, >>> or ⟦ ⟧. If that line is correct and the fix belongs elsewhere, or you are not sure, the line unchanged."

    /// The answer's shape, as JSON Schema.
    static let schema: [String: Any] = [
        "type": "object",
        "properties": ["explanation": ["type": "string", "description": explanation],
                       "fixedLine": ["type": "string", "description": fixedLine]],
        "required": ["explanation", "fixedLine"],
        "additionalProperties": false,
    ]

    static func parse(_ json: String) throws -> Answer {
        guard let o = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let e = o["explanation"] as? String, let f = o["fixedLine"] as? String else { throw AdviceError("unexpected answer") }
        return (e, f)
    }
}

// MARK: - Claude and ChatGPT

/// One request to the Anthropic Messages API or the OpenAI Responses API, with structured output.
private enum Cloud {
    static func answer(_ prompt: String, from helper: IssueHelper, key: String) async throws -> Answer {
        var request: URLRequest
        let body: [String: Any]
        switch helper {
        case .claude:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            body = ["model": helper.model, "max_tokens": 8000, "system": Ask.instructions,
                    "messages": [["role": "user", "content": prompt]],
                    "output_config": ["format": ["type": "json_schema", "schema": Ask.schema]]]
        default:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": helper.model, "instructions": Ask.instructions, "input": prompt,
                    "text": ["format": ["type": "json_schema", "name": "advice", "strict": true, "schema": Ask.schema]]]
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let error = json["error"] as? [String: Any]
            throw AdviceError(error?["message"] as? String ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        // The text block (Claude), or the output text of the message item (OpenAI).
        let blocks = helper == .claude ? json["content"] as? [[String: Any]]
            : (json["output"] as? [[String: Any]])?.flatMap { $0["content"] as? [[String: Any]] ?? [] }
        guard json["stop_reason"] as? String != "refusal",
              let text = blocks?.first(where: { ["text", "output_text"].contains($0["type"] as? String) })?["text"] as? String
        else { throw AdviceError("no answer") }
        return try Ask.parse(text)
    }
}

// MARK: - Apple Intelligence

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum OnDevice {
    static var unavailable: String? {
        guard case .unavailable(let reason) = SystemLanguageModel.default.availability else { return nil }
        switch reason {
        case .deviceNotEligible: return "This Mac can't run Apple Intelligence; choose Claude or ChatGPT in Settings ▸ Issues."
        case .appleIntelligenceNotEnabled: return "Turn on Apple Intelligence in System Settings for explanations and fixes."
        case .modelNotReady: return "Apple Intelligence is still getting ready; explanations will appear once it is."
        @unknown default: return "Apple Intelligence isn't available right now."
        }
    }

    /// The answer's shape, built at run time: the @Generable macro needs Xcode's plugin.
    static func schema() throws -> GenerationSchema {
        let text = DynamicGenerationSchema(type: String.self)
        return try GenerationSchema(root: DynamicGenerationSchema(name: "Advice", description: nil, properties: [
            .init(name: "explanation", description: Ask.explanation, schema: text),
            .init(name: "fixedLine", description: Ask.fixedLine, schema: text),
        ]), dependencies: [])
    }

    static func answer(_ prompt: String) async throws -> Answer {
        let session = LanguageModelSession(instructions: Ask.instructions)
        let r = try await session.respond(to: prompt, schema: schema(), options: GenerationOptions(sampling: .greedy))
        return (try r.content.value(String.self, forProperty: "explanation"),
                try r.content.value(String.self, forProperty: "fixedLine"))
    }
}
#endif

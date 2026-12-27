import Foundation

/// Whether texts from elsewhere print in a document: TeX sets each under the document's own preamble.
struct BibProof {
    /// The packages the document lacks for them.
    let needs: [String]
    /// The texts TeX can't set even so, by their index.
    let failures: Set<Int>

    /// Nil if the document's preamble can't be run alone.
    static func run(_ texts: [String], main: URL, root: URL, engine: TeXEngine) async -> BibProof? {
        guard var preamble = String(textFile: main).flatMap(Preamble.alone) else { return nil }
        guard let first = await issues(texts, preamble, main: main, root: root, engine: engine) else { return nil }
        let needs = Set(first.joined().compactMap(unknown).compactMap { Preamble.packages[$0] }).sorted()
        var left = first
        if !needs.isEmpty {
            for p in needs { preamble = Preamble.adding(Preamble.loading(p), to: preamble)?.text ?? preamble }
            guard let second = await issues(texts, preamble, main: main, root: root, engine: engine) else { return nil }
            left = second
        }
        return BibProof(needs: needs, failures: Set(left.indices.filter { !left[$0].isEmpty }))
    }

    /// The command that TeX doesn't know in `issue`, which its context ends with.
    private static func unknown(_ issue: CompileIssue) -> String? {
        guard issue.message == "Undefined control sequence", let read = issue.reading ?? issue.readTo, let r = read.range(of: #"\\[A-Za-z]+\s*$"#, options: .regularExpression) else { return nil }
        return read[r].dropFirst().trimmingCharacters(in: .whitespaces)
    }

    /// What TeX says of each text.
    private static func issues(_ texts: [String], _ preamble: String, main: URL, root: URL, engine: TeXEngine) async -> [[CompileIssue]]? {
        let mark = "LeafProof:", tests = texts.map { "\\typeout{\(mark)}\\setbox0\\vbox{\\hsize20em \($0)\\par}" }
        let log = await Compiler.probe(preamble + "\n\\begin{document}\n" + tests.joined(separator: "\n") + "\n\\typeout{\(mark)}\\stop\n", as: "proof", of: main, root: root, engine: engine)
        let parts = log?.components(separatedBy: "\n" + mark) ?? []
        guard parts.count == texts.count + 2 else { return nil }
        return parts[1...texts.count].map { TeXLog.issues(in: $0).filter { $0.severity != .layout } }
    }
}

// Checks and times Leaf's Predictor outside the app. Run on the Mac (see run.sh).
import Foundation

enum TeXChar {
    static let backslash: UInt16 = 92, percent: UInt16 = 37, newline: UInt16 = 10
    static let space: UInt16 = 32, tab: UInt16 = 9, dollar: UInt16 = 36
    static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 64 }
}

func suggest(_ p: Predictor, _ line: String) -> String { p.suggestion(after: Array(line.utf16), startsLine: true) ?? "∅" }
var failures = 0
func expect(_ p: Predictor, _ line: String, _ want: String) {
    let got = suggest(p, line)
    print(got == want ? "ok  " : "FAIL", line.debugDescription, "→", got.debugDescription, got == want ? "" : "(want \(want.debugDescription))")
    if got != want { failures += 1 }
}

let corpus = """
\\begin{figure}[htbp]
  \\centering
  \\includegraphics[width=0.8\\linewidth]{figures/one}
\\end{figure}
\\begin{figure}[htbp]
  \\includegraphics[width=0.8\\linewidth]{figures/two}
\\end{figure}
\\begin{figure}[htbp]
  \\includegraphics[width=0.8\\linewidth]{figures/three}
\\end{figure}
The Hamiltonian $H$ is self-adjoint.
The Hamiltonian $H$ has a gap.
The Hamiltonian $H$ commutes.
We write $\\langle \\psi | H | \\psi \\rangle$ for the energy.
We write $\\langle \\psi | H | \\psi \\rangle$ again.
We write $\\langle \\psi | H | \\psi \\rangle$ once more.
\\caption{Levels $E_1$.}
\\caption{Levels $E_2$.}
\\caption{Levels $E_3$.}
"""
let p = Predictor([corpus])
expect(p, "\\begin{fig", "ure}[htbp]")
expect(p, "\\begin{figure}", "[htbp]")
expect(p, "\\includegraphics", "[width=0.8\\linewidth]{figures/")
expect(p, "  \\includegraphics[wi", "dth=0.8\\linewidth]{figures/")
expect(p, "The Ham", "iltonian $H$")
expect(p, "We write $\\lan", "gle \\psi | H | \\psi")   // 12 tokens at most
expect(p, "The ", "Hamiltonian $H$")
expect(p, "unrelated words", "∅")
expect(p, "", "∅")
expect(p, "\\end{fig", "ure}")
expect(p, "\\caption{Lev", "els")   // not left in maths it opened ($E_ varies)
expect(Predictor([]), "\\begin{fig", "∅")
// A cut line (the caret far into a long line): the first token may be cut, the rest still reads.
print(p.suggestion(after: Array("xx \\includegraphics".utf16), startsLine: false) ?? "∅")

expect(Predictor(["\\label{x}\n\\label{y}\n"]), "\\lab", "∅")   // seen twice: not yet likely enough

// Timing: build from each file given, then the cost of one suggestion.
for path in CommandLine.arguments.dropFirst() {
    let text = try! String(contentsOfFile: path, encoding: .utf8)
    let t0 = Date()
    let model = Predictor([text])
    let build = Date().timeIntervalSince(t0)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    var n = 0, t1 = Date(), shown = 0
    for line in lines.prefix(4000) where line.count > 4 {
        let u = Array(String(line).utf16)
        for cut in stride(from: 1, to: min(u.count, 60), by: 3) {
            if model.suggestion(after: Array(u[..<cut]), startsLine: true) != nil { shown += 1 }
            n += 1
        }
    }
    let per = Date().timeIntervalSince(t1) / Double(max(n, 1))
    print(String(format: "%@: %d lines, build %.0f ms, suggestion %.1f µs (n=%d, shown %d)", (path as NSString).lastPathComponent, lines.count, build * 1000, per * 1e6, n, shown))
}
exit(failures == 0 ? 0 : 1)

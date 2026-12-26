import Foundation
// typeset <folder> <engine> [times]: typesets <folder>/main.tex as Leaf does (see Compiler), waiting each time for the preamble's
// format that Leaf makes in the background, so that the next one uses it and the figure cache.
setvbuf(stdout, nil, _IOLBF, 0)
let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath(), main = root.appendingPathComponent("main.tex")
let engine = TeXEngine(rawValue: CommandLine.arguments[2])!, times = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 1
let done = DispatchSemaphore(value: 0)
Task.detached {
    for n in 1...times {
        let started = Date(), format = PreambleFormat.current(main: main, engine: engine, root: root)
        let out = await Compiler.compile(main: main, root: root, engine: engine)
        let errors = out.issues.filter { $0.severity == .error }.count
        print("\(root.lastPathComponent) \(n): \(format == nil ? "no format" : "format"), \(out.pdf == nil ? "no PDF" : "PDF"), \(errors) errors, \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        let made = root.appendingPathComponent(PreambleFormat.folder + "/main.json")
        for _ in 0..<120 where engine == .pdflatex && !FileManager.default.fileExists(atPath: made.path) { try? await Task.sleep(for: .milliseconds(250)) }
    }
    done.signal()
}
done.wait()

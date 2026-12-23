import Foundation

/// Changes to a document's preamble: a line added, a package taken out, moved or given options.
struct Preamble {
    /// A `\usepackage[options]{names}` (or `\RequirePackage`, `\documentclass`).
    struct Load {
        let range: NSRange
        let isClass: Bool
        let options: [String], names: [String]
    }

    let text: String
    let loads: [Load]
    private static let loading = try! NSRegularExpression(pattern: #"\\(usepackage|RequirePackage|documentclass)\s*(?:\[([^\]]*)\])?\s*\{([^}]*)\}"#)

    init(_ text: String) {
        self.text = text
        let plain = TeXChar.uncommented(text) as NSString
        let end = min(plain.range(of: "\\begin{document}").location, plain.length)
        func list(_ r: NSRange) -> [String] {
            r.location == NSNotFound ? [] : plain.substring(with: r).split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        loads = Self.loading.matches(in: plain as String, range: NSRange(location: 0, length: end)).map {
            Load(range: $0.range, isClass: plain.substring(with: $0.range(at: 1)) == "documentclass", options: list($0.range(at: 2)), names: list($0.range(at: 3)))
        }
    }

    func loads(of package: String) -> [Load] { loads.filter { !$0.isClass && $0.names.contains(package) } }

    /// `line` after the last package loaded (or `first`, before the class): the number of the line
    /// there, and both lines as they should read. Nil if it is there already, or there is no preamble.
    static func adding(_ line: String, to text: String, first: Bool = false) -> (number: Int, line: String)? {
        let loads = Preamble(text).loads
        let end = (text as NSString).range(of: "\\begin{document}").location
        guard let at = first ? loads.first : loads.last,
              !(TeXChar.uncommented((text as NSString).substring(to: min(end, (text as NSString).length))).contains(line)) else { return nil }
        let lines = LineIndex(text as NSString), number = lines.line(at: first ? at.range.location : NSMaxRange(at.range) - 1)
        let old = (text as NSString).substring(with: lines.range(ofLine: number)!)
        return (number, first ? line + "\n" + old : old + "\n" + line)
    }

    /// The text without `load`'s naming of `package`: the whole command, and its line if nothing
    /// else is on it, or just the name in a longer list.
    func without(_ package: String, in load: Load) -> String {
        let ns = text as NSString
        let left = load.names.filter { $0 != package }
        guard left.isEmpty else { return ns.replacingCharacters(in: load.range, with: Self.command(left, load.options)) }
        let line = ns.lineRange(for: load.range)
        let own = NSRange(location: load.range.location - line.location, length: load.range.length)
        let rest = (ns.substring(with: line) as NSString).replacingCharacters(in: own, with: "")
        return ns.replacingCharacters(in: rest.allSatisfy(\.isWhitespace) ? line : load.range, with: "")
    }

    /// The text with `load` replaced.
    func replacing(_ load: Load, with command: String) -> String { (text as NSString).replacingCharacters(in: load.range, with: command) }

    static func command(_ names: [String], _ options: [String]) -> String {
        let given = options.isEmpty ? "" : "[\(options.joined(separator: ","))]"
        return "\\usepackage\(given){\(names.joined(separator: ","))}"
    }
}

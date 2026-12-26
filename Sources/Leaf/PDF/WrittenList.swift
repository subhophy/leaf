import Foundation

/// A list that TeX or BibTeX writes to a file of its own and prints from there, by the file's
/// ending. SyncTeX names a line of that file; the user wants what the entry was made from.
enum WrittenList: String {
    case contents = "toc", figures = "lof", tables = "lot", references = "bbl"

    /// The file (a path inside `root`) and line in the source that the entry on `line` of `list`
    /// comes from: its heading or float in the `outline`, its entry in a `.bib` file, else the
    /// command in the main file `main` (which reads `text`) that prints the references: their
    /// heading is no heading of the source.
    func origin(ofLine line: Int, in list: URL, outline: [OutlineItem], main: String, text: String,
                root: URL) -> (file: String, line: Int)? {
        guard let written = String(textFile: list) else { return nil }
        let lines = written.components(separatedBy: "\n")
        let entry = lines[..<min(line, lines.count)]
        if self == .references {
            if let key = Self.key(in: entry.joined(separator: "\n")), let place = Self.entry(key, loaded: Self.databases(in: text), root: root) { return place }
        } else if let last = entry.last(where: { $0.contains("\\contentsline") }), let title = Self.title(of: last),
                  let item = best(title, among: outline) {
            return (item.file, item.line)
        }
        let code = TeXChar.uncommented(text) as NSString
        let command = code.range(of: #"\\(bibliography|printbibliography|begin\s*\{thebibliography\})(?![A-Za-z])"#, options: .regularExpression)
        return command.location == NSNotFound ? nil : (main, LineIndex(code).line(at: command.location))
    }

    /// The outline's item that reads most like `title`, number included, if one does.
    private func best(_ title: String, among outline: [OutlineItem]) -> OutlineItem? {
        let t = LayoutAlign.normalize(title), profile = LayoutAlign.Profile(t)
        let scored = outline.filter {
            switch self {
            case .contents: $0.isHeading
            case .figures: $0.kind == .figure
            case .tables: $0.kind == .table
            case .references: false
            }
        }.map { item in
            // A float's number isn't in the outline: its caption alone.
            let s = LayoutAlign.normalize((item.number ?? "") + item.title)
            return (item, min(LayoutAlign.similarity(t, LayoutAlign.Profile(s)), LayoutAlign.similarity(s, profile)))
        }
        return scored.max { $0.1 < $1.1 }.flatMap { $0.1 >= 0.6 ? $0.0 : nil }
    }

    /// The entry of `\contentsline{kind}{entry}{page}…`, as it reads.
    private static func title(of line: String) -> String? {
        let s = Array(line)
        var groups: [String] = [], i = 0
        while i < s.count, groups.count < 2 {
            guard s[i] == "{" else { i += 1; continue }
            let end = min(LayoutAlign.skipGroup(s, i), s.count)
            groups.append(String(s[i..<end]))
            i = end
        }
        return groups.count == 2 ? TeXOutline.plain(groups[1]) : nil
    }

    /// The key of the last `\bibitem` in `text`. Its label, in brackets, can be long and nested.
    private static func key(in text: String) -> String? {
        guard let start = text.range(of: "\\bibitem", options: .backwards)?.upperBound else { return nil }
        let s = Array(text[start...])
        var i = 0, label = 0
        while i < s.count {
            switch s[i] {
            case "[": label += 1
            case "]": label -= 1
            case "{":
                let end = min(LayoutAlign.skipGroup(s, i), s.count)
                if label == 0 { return String(s[(i + 1)..<max(i + 1, end - 1)]) }
                i = end
                continue
            default: break
            }
            i += 1
        }
        return nil
    }

    /// The `.bib` files `text` loads, by name, in order.
    private static func databases(in text: String) -> [String] {
        let code = TeXChar.uncommented(text) as NSString
        let command = try! NSRegularExpression(pattern: #"\\(?:bibliography|addbibresource)\s*(?:\[[^\]]*\])?\s*\{([^}]*)\}"#)
        return command.matches(in: code as String, range: NSRange(location: 0, length: code.length))
            .flatMap { code.substring(with: $0.range(at: 1)).split(separator: ",") }
            .map { (($0.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent as NSString).deletingPathExtension }
    }

    /// Where a `.bib` file in the project has the entry `key`: BibTeX takes the first of the
    /// files the document loads that has it; any other only if none of them does.
    private static func entry(_ key: String, loaded: [String], root: URL) -> (file: String, line: Int)? {
        let pattern = #"@\w+\s*[{(]\s*"# + NSRegularExpression.escapedPattern(for: key) + #"\s*,"#
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let bibs = (files?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "bib" }
            .map { (url: $0, place: loaded.firstIndex(of: $0.deletingPathExtension().lastPathComponent) ?? loaded.count) }
        for (url, _) in bibs.sorted(by: { ($0.place, $0.url.path) < ($1.place, $1.url.path) }) {
            guard let text = String(textFile: url), let path = url.path(inside: root) else { continue }
            let found = (text as NSString).range(of: pattern, options: [.regularExpression, .caseInsensitive])
            if found.location != NSNotFound { return (path, LineIndex(text as NSString).line(at: found.location)) }
        }
        return nil
    }
}

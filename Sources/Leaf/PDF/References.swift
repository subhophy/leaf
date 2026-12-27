import Foundation

/// What references and citations print, from what TeX wrote of each label and entry: `\newlabel` and
/// `\bibcite` in the `.aux` files, and biblatex's entries in the `.bbl`.
struct References: Sendable {
    /// Each label's number, page and title, as far as TeX gives them.
    private var labels: [String: [String]] = [:]
    /// All that a citation can say of an entry, whichever the style shows: its authors, number and year.
    private var entries: [String: String] = [:]

    init() {}

    init(aux: [String], bbl: ArraySlice<String>) {
        for line in aux where line.hasPrefix(#"\newlabel{"#) || line.hasPrefix(#"\bibcite{"#) {
            let said = WrittenList.groups(of: line).map(Self.inside)
            guard said.count > 1 else { continue }
            let parts = WrittenList.groups(of: said[1]).map(Self.inside)
            if line.hasPrefix(#"\newlabel"#) { labels[said[0]] = parts }
            // natbib's: number, year, authors, all authors.
            else { entries[said[0]] = parts.count > 3 ? "\(parts[2]) \(parts[3]) \(parts[0]), \(parts[1])" : said[1] }
        }
        for (n, start) in bbl.indices.filter({ bbl[$0].contains(#"\entry{"#) }).enumerated() {
            var authors: [String] = [], lists = 0, label = "", year = ""
            for line in bbl[(start + 1)...].prefix(while: { !$0.contains(#"\endentry"#) }) {
                guard let said = WrittenList.groups(of: line).last.map(Self.inside) else { continue }
                if line.contains(#"\name{"#) { lists += 1 }
                else if lists == 1, line.contains(" family={") { authors.append(said) }
                else if line.contains(#"\field{labelalpha}"#) { label = said }
                else if line.contains(#"\field{year}"#) { year = said }
            }
            let names = authors.dropLast().joined(separator: ", ") + (authors.count > 2 ? "," : "") + (authors.count > 1 ? " and " : "") + (authors.last ?? "")
            let key = Self.inside(WrittenList.groups(of: bbl[start])[0])
            if entries[key] == nil { entries[key] = "\(names) \(label) \(n + 1), \(year)" }
        }
    }

    /// A group without its braces.
    private static func inside(_ group: String) -> String { String(group.dropFirst().dropLast()) }

    /// What the command `name`, whose arguments start at `start` in `s`, prints if it refers to a
    /// label or cites an entry, and the index after its arguments.
    func printed(by name: String, _ s: [Character], _ start: Int) -> (text: String, end: Int)? {
        let cites = name.lowercased().contains("cite")
        guard cites || name.hasSuffix("ref") || name.hasSuffix("refrange"),
              !["nocite", "citetext", "href", "hyperref"].contains(name) else { return nil }
        var i = start, said: [String] = [], options: [String] = []
        while i < s.count {
            if s[i] == "[", let close = s[i...].firstIndex(of: "]") {
                options.append(String(s[(i + 1)..<close]))
                i = close + 1
            } else if s[i] == "{" {
                let end = min(LayoutAlign.skipGroup(s, i), s.count)
                let keys = String(s[i..<end]).split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "{} ")) }
                let shown = keys.map { cites ? entries[$0] ?? "" : label($0, for: name) }
                said.append((options.dropLast() + [shown.joined(separator: ", ")]).joined(separator: " ") + (options.last.map { ", " + $0 } ?? ""))
                options = []
                i = end
                // \cites and \crefrange take several.
                if !name.hasSuffix("cites"), !name.hasSuffix("range") { break }
            } else if s[i] == "*" || s[i] == " " { i += 1 } else { break }
        }
        guard !said.isEmpty else { return nil }
        let text = said.joined(separator: ", ")
        return (cites ? "[\(text)]" : name == "eqref" ? "(\(text))" : text, i)
    }

    private func label(_ key: String, for name: String) -> String {
        guard let parts = labels[key] else { return "" }
        let wanted = name.contains("pageref") ? 1 : name.contains("nameref") ? 2 : 0
        guard parts.indices.contains(wanted) else { return "" }
        // cleveref puts an equation's number in brackets, as \eqref does.
        return name.lowercased().hasPrefix("cref") && labels[key + "@cref"]?.first?.hasPrefix("[equation]") == true ? "(\(parts[wanted]))" : parts[wanted]
    }
}

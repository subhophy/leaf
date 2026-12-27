import Foundation

/// The references as BibTeX or Biber wrote them for TeX (the `.bbl`): what each entry prints.
struct BibPrinted {
    /// Each entry's text, by its key.
    private(set) var entries: [String: String] = [:]
    private(set) var keys: [String] = []
    /// Written by Biber, for biblatex: its fields, which biblatex sets as TeX runs.
    let isBiblatex: Bool

    /// `aux`: what TeX wrote beside it.
    init(_ bbl: String, aux: String) {
        isBiblatex = Self.isBiblatex(aux: aux)
        let ns = bbl as NSString
        if isBiblatex {
            for m in Self.biberEntry.matches(in: bbl, range: NSRange(location: 0, length: ns.length)) { add(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))) }
            return
        }
        let end = ns.range(of: "\\end{thebibliography}", options: .backwards).location
        let items = Self.items(in: ns)
        for (k, item) in items.enumerated() {
            let to = k + 1 < items.count ? items[k + 1].start : end == NSNotFound ? ns.length : end
            if item.label?.contains("\u{FFFD}") == true { cut.insert(item.key) }
            add(item.key, ns.substring(with: NSRange(location: item.body, length: max(0, to - item.body))))
        }
    }

    /// Each reference as text to compare: without the letters after a year, which follow from the others,
    /// and REVTeX's names for its parts, which go astray after an entry without a journal. (biblatex's fields come with codes that depend on the others too.)
    var comparable: [String: String] {
        entries.mapValues { s in
            isBiblatex ? s.components(separatedBy: "\n").filter { $0.contains("\\field{") && !$0.contains("{sortinit") && !$0.contains("extra") || $0.contains("family=") || $0.contains("given=") }.joined()
                : BibPrinted.flat(s.replacingOccurrences(of: #"\\(natexlab|bibfield|bibinfo)\s*\{\w*\}"#, with: "", options: .regularExpression))
        }
    }

    /// Whether a document uses biblatex, by its `.aux`: its bibliography is then Biber's work.
    static func isBiblatex(aux: String) -> Bool { aux.contains("\\abx@aux") }

    /// The entries in which BibTeX, which knows bytes and not letters, left part of one.
    private(set) var cut: Set<String> = []

    private mutating func add(_ key: String, _ text: String) {
        // apacite writes a title twice, and prints the second.
        let text = text.contains("\\APACref") ? text.replacingOccurrences(of: #"(\\APACref[ab]title\s*)\{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\}\s*(?=\{)"#, with: "$1", options: .regularExpression) : text
        if text.contains("\u{FFFD}") { cut.insert(key) }
        if entries.updateValue(text, forKey: key) == nil { keys.append(key) }
    }

    private static let biberEntry = try! NSRegularExpression(pattern: #"\\entry\{([^}]*)\}\{[^}]*\}\{[^}]*\}([\s\S]*?)\\endentry"#)
    private static let bibitem = try! NSRegularExpression(pattern: #"\\(?:bib|harvard)item(?![A-Za-z@])"#)

    /// Each `\bibitem[label]{key}`, or `\harvarditem[short]{authors}{year}{key}`: where it starts, its label, and where its text does.
    static func items(in ns: NSString) -> [(start: Int, label: String?, key: String, body: Int)] {
        bibitem.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            var i = NSMaxRange(m.range), label: String?
            /// Past white space and comments: ACM's style ends the label's line with one.
            func skip() {
                while i < ns.length, case let c = ns.character(at: i), TeXChar.isBlank(c) || c == TeXChar.percent {
                    i = c == TeXChar.percent ? NSMaxRange(ns.lineRange(for: NSRange(location: i, length: 0))) : i + 1
                }
            }
            /// The text up to `close` outside braces.
            func argument(to close: UInt16) -> String? {
                var depth = 0
                let from = i + 1
                i += 1
                while i < ns.length {
                    let c = ns.character(at: i)
                    if c == close, depth == 0 { i += 1; return ns.substring(with: NSRange(location: from, length: i - 1 - from)) }
                    if c == TeXChar.openBrace { depth += 1 } else if c == TeXChar.closeBrace { depth -= 1 }
                    i += 1
                }
                return nil
            }
            skip()
            if i < ns.length, ns.character(at: i) == TeXChar.openBracket { label = argument(to: TeXChar.closeBracket); skip() }
            if ns.substring(with: m.range) == "\\harvarditem" {
                for _ in 0..<2 where i < ns.length && ns.character(at: i) == TeXChar.openBrace { label = argument(to: TeXChar.closeBrace); skip() }
            }
            guard i < ns.length, ns.character(at: i) == TeXChar.openBrace, let key = argument(to: TeXChar.closeBrace) else { return nil }
            return (m.range.location, label, key.replacingOccurrences(of: "%\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines), i)
        }
    }

    /// `s` as it reads on paper, near enough to compare: no braces, any white space or tie as one
    /// space. `map`: which character of `s` each of its characters is.
    static func flat(_ s: String) -> (text: [UInt16], map: [Int]) {
        let u = Array(s.utf16)
        var out: [UInt16] = [], map: [Int] = [], i = 0
        while i < u.count {
            var c = u[i]
            defer { i += 1 }
            if c == TeXChar.percent, i + 1 < u.count, u[i + 1] == TeXChar.newline { i += 1; continue }       // BibTeX broke a long word here
            if c == TeXChar.openBrace || c == TeXChar.closeBrace { continue }
            if c == TeXChar.backslash, i + 1 < u.count, TeXChar.isBlank(u[i + 1]) { continue }
            if TeXChar.isBlank(c) || c == 126 { c = TeXChar.space }
            if c == TeXChar.space, out.last == TeXChar.space || out.isEmpty { continue }
            out.append(c)
            map.append(i)
        }
        while out.last == TeXChar.space { out.removeLast(); map.removeLast() }
        return (out, map)
    }

    static func flat(_ s: String) -> String { String(decoding: (flat(s) as (text: [UInt16], map: [Int])).text, as: UTF16.self) }
}

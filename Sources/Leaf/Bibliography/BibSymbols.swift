import Foundation

/// Formulas that a title has in plain letters (`Z2 graded`, `SU q (2)`, `n-body`), as search engines
/// and publishers give them once the typography is gone.
struct BibSymbols {
    let range: NSRange
    /// What it was, the likelier first.
    let readings: [String]
    /// It prints as other than a formula would, not only in the wrong letters.
    let isGarbled: Bool

    private struct Rule {
        let pattern: NSRegularExpression, isGarbled: Bool
        let readings: ([String]) -> [String]?
        init(_ pattern: String, isGarbled: Bool = true, _ readings: @escaping ([String]) -> [String]?) {
            (self.pattern, self.isGarbled, self.readings) = (try! NSRegularExpression(pattern: pattern), isGarbled, readings)
        }
    }

    private static let index = #"(\d|N|n|k|p|d)"#
    /// What tells a cyclic group from a particle or a proton number.
    private static let group = #"(?=[- ](?:graded|symmetr|gauge|orbifold|topological|invarian|lattice|action|extension|charge|quantum spin|spin liquid|parafermion|grading|cohomology|equivariant|valued|quotient|flux|vortex|vortices|toric))"#
    private static func cyclic(_ n: String) -> String { "\\mathbb{Z}_\(n)" }

    private static let rules = [
        // Z2tensorZ2, Z2 x Z2
        Rule(#"(?<![\p{L}\d$\\{])Z_?"# + index + #"((?:\s?(?:tensor|otimes|times|⊗|⊛|×|x)\s?Z_?(?:\d|N|n|k|p|d))+)(?![\p{L}\d])"#) { m in
            let signs = ["tensor": "\\otimes", "otimes": "\\otimes", "⊗": "\\otimes", "⊛": "\\circledast", "times": "\\times", "×": "\\times", "x": "\\times"]
            var tex = cyclic(m[1]), rest = m[2].trimmingCharacters(in: .whitespaces)
            while let (word, sign) = signs.filter({ rest.hasPrefix($0.key) }).max(by: { $0.key.count < $1.key.count }) {
                rest = rest.dropFirst(word.count).drop { " Z_".contains($0) }.description
                guard let n = rest.first else { return nil }
                tex += " \(sign) " + cyclic(String(n))
                rest = rest.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            return [tex]
        },
        // Z2n-graded: a power, or a product, of indices
        Rule(#"(?<![\p{L}\d$\\{])Z_?"# + index + #"(n|m|k|N|\^\w)?"# + group) { m in
            guard !m[2].isEmpty else { return [cyclic(m[1])] }
            let n = m[2].filter { $0 != "^" }
            return m[2].hasPrefix("^") ? [cyclic(m[1]) + "^\(n)"] : [cyclic(m[1]) + "^\(n)", "\\mathbb{Z}_{\(m[1])\(n)}"]
        },
        // SL q (2, R), its index fallen out of its place
        Rule(#"(?<![\p{L}\d$\\{])(SL|GL|SU|SO|SP|Sp|OSp|PSL|PGL|Spin|U|O|sl|su|so|gl|sp|osp)(?:\s_?|_)([qpnNkh\d])\s?\(((?:[^()$]|\$[^$]*\$)*)\)"#) { m in
            var inner = m[3].replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)
            inner = inner.replacingOccurrences(of: #"(?<![\p{L}\\{])([RCZQFH])(?![\p{L}}])"#, with: #"\\mathbb{$1}"#, options: .regularExpression)
            inner = inner.replacingOccurrences(of: #"(?<![\p{L}\\{])(sl|su|so|gl|sp)(\d)"#, with: #"$1_$2"#, options: .regularExpression)
            return ["\(m[1])_\(m[2])(\(inner))"]
        },
        // n-body, p-adic, L-functions
        Rule(#"(?<![\p{L}\d$\\{(-])([npqkdrmNL])-(?=(?:adic|functions?|bits?|bod(?:y|ies)|dimension(?:al|s)?|folds?|points?|forms?|graded|partite|levels?|qubits?|qudits?|particles?|series|deformed|deformations?|values?|fermions?|bosons?|cocycles?|plicity|th)\b)"#, isGarbled: false) { m in
            [m[1]]
        },
        Rule(#"(?<![\p{L}\d$\\{])([a-z]) ?= ?(-?\d+(?:/\d+)?)(?![\p{L}\d/])"#, isGarbled: false) { m in ["\(m[1]) = \(m[2])"] },
    ]

    /// Those outside braces and formulas, in order.
    static func found(in title: String) -> [BibSymbols] {
        let ns = title as NSString, all = NSRange(location: 0, length: ns.length)
        // Formulas and groups that are there already.
        var taken: [NSRange] = []
        let kept = try! NSRegularExpression(pattern: #"\$[^$]*\$|\{(?:[^{}]|\{[^{}]*\})*\}"#).matches(in: title, range: all).map(\.range)
        var out: [BibSymbols] = []
        for rule in rules {
            for m in rule.pattern.matches(in: title, range: all) {
                guard !taken.contains(where: { NSIntersectionRange($0, m.range).length > 0 }), !kept.contains(where: { NSLocationInRange(m.range.location, $0) }) else { continue }
                let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
                guard let r = rule.readings(groups) else { continue }
                // The hyphen of n-body stays outside.
                var range = m.range
                if groups[0].hasSuffix("-") { range.length -= 1 }
                taken.append(range)
                out.append(BibSymbols(range: range, readings: r.map { "$\($0)$" }, isGarbled: rule.isGarbled))
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }
}

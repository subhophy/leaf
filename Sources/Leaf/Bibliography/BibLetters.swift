import Foundation

/// Letters with marks, as BibTeX can shorten and sort them: each as one group that starts with a
/// command, `{\'E}`, which it counts as one letter whatever its bytes.
enum BibText {
    private static let accents: [UInt32: String] = [0x300: "`", 0x301: "'", 0x302: "^", 0x303: "~", 0x304: "=", 0x306: "u", 0x307: ".", 0x308: "\"", 0x30A: "r", 0x30B: "H", 0x30C: "v",
                                                    0x323: "d", 0x327: "c", 0x328: "k", 0x331: "b"]
    /// Letters of their own, and those whose mark LaTeX joins to them.
    private static let letters: [Character: String] = ["Ø": "O", "ø": "o", "Ł": "L", "ł": "l", "Æ": "AE", "æ": "ae", "Œ": "OE", "œ": "oe", "Å": "AA", "å": "aa", "Þ": "TH", "þ": "th", "Ð": "DH", "ð": "dh",
                                                       "Đ": "DJ", "đ": "dj", "Ŋ": "NG", "ŋ": "ng", "ı": "i", "ȷ": "j", "ß": "ss"]
    private static let below: [Character: String] = ["Ș": "S", "ș": "s", "Ț": "T", "ț": "t"]
    private static let marks = Set(accents.values), names = Set(letters.values)
    /// A letter with a mark as `{\'E}`; nil if LaTeX has no such letter, as those with two marks.
    static func accent(_ c: Character) -> String? {
        if let name = letters[c] { return "{\\\(name)}" }
        if let base = below[c] { return "{\\textcommabelow{\(base)}}" }
        let u = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard u.count == 2, u[0].isASCII, let a = accents[u[1].value] else { return nil }
        // An i gives up its dot for a mark above it.
        let base = "ij".unicodeScalars.contains(u[0]) && u[1].value < 0x320 ? "\\\(u[0])" : "\(u[0])"
        return "{\\\(a)" + (a.first!.isLetter || base.count > 1 ? "{\(base)}" : base) + "}"
    }

    /// A letter that only Vietnamese has.
    static func isVietnamese(_ c: Character) -> Bool { c.unicodeScalars.contains { (0x1EA0...0x1EF9).contains($0.value) } || "ơưƠƯ".contains(c) }

    /// A letter with two marks, as Vietnamese has them, one over the other; nil for one with a horn, which only its own fonts have.
    static func stacked(_ c: Character) -> String? {
        let u = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard u.count == 3, u[0].isASCII, var a = accents[u[1].value], var b = accents[u[2].value] else { return nil }
        if a == "d" { (a, b) = (b, a) }                       // the dot below goes around the whole
        return "{\\\(b){\\\(a){\(u[0])}}}"
    }

    /// `s` with each such letter in that form, whether it was typed (`É`) or written as a command outside braces (`\'{E}`, `\O ystein`).
    static func coded(_ s: String) -> String {
        let s = Array(s.precomposedStringWithCanonicalMapping)
        var out = "", i = 0, depth = 0
        while i < s.count {
            let c = s[i]
            if depth == 0, c == "\\", let (text, end) = command(s, at: i) { out += text; i = end; continue }
            if c == "{" { depth += 1 } else if c == "}" { depth -= 1 }
            if c == "\\", i + 1 < s.count { out.append(c); i += 1; out.append(s[i]) }
            else if !c.isASCII, let tex = accent(c) { out += depth == 0 || !out.hasSuffix("}") && !out.hasSuffix("\\") ? tex : String(c) }
            else { out.append(c) }
            i += 1
        }
        return out
    }

    /// The accent or letter command at `i` with what it takes, in braces; nil for any other command.
    private static func command(_ s: [Character], at i: Int) -> (String, Int)? {
        var e = i + 1
        guard e < s.count else { return nil }
        if s[e].isASCII, s[e].isLetter { while e < s.count, s[e].isASCII, s[e].isLetter { e += 1 } } else { e += 1 }
        let name = String(s[(i + 1)..<e])
        if names.contains(name) {
            if e + 1 < s.count, s[e] == "{", s[e + 1] == "}" { e += 2 } else { while e < s.count, s[e] == " " { e += 1 } }
            return ("{\\\(name)}", e)
        }
        guard marks.contains(name) || name == "textcommabelow" else { return nil }
        while e < s.count, s[e] == " " { e += 1 }
        guard e < s.count else { return nil }
        var letter = ""
        if s[e] == "{" {
            guard let close = s[e...].firstIndex(of: "}") else { return nil }
            letter = String(s[(e + 1)..<close]).trimmingCharacters(in: .whitespaces)
            e = close + 1
        } else if s[e] == "\\" {
            let from = e
            e += 1
            while e < s.count, s[e].isASCII, s[e].isLetter { e += 1 }
            letter = String(s[from..<e])
            while e < s.count, s[e] == " " { e += 1 }
        } else { letter = String(s[e]); e += 1 }
        return ("{\\\(name)" + (name.first!.isLetter || letter.count > 1 ? "{\(letter)}" : letter) + "}", e)
    }

    /// The letters of `s` as they look, from TeX's commands: `Schr{\"o}dinger` is `Schrödinger`.
    static func plain(_ s: String) -> String {
        guard s.contains("\\") else { return s.filter { $0 != "{" && $0 != "}" } }
        let s = Array(coded(s))
        var out = "", i = 0
        while i < s.count {
            if s[i] == "{", i + 1 < s.count, s[i + 1] == "\\", let (text, end) = command(s, at: i + 1) {
                out += letter(of: text)
                i = end < s.count && s[end] == "}" ? end + 1 : end
                continue
            }
            if s[i] != "{", s[i] != "}" { out.append(s[i]) }
            i += 1
        }
        return out
    }

    private static let spelled: [String: Character] = {
        var all = Dictionary(uniqueKeysWithValues: letters.map { ("{\\\($0.value)}", $0.key) } + below.map { ("{\\textcommabelow{\($0.value)}}", $0.key) })
        for base in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz" {
            for mark in accents.keys {
                let whole = "\(base)\(UnicodeScalar(mark)!)".precomposedStringWithCanonicalMapping
                if let tex = accent(Character(whole)) { all[tex] = Character(whole) }
            }
        }
        return all
    }()
    /// `group`, as `coded` writes them, as a character; `{\'i}` with its dot too.
    private static func letter(of group: String) -> String {
        let dotless = group.replacingOccurrences(of: #"^\{\\(.)([ij])\}$"#, with: #"{\\$1{\\$2}}"#, options: .regularExpression)
        return (spelled[group] ?? spelled[dotless]).map(String.init) ?? String(group.filter(\.isLetter).suffix(1))
    }

    // MARK: Text that lost its letters on the way

    /// `s` with the letters of web pages (`&eacute;`, `&#233;`) and of text read in the wrong encoding (`Ã©`) back; nil if it has none.
    static func restored(_ s: String) -> String? {
        var t = s
        if t.contains("&") {
            for m in try! NSRegularExpression(pattern: #"\\?&(?:#(x[0-9A-Fa-f]+|\d+)|([A-Za-z])(acute|grave|circ|uml|tilde|cedil|ring|slash|caron)|(szlig|aelig|AElig|oelig|OElig));"#).matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).reversed() {
                let ns = s as NSString, part = { (k: Int) in m.range(at: k).location == NSNotFound ? nil : ns.substring(with: m.range(at: k)) }
                let new: String?
                if let n = part(1) { new = (n.hasPrefix("x") ? UInt32(n.dropFirst(), radix: 16) : UInt32(n)).flatMap(UnicodeScalar.init).map { String(Character($0)) } }
                else if let base = part(2), let mark = part(3) {
                    let combining = ["acute": "\u{301}", "grave": "\u{300}", "circ": "\u{302}", "uml": "\u{308}", "tilde": "\u{303}", "cedil": "\u{327}", "ring": "\u{30A}", "caron": "\u{30C}"]
                    new = mark == "slash" ? (base == "O" ? "Ø" : "ø") : (base + combining[mark]!).precomposedStringWithCanonicalMapping
                } else { new = part(4).flatMap { ["szlig": "ß", "aelig": "æ", "AElig": "Æ", "oelig": "œ", "OElig": "Œ"][$0] } }
                if let new { t = (t as NSString).replacingCharacters(in: m.range, with: new) }
            }
        }
        // Two or three characters that are one letter's bytes, each read as a character of Windows' Latin set.
        if t.contains(where: { "ÃÂÄÅÆÈâ".contains($0) }) {
            var bytes: [UInt8] = [], out = "", isMended = false
            func flush() {
                guard !bytes.isEmpty else { return }
                if let good = String(bytes: bytes, encoding: .utf8) { out += good; isMended = true } else { out += bytes.map { String(latin($0)) }.joined() }
                bytes = []
            }
            for c in t {
                if let b = byte(c), b >= 0x80 { bytes.append(b) } else { flush(); out.append(c) }
            }
            flush()
            if isMended { t = out }
        }
        return t == s ? nil : t
    }

    private static let windows: [Character] = Array("€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8D}Ž\u{8F}\u{90}‘’“”•–—˜™š›œ\u{9D}žŸ")
    private static func byte(_ c: Character) -> UInt8? {
        if let k = windows.firstIndex(of: c) { return UInt8(0x80 + k) }
        return c.unicodeScalars.count == 1 && c.unicodeScalars.first!.value < 256 ? UInt8(c.unicodeScalars.first!.value) : nil
    }
    private static func latin(_ b: UInt8) -> Character { b < 0xA0 && b >= 0x80 ? windows[Int(b) - 0x80] : Character(UnicodeScalar(b)) }
}

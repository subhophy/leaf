import Foundation

/// The characters every LaTeX scanner in Leaf looks for, as UTF-16 code units, and the reading
/// rules they share: what a command's name is made of, and where a comment runs.
enum TeXChar {
    static let backslash: UInt16 = 92        // \
    static let percent: UInt16 = 37          // %
    static let newline: UInt16 = 10
    static let openBrace: UInt16 = 123       // {
    static let closeBrace: UInt16 = 125      // }
    static let openBracket: UInt16 = 91      // [
    static let closeBracket: UInt16 = 93     // ]
    static let dollar: UInt16 = 36           // $
    static let star: UInt16 = 42             // *
    static let comma: UInt16 = 44            // ,
    static let space: UInt16 = 32
    static let tab: UInt16 = 9

    /// A letter of a command's name: A–Z, a–z and @ (as in a package's inner commands).
    static func isLetter(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 64 }

    /// The text with each comment blanked out (same length, so positions hold).
    static func uncommented(_ text: String) -> String {
        guard text.contains("%") else { return text }
        var u = Array(text.utf16), i = 0
        while i < u.count {
            if u[i] == backslash { i += 2; continue }
            if u[i] == percent { while i < u.count, u[i] != newline { u[i] = space; i += 1 }; continue }
            i += 1
        }
        return String(decoding: u, as: UTF16.self)
    }
}

/// Where each line of a text starts, to go between 1-based line numbers and UTF-16 offsets.
struct LineIndex {
    /// The offset each line starts at; the first is 0.
    let starts: [Int]
    /// The text's length.
    let length: Int

    init<C: Collection>(_ utf16: C) where C.Element == UInt16 {
        var starts = [0], i = 0
        for c in utf16 { i += 1; if c == TeXChar.newline { starts.append(i) } }
        self.starts = starts
        length = i
    }

    init(_ text: NSString) { self.init((text as String).utf16) }

    var count: Int { starts.count }

    /// The 1-based line the character at `offset` is on.
    func line(at offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo + 1
    }

    /// Line `n`'s characters, without its line break; nil if there is no such line.
    func range(ofLine n: Int) -> NSRange? {
        guard n >= 1, n <= starts.count else { return nil }
        let end = n < starts.count ? starts[n] - 1 : length
        return NSRange(location: starts[n - 1], length: end - starts[n - 1])
    }
}

extension String {
    /// A text file's contents: UTF-8, else Latin-1 (older TeX files), else nil.
    init?(textFile url: URL) {
        guard let s = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        else { return nil }
        self = s
    }
}

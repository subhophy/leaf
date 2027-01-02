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

    /// A space, tab or line end.
    static func isBlank(_ c: UInt16) -> Bool { c == space || c == tab || c == newline || c == 13 }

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

enum TeXFile {
    /// The files TeX and BibTeX read as source.
    static let extensions: Set<String> = ["tex", "ltx", "sty", "cls", "bib"]
}

/// Where each line of a text starts, to go between 1-based line numbers and UTF-16 offsets.
struct LineIndex {
    /// The offset each line starts at; the first is 0.
    private(set) var starts: [Int]
    /// The text's length.
    private(set) var length: Int

    init<C: Collection>(_ utf16: C) where C.Element == UInt16 {
        var starts = [0], i = 0
        for c in utf16 { i += 1; if c == TeXChar.newline { starts.append(i) } }
        self.starts = starts
        length = i
    }

    init(_ text: NSString) { self.init((text as String).utf16) }

    var count: Int { starts.count }

    /// Follow an edit of `text` (now holding it): `edited` is the new text's range, `delta` the
    /// change in length. Only the edited characters are read; the lines after them move.
    mutating func edit(_ edited: NSRange, delta: Int, in text: NSString) {
        let oldEnd = NSMaxRange(edited) - delta
        // The lines that started inside the old text (after a line break in it) go, the new
        // text's come in, and those after it shift.
        func firstStart(after x: Int) -> Int {
            var lo = 0, hi = starts.count
            while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= x { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        let lo = firstStart(after: edited.location), hi = firstStart(after: oldEnd)
        var units = [UInt16](repeating: 0, count: edited.length), new: [Int] = []
        text.getCharacters(&units, range: edited)
        for (k, c) in units.enumerated() where c == TeXChar.newline { new.append(edited.location + k + 1) }
        for k in hi..<starts.count { starts[k] += delta }
        starts.replaceSubrange(lo..<hi, with: new)
        length += delta
    }

    /// The 1-based line the character at `offset` is on.
    func line(at offset: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo + 1
    }

    /// Where the line of the character at `offset` starts.
    func start(ofLineAt offset: Int) -> Int { starts[line(at: offset) - 1] }

    /// Line `n`'s characters, without its line break; nil if there is no such line.
    func range(ofLine n: Int) -> NSRange? {
        guard n >= 1, n <= starts.count else { return nil }
        let end = n < starts.count ? starts[n] - 1 : length
        return NSRange(location: starts[n - 1], length: end - starts[n - 1])
    }
}

extension NSRange {
    /// The part of this range inside `other` (an empty range: itself, if it lies in `other`); nil if none.
    func clipped(to other: NSRange) -> NSRange? {
        if length == 0 { return NSLocationInRange(location, other) ? self : nil }
        let r = NSIntersectionRange(self, other)
        return r.length > 0 ? r : nil
    }
}

extension NSString {
    /// The characters, as UTF-16 code units (one copy, without making a `String`).
    var utf16Units: [UInt16] {
        var u = [UInt16](repeating: 0, count: length)
        getCharacters(&u, range: NSRange(location: 0, length: length))
        return u
    }
}

extension String {
    /// A text file's contents: UTF-8, else Latin-1 (older TeX files), else nil.
    init?(textFile url: URL) {
        guard let s = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
        else { return nil }
        self = s
    }

    /// What TeX or BibTeX wrote. They cut lines and names by bytes, so a letter of UTF-8 may be left in
    /// halves (`\u{FFFD}`), which doesn't make the file Latin-1.
    init?(texOutput url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(decoding: data, as: UTF8.self)
        let halves = unicodeScalars.filter { $0 == "\u{FFFD}" }.count
        guard halves > 0, halves > unicodeScalars.filter({ $0.value > 127 }).count - halves else { return }
        // Mostly broken: Latin-1, unless the bytes are those that start Europe's letters in UTF-8.
        if data.contains(where: { $0 >= 0xC0 && !(0xC3...0xC5).contains($0) }), let latin = String(data: data, encoding: .isoLatin1) { self = latin }
    }

    /// Write to a text file in one step, in the encoding it has: Latin-1 stays Latin-1 (as its
    /// `\inputenc` expects) while the text fits it. A link's target is written, not the link. A
    /// file that is there but can't be read is never replaced.
    func write(textFile url: URL) throws {
        let file = url.resolvingSymlinksInPath()
        var bytes = Data(utf8)
        if file.isFolderOnDisk != nil, String(data: try Data(contentsOf: file), encoding: .utf8) == nil,
           let latin = data(using: .isoLatin1) { bytes = latin }
        try bytes.write(to: file, options: .atomic)
    }
}

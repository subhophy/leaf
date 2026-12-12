import Foundation

/// The likeliest way to finish the line being written, learned from how the project's own LaTeX
/// goes on (`ProjectNames.writing`): after `\begin{figure}` the project's usual `[htbp]`, after
/// `\includegraphics` its usual `[width=…]{`, the rest of a word it often uses. Shown as ghost
/// text after the caret (`InlineSuggestion`).
///
/// A token n-gram model: each line is split into tokens (a command, a word, a run of spaces, any
/// other character), and for every token the model counts what followed the one to four tokens
/// before it on its line (four reach past a brace group: what follows `\begin{figure}` is not what
/// follows `\end{figure}`). To predict, it takes the longest of those contexts seen at least twice
/// and its commonest next token, and goes on token by token while the whole continuation stays
/// likely, at least `confidence`. Its likelihood is the product of each step's share, count / seen,
/// with the first step's taken as count / (seen + 1): the +1 leaves room for a continuation not
/// seen yet, so a pattern seen twice out of two reads as ⅔, three times as ¾, never as certain, and
/// one needs three sightings to be offered. With this rule about three suggestions in four are what
/// was typed next, and taking them saves about a quarter of the keystrokes (measured on a
/// 15,000-line LaTeX book, each chapter predicted from the others and its own earlier lines).
struct Predictor: Sendable {
    static let order = 4
    static let confidence = 0.75
    /// How far a suggestion runs at most, in tokens and in characters.
    static let maxTokens = 12, maxLength = 80

    /// Each token's text, by id; id 0 is a line's start or end. And how often each occurs.
    private var tokens: [String] = ["\n"]
    private var counts: [Int32] = [0]
    private var ids: [String: Int32] = ["\n": 0]
    /// Every token's UTF-16, sorted, with its id: the tokens a partly typed one may become are a run of it.
    private var sorted: [(key: [UInt16], id: Int32)] = []
    /// For each context (hashed): how often it was seen, and its commonest next token with that count.
    private var contexts: [UInt64: (seen: Int32, best: Int32, count: Int32)] = [:]
    /// How often each context (hashed) was followed by each token.
    private var followers: [UInt64: Int32] = [:]

    init(_ texts: [String] = []) {
        for text in texts {
            let u = Array(text.utf16)
            var line: [Int32] = [0]
            Self.scan(u) { range in
                guard let range else {                      // the line's end
                    if line.count > 1 { line.append(0); learn(line) }
                    line = [0]
                    return
                }
                let token = Self.text(u[range])
                if let id = ids[token] { line.append(id); return }
                ids[token] = Int32(tokens.count)
                line.append(Int32(tokens.count))
                tokens.append(token)
                counts.append(0)
            }
        }
        sorted = tokens.indices.dropFirst().map { (key: Array(tokens[$0].utf16), id: Int32($0)) }.sorted { $0.key.lexicographicallyPrecedes($1.key) }
    }

    /// Count each token of a line (its start and end included) after each of its contexts.
    private mutating func learn(_ line: [Int32]) {
        for i in 1..<line.count {
            let next = line[i]
            counts[Int(next)] += 1
            var context = Self.seed
            for k in 1...min(Self.order, i) {
                context = Self.mix(context, line[i - k])
                let n = followers[Self.mix(context, next), default: 0] + 1
                followers[Self.mix(context, next)] = n
                var c = contexts[context] ?? (seen: 0, best: next, count: 0)
                c.seen += 1
                if n > c.count { c.best = next; c.count = n }      // counts only grow: the commonest stays exact
                contexts[context] = c
            }
        }
    }

    /// What likely follows `line`, the text before the caret on its line (all of it if
    /// `startsLine`, else its end, whose first token may be cut); nil when nothing is likely
    /// enough or it would add less than two characters.
    func suggestion(after line: [UInt16], startsLine: Bool) -> String? {
        guard !contexts.isEmpty else { return nil }
        var ranges: [Range<Int>] = []
        Self.scan(line) { if let r = $0 { ranges.append(r) } }
        if !startsLine { ranges.removeFirst(min(1, ranges.count)) }
        let kept = ranges.suffix(Self.order + 1)
        var history: [Int32] = (startsLine && kept.count == ranges.count ? [0] : []) + kept.map { id(of: line[$0]) }
        // A token that reaches the caret and may go on (a word, a command, a lone backslash) is
        // still being typed: the suggestion finishes it. (`scan` leaves out the spaces that end a
        // line; here they are a token of their own.)
        var partial: [UInt16]?
        if let end = line.last, Self.isSpace(end) {
            history.append(ids[" "] ?? -1)
        } else if let last = ranges.last, Self.mayGoOn(Array(line[last])) {
            partial = Array(line[last])
            history.removeLast()
        }
        guard history.contains(where: { $0 != 0 }) || partial != nil else { return nil }

        // Whether the line is in inline maths at the caret (an odd number of `$` before it; `\$` is a command).
        var inMath = ranges.filter { line[$0].elementsEqual([TeXChar.dollar]) }.count % 2 == 1
        var out = "", likelihood = 1.0, lastDollar: Int?
        for step in 0..<Self.maxTokens {
            guard let (next, count, seen) = self.step(after: history, finishing: partial) else { break }
            likelihood *= Double(count) / Double(step == 0 ? seen + 1 : seen)
            guard likelihood >= Self.confidence, next != 0 else { break }
            let text = tokens[Int(next)]
            if text == "$" { inMath.toggle(); lastDollar = out.utf16.count }
            out += partial.map { String(decoding: Array(text.utf16).dropFirst($0.count), as: UTF16.self) } ?? text
            partial = nil
            history.append(next)
            if out.utf16.count >= Self.maxLength { break }
        }
        // Not left in maths it opened: that would turn the rest of the line into maths.
        if inMath, let lastDollar { out = String(decoding: Array(out.utf16.prefix(lastDollar)), as: UTF16.self) }
        while out.last?.isWhitespace == true { out.removeLast() }
        return out.utf16.count >= 2 ? out : nil
    }

    /// The likeliest next token after `history` (one that starts with `partial`, if given), how
    /// often it came next and how often the context was seen, from the longest context seen at least twice.
    private func step(after history: [Int32], finishing partial: [UInt16]?) -> (next: Int32, count: Int32, seen: Int32)? {
        let candidates = partial.map(completions(of:)) ?? []
        if partial != nil && candidates.isEmpty { return nil }
        var hashes = [Self.seed]
        for token in history.suffix(Self.order).reversed() { hashes.append(Self.mix(hashes[hashes.count - 1], token)) }
        for k in stride(from: hashes.count - 1, through: 0, by: -1) {
            let context = hashes[k]
            if partial == nil {
                // A whole token is followed only from a context: the bare frequency of tokens says nothing here.
                guard k > 0, let c = contexts[context], c.seen >= 2 else { continue }
                return c.count >= 2 ? (c.best, c.count, c.seen) : nil
            }
            var seen: Int32 = 0, best: (id: Int32, count: Int32) = (0, 0)
            for id in candidates {
                let n = k == 0 ? counts[Int(id)] : followers[Self.mix(context, id)] ?? 0
                seen += n
                if n > best.count { best = (id, n) }
            }
            guard seen >= 2 else { continue }
            return best.count >= 2 ? (best.id, best.count, seen) : nil
        }
        return nil
    }

    /// The tokens that start with `prefix`; none when so many do that it says too little.
    private func completions(of prefix: [UInt16]) -> [Int32] {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].key.lexicographicallyPrecedes(prefix) { lo = mid + 1 } else { hi = mid }
        }
        var found: [Int32] = []
        while lo < sorted.count, sorted[lo].key.starts(with: prefix) {
            if found.count == 512 { return [] }
            found.append(sorted[lo].id)
            lo += 1
        }
        return found
    }

    /// A token's id; -1, which no context holds, for one never seen.
    private func id(of token: ArraySlice<UInt16>) -> Int32 { ids[Self.text(token)] ?? -1 }

    // MARK: Tokens

    /// Calls `token` with each token's range in `u`, line by line, and nil at each line's end. A
    /// line's leading spaces and its trailing ones are left out; any other run of spaces is one token.
    static func scan(_ u: [UInt16], _ token: (Range<Int>?) -> Void) {
        var i = 0
        let n = u.count
        while i < n {
            // A line: from after its indent to its last character that isn't a space.
            while i < n, isSpace(u[i]) { i += 1 }
            var end = i
            while end < n, u[end] != TeXChar.newline { end += 1 }
            var last = end
            while last > i, isSpace(u[last - 1]) { last -= 1 }
            while i < last {
                let start = i, c = u[i]
                i += 1
                if c == TeXChar.backslash {
                    if i < last, TeXChar.isLetter(u[i]) { while i < last, TeXChar.isLetter(u[i]) { i += 1 } }
                    else if i < last { i += 1 }
                } else if isWord(c) {
                    while i < last, isWord(u[i]) { i += 1 }
                } else if isSpace(c) {
                    while i < last, isSpace(u[i]) { i += 1 }
                }
                token(start..<i)
            }
            token(nil)
            i = end + 1
        }
    }

    /// Whether a token at the caret may still be growing: a word, a command, a backslash alone.
    private static func mayGoOn(_ t: [UInt16]) -> Bool {
        guard let first = t.first, let end = t.last else { return false }
        return isWord(first) || first == TeXChar.backslash && (t.count == 1 || TeXChar.isLetter(end))
    }

    /// A token's text; a run of spaces is one space.
    private static func text(_ t: ArraySlice<UInt16>) -> String {
        guard let c = t.first else { return "" }
        return isSpace(c) ? " " : String(decoding: t, as: UTF16.self)
    }

    private static func isWord(_ c: UInt16) -> Bool { (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c >= 128 }
    private static func isSpace(_ c: UInt16) -> Bool { c == TeXChar.space || c == TeXChar.tab || c == 13 }

    private static let seed: UInt64 = 0x243F_6A88_85A3_08D3
    /// A hash of `h` followed by `token` (SplitMix64's finaliser).
    private static func mix(_ h: UInt64, _ token: Int32) -> UInt64 {
        var x = (h ^ UInt64(UInt32(bitPattern: token))) &* 0x9E37_79B9_7F4A_7C15
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }
}

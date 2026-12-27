import Foundation

/// A place in a text, told by the text around it, to find it again in what the text has become since.
struct TextAnchor: Codable, Equatable {
    /// How far it was from the text's start and from its end, in UTF-16 units.
    private var at: Int, rest: Int
    /// The text around it, and how far into that it is.
    private var near: String, inside: Int

    /// As much text is kept on either side; the least that is looked for anywhere, and near where the place must be.
    private static let reach = 300, least = 20, leastNear = 8

    init(_ place: Int, in text: NSString) {
        at = min(max(place, 0), text.length)
        rest = text.length - at
        let start = max(0, at - Self.reach), end = min(text.length, at + Self.reach)
        let around = text.characters(NSRange(start..<end))
        near = text.substring(with: around)
        inside = at - around.location
    }

    /// Where it is in `text`. The longest piece of what was around it that is still there says where to look
    /// (of a piece that comes up several times, the one as far from the text's start or end as it was), then
    /// shorter ones closer to it say where exactly: beside them, if what was right around it is gone.
    func place(in text: NSString) -> Int {
        // (Read from a file, the numbers may be anything.)
        let near = (self.near as NSString).utf16Units, text = text.utf16Units
        let inside = min(max(self.inside, 0), near.count)
        var guesses = Set([at, text.count - max(rest, 0)].map { min(max($0, 0), text.count) })
        var best = min(max(at, 0), text.count), gap = Int.max, size = near.count
        while size > 0, gap > 0 {
            for piece in Self.pieces(of: near, size: size, around: inside) where Self.gap(piece, inside) < gap {
                guard let start = Self.find(near[piece], in: text, near: guesses.map { $0 - inside + piece.lowerBound },
                                            within: gap == .max ? text.count : Self.reach) else { continue }
                let shift = start - piece.lowerBound
                gap = Self.gap(piece, inside)
                best = min(max(inside, piece.lowerBound), piece.upperBound) + shift
                guesses = [min(max(inside + shift, 0), text.count)]
                break
            }
            size = size / 2 >= (gap == .max ? Self.least : Self.leastNear) ? size / 2 : 0
        }
        if best > 0, best < text.count, UTF16.isTrailSurrogate(text[best]) { best -= 1 }          // never half a character
        return best
    }

    /// How far `place` is outside `piece`.
    private static func gap(_ piece: Range<Int>, _ place: Int) -> Int { max(piece.lowerBound - place, place - piece.upperBound, 0) }

    /// The pieces of `size` units, end to end and those around, right before and right after `inside`, the
    /// closest to it first.
    private static func pieces(of near: [UInt16], size: Int, around inside: Int) -> [Range<Int>] {
        let last = near.count - size
        let starts = Array(stride(from: 0, through: last, by: size)) + [inside - size / 2, inside - size, inside, last].map { min(max($0, 0), last) }
        return Set(starts).map { $0..<($0 + size) }
            .filter { !near[$0].allSatisfy(TeXChar.isBlank) }
            .sorted { a, b in
                func off(_ p: Range<Int>) -> (Int, Int, Int) { (gap(p, inside), abs(p.lowerBound + p.upperBound - 2 * inside), p.lowerBound) }
                return off(a) < off(b)
            }
    }

    /// Where `piece` starts in `text`, as close to one of `guesses` as it comes, looked for from each outwards.
    private static func find(_ piece: ArraySlice<UInt16>, in text: [UInt16], near guesses: [Int], within reach: Int) -> Int? {
        let last = text.count - piece.count
        guard last >= 0, let first = piece.first else { return nil }
        let from = Set(guesses.map { min(max($0, 0), last) })
        for off in 0...min(reach, last) {
            for guess in from {
                for start in [guess - off, guess + off] where start >= 0 && start <= last && text[start] == first
                    && text[start..<(start + piece.count)] == piece { return start }
            }
        }
        return nil
    }
}

private extension NSString {
    /// `range`, widened to whole characters.
    func characters(_ range: NSRange) -> NSRange { range.length == 0 ? range : rangeOfComposedCharacterSequences(for: range) }
}

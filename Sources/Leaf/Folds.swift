import AppKit

/// Folded text: runs of whole lines hidden from view, never from the file. The lines stay in
/// the text storage (saving, syncing, line numbers and SyncTeX all see them); the layout manager
/// gives their characters no glyphs and their rows no height, as Xcode and VS Code fold code.
final class Folds: NSObject, NSLayoutManagerDelegate {
    /// The hidden ranges, each from the start of a line to the start of a later one (or the end
    /// of the text). Folds may nest: unfolding the outer one leaves the inner one folded.
    private(set) var ranges: [NSRange] = []

    var isEmpty: Bool { ranges.isEmpty }

    /// Whether the character at `i` is folded away.
    func hides(_ i: Int) -> Bool { ranges.contains { NSLocationInRange(i, $0) } }

    func contains(_ r: NSRange) -> Bool { ranges.contains(r) }

    func insert(_ r: NSRange) {
        guard r.length > 0, !ranges.contains(r) else { return }
        ranges.append(r)
        ranges.sort { $0.location < $1.location }
    }

    func remove(_ r: NSRange) { ranges.removeAll { $0 == r } }

    func removeAll() { ranges.removeAll() }

    /// The text changed: `edited` is the new text's range, `delta` the change in length. Folds
    /// after the edit shift with it; a fold whose lines, or the line break before them, were
    /// edited opens. Returns the opened folds' extent in the new text, to be laid out again.
    func textEdited(_ edited: NSRange, delta: Int) -> NSRange? {
        let oldEnd = NSMaxRange(edited) - delta
        var opened: NSRange?
        ranges = ranges.compactMap { f in
            if oldEnd < f.location { return NSRange(location: f.location + delta, length: f.length) }
            if edited.location >= NSMaxRange(f) { return f }
            let start = min(f.location, edited.location)
            let end = max(NSMaxRange(f) + delta, NSMaxRange(edited))
            let r = NSRange(location: start, length: max(0, end - start))
            opened = opened.map { NSUnionRange($0, r) } ?? r
            return nil
        }
        return opened
    }

    // MARK: NSLayoutManagerDelegate

    /// Folded characters get null glyphs, which take no room. Line breaks keep theirs, so each
    /// folded line still ends its own (now empty) row, which the next method flattens.
    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes chars: UnsafePointer<Int>, font: NSFont,
                       forGlyphRange range: NSRange) -> Int {
        guard !ranges.isEmpty, let storage = lm.textStorage else { return 0 }
        let text = storage.string as NSString
        var changed = false
        let out = (0..<range.length).map { i -> NSLayoutManager.GlyphProperty in
            var p = props[i]
            if hides(chars[i]), text.character(at: chars[i]) != 10 {
                p.insert(.null)
                changed = true
            }
            return p
        }
        guard changed else { return 0 }
        out.withUnsafeBufferPointer {
            lm.setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: chars, font: font, forGlyphRange: range)
        }
        return range.length
    }

    /// A folded line's row has no height, so the rows after it close up.
    func layoutManager(_ lm: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        guard !ranges.isEmpty, hides(lm.characterIndexForGlyph(at: range.location)) else { return false }
        rect.pointee.size.height = 0
        used.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }
}

import AppKit

/// Folded text: runs of whole lines hidden from view, never from the file. The lines stay in
/// the text storage (saving, syncing, line numbers and SyncTeX all see them); the layout manager
/// gives their characters no glyphs and their rows no height, as Xcode and VS Code fold code.
///
/// As the layout manager's delegate it also keeps rows alike (see `row`).
final class Folds: NSObject, NSLayoutManagerDelegate {
    /// Every row's height and baseline, the text font's. A character the font lacks (ℏ, 中) comes from
    /// another font, whose own measures would push its row away from the next.
    var row: (height: CGFloat, baseline: CGFloat)?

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
        let text = storage.mutableString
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

    /// A folded line's row has no height, so the rows after it close up; every other has `row`'s, below
    /// any space its paragraph has before it.
    func layoutManager(_ lm: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in container: NSTextContainer, forGlyphRange range: NSRange) -> Bool {
        if ranges.isEmpty, rect.pointee.height == row?.height { return false }
        let char = lm.characterIndexForGlyph(at: range.location)
        guard hides(char) else {
            guard let row, let storage = lm.textStorage else { return false }
            var before: CGFloat = 0
            if char == 0 || storage.mutableString.character(at: char - 1) == 10 {
                before = (storage.attribute(.paragraphStyle, at: char, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacingBefore ?? 0
            }
            let height = before + row.height
            guard abs(rect.pointee.height - height) > 0.01 else { return false }
            used.pointee.size.height += height - rect.pointee.height
            rect.pointee.size.height = height
            baselineOffset.pointee = before + row.baseline
            return true
        }
        rect.pointee.size.height = 0
        used.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }
}

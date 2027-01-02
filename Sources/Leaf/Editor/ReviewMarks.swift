import AppKit

/// A comment or a tracked change at its place in the open file (`Reviewing.Item`): the text it is on or put in, and
/// where text was taken out.
struct ReviewMark: Equatable {
    enum Kind { case comment, added, removed }
    struct Piece: Equatable {
        let kind: Kind
        var range: NSRange
    }

    let id: String
    private(set) var pieces: [Piece]

    /// Nil if the text here is too short for it: it was meant for an earlier one.
    init?(_ item: Reviewing.Item, in length: Int) {
        id = item.id
        pieces = item.thread == nil ? item.changes.map { Piece(kind: $0.inserts ? .added : .removed, range: $0.range) }
            : [Piece(kind: .comment, range: item.range)]
        guard pieces.allSatisfy({ NSMaxRange($0.range) <= length }) else { return nil }
    }

    var range: NSRange { pieces.map(\.range).reduce(pieces[0].range, NSUnionRange) }

    /// The mark after an edit that replaced `edited.length - delta` characters at `edited.location` with `edited`, until
    /// the document says what the edit made of it.
    func moved(by edited: NSRange, delta: Int) -> ReviewMark {
        let oldEnd = NSMaxRange(edited) - delta
        func moved(_ r: NSRange) -> NSRange {
            let start = r.location >= oldEnd ? r.location + delta : min(r.location, NSMaxRange(edited))
            let end = NSMaxRange(r) > edited.location && NSMaxRange(r) >= oldEnd ? NSMaxRange(r) + delta : min(NSMaxRange(r), NSMaxRange(edited))
            return NSRange(location: start, length: max(end - start, 0))
        }
        var m = self
        m.pieces = pieces.map { Piece(kind: $0.kind, range: moved($0.range)) }
        return m
    }
}

extension ReviewMark.Kind {
    func color(_ s: Signals) -> NSColor {
        switch self {
        case .comment: return s.warning
        case .added: return s.added
        case .removed: return s.error
        }
    }
}

extension LeafTextView {
    /// Behind the text: a tint and a line under what a comment is on and under what was put in, a small flag where text
    /// was taken out. Fainter than what the compiler marks, so that the code's colours stay as they are.
    func drawReviewMarks(in rect: NSRect) {
        guard !reviewMarks.isEmpty, let shown = shownCharacters(in: rect.insetBy(dx: 0, dy: -4)) else { return }
        for mark in reviewMarks {
            for piece in mark.pieces where !folds.hides(piece.range.location) {
                let color = piece.kind.color(signals), tint = piece.kind == .comment ? signals.highlight : color.withAlphaComponent(0.13)
                if piece.kind == .removed {
                    guard let flag = flag(at: piece.range.location, in: shown) else { continue }
                    color.setFill()
                    NSRect(x: flag.midX - 0.75, y: flag.minY, width: 1.5, height: flag.height).fill()
                    let top = NSBezierPath()
                    top.move(to: NSPoint(x: flag.minX, y: flag.minY))
                    top.line(to: NSPoint(x: flag.maxX, y: flag.minY))
                    top.line(to: NSPoint(x: flag.midX, y: flag.minY + flag.width * 0.7))
                    top.fill()
                } else if let part = piece.range.clipped(to: shown), part.length > 0 {
                    for (line, _) in rowRects(part) {
                        tint.withAlphaComponent(tint.alphaComponent * (mark.id == activeReview ? 1.7 : 1)).setFill()
                        line.fill()
                        color.withAlphaComponent(0.8).setFill()
                        NSRect(x: line.minX, y: line.maxY - 1.5, width: line.width, height: 1.5).fill()
                    }
                }
            }
        }
    }

    /// The area of the flag for text taken out before the character `at`, if that is among `shown`.
    private func flag(at: Int, in shown: NSRange) -> NSRect? {
        let n = nsString.length
        guard n > 0, at >= shown.location, at <= NSMaxRange(shown) else { return nil }
        let place: NSRect
        if at < n {
            guard let caret = rowRects(NSRange(location: at, length: 0)).first?.rect else { return nil }
            place = caret
        } else if let last = layoutManager?.extraLineFragmentRect, !last.isEmpty {
            place = last.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        } else {
            guard let last = rowRects(NSRange(location: n - 1, length: 1)).first?.rect else { return nil }
            place = NSRect(x: last.maxX, y: last.minY, width: 0, height: last.height)
        }
        return NSRect(x: place.minX - 3.5, y: place.minY, width: 7, height: place.height)
    }

    /// The comment or change at `p`: a flag first, then the shortest piece of text.
    func review(at p: NSPoint) -> ReviewMark? {
        guard !reviewMarks.isEmpty, let shown = shownCharacters(in: NSRect(x: 0, y: p.y, width: 1, height: 1)) else { return nil }
        let here = reviewMarks.flatMap { m in m.pieces.map { (mark: m, piece: $0) } }.filter { !folds.hides($0.piece.range.location) }
        if let flagged = here.first(where: { $0.piece.kind == .removed && flag(at: $0.piece.range.location, in: shown)?.insetBy(dx: -2, dy: 0).contains(p) == true }) {
            return flagged.mark
        }
        return here.filter { h in
            h.piece.range.clipped(to: shown).map { $0.length > 0 && rowRects($0).contains { $0.rect.contains(p) } } == true
        }.min { $0.piece.range.length < $1.piece.range.length }?.mark
    }
}

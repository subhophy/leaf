import AppKit

/// A coauthor's caret in the open file: a bar in their own colour, with their name over it for a moment
/// when it comes, or moves after a while.
struct CoauthorCaret: Equatable {
    let who: Coauthor
    /// The character it stands before.
    var at: Int
    /// When it last moved, and when its name was put up.
    var moved = Date(), named = Date()

    static let naming: TimeInterval = 3, still: TimeInterval = 10
    var showsName: Bool { Date().timeIntervalSince(named) < Self.naming }

    /// Where it is after an edit elsewhere in the text (see `IssueMark.moved`); one inside the old text goes to the end of the new.
    func moved(by edited: NSRange, delta: Int) -> CoauthorCaret {
        guard at > edited.location else { return self }
        var c = self
        c.at = max(NSMaxRange(edited), at + delta)
        return c
    }

    /// The same colour for a person each time: hues spread round the circle, all as strong, darker on a light page.
    static func color(_ person: String, dark: Bool) -> NSColor {
        let hue = person.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value } % 12
        return NSColor(hue: (CGFloat(hue) + 0.5) / 12, saturation: dark ? 0.55 : 0.85, brightness: dark ? 0.95 : 0.7, alpha: 1)
    }
}

extension LeafTextView {
    /// Show the carets of `people`, where they are.
    func show(_ people: [Coauthor]) {
        coauthors = people.map { p in
            let at = min(p.at, nsString.length)
            guard let last = coauthors.first(where: { $0.who.id == p.id }) else { return CoauthorCaret(who: p, at: at) }
            if last.who == p { return last }                          // it went along with the text since
            if last.at == at { return CoauthorCaret(who: p, at: at, moved: last.moved, named: last.named) }     // told of having gone along
            let now = Date(), wasStill = now.timeIntervalSince(last.moved) > CoauthorCaret.still
            return CoauthorCaret(who: p, at: at, moved: now, named: wasStill ? now : last.named)
        }
    }

    /// The carets changed: draw anew where they were and where they are. Not at once, as the text may be
    /// in the middle of a change.
    func redrawCoauthors() {
        guard caretsDue == nil else { return }
        caretsDue = Task { [weak self] in
            self?.caretsDue = nil
            guard let self else { return }
            let reach = 2 * (self.font?.pointSize ?? 0)               // the names, over or under them
            for r in self.shownCarets + self.coauthors.compactMap({ self.caretRect(at: $0.at) }) {
                self.setNeedsDisplay(NSRect(x: 0, y: r.minY - reach, width: self.bounds.width, height: r.height + 2 * reach))
            }
        }
        namesFade?.cancel()
        guard coauthors.contains(where: \.showsName) else { return }
        namesFade = Task { [weak self] in                             // once the names' time is over
            try? await Task.sleep(for: .seconds(CoauthorCaret.naming + 0.1))
            if !Task.isCancelled { self?.namesFade = nil; self?.redrawCoauthors() }
        }
    }

    /// Where a caret before the character `at` stands, if that is on show.
    private func caretRect(at: Int) -> NSRect? {
        guard let window, at <= nsString.length, !folds.hides(at), let shown = shownCharacters(in: visibleRect),
              at >= shown.location, at <= NSMaxRange(shown) else { return nil }
        return convert(window.convertFromScreen(firstRect(forCharacterRange: NSRange(location: at, length: 0), actualRange: nil)), from: nil)
    }

    func drawCoauthors() {
        guard !coauthors.isEmpty || !shownCarets.isEmpty else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        shownCarets = []
        for c in coauthors {
            guard let at = caretRect(at: c.at) else { continue }
            shownCarets.append(at)
            CoauthorCaret.color(c.who.person, dark: dark).setFill()
            NSRect(x: at.minX - 1, y: at.minY, width: 2, height: at.height).fill()
            guard c.showsName, !c.who.name.isEmpty else { continue }
            let name = NSAttributedString(string: c.who.name, attributes: [
                .font: NSFont.systemFont(ofSize: max(9, (font?.pointSize ?? 13) * 0.7), weight: .medium),
                .foregroundColor: dark ? NSColor.black : NSColor.white])
            let size = name.size()
            var flag = NSRect(x: at.minX - 1, y: at.minY - size.height - 1, width: size.width + 8, height: size.height + 1)
            // Under the caret where the title bar would cover it.
            if flag.minY < visibleRect.minY + (enclosingScrollView?.contentView.contentInsets.top ?? 0) { flag.origin.y = at.maxY }
            flag.origin.x = max(0, min(flag.minX, bounds.maxX - flag.width))
            NSBezierPath(roundedRect: flag, xRadius: 3, yRadius: 3).fill()
            name.draw(at: NSPoint(x: flag.minX + 4, y: flag.minY + 0.5))
        }
    }
}

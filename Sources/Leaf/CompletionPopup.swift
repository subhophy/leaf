import AppKit

/// Completion at the caret, as in Xcode: what you type is matched against the names the project
/// knows (`Completions`), and a small list under the name offers the best, each with a word about
/// it. ↑ ↓ choose, Tab or Return takes one, Esc closes the list (or opens it, as Esc does in any
/// Mac text view), and typing on narrows it. It opens by itself once a command has a letter or an
/// argument that holds a name is opened, unless Autocomplete is off in Settings.
@MainActor
final class Completer {
    private weak var textView: LeafTextView?
    /// What can be offered, as it is now.
    var table: () -> Completions? = { nil }
    /// Open by itself as you type (else only with Esc).
    var automatic = true
    var style = CompletionList.Style() { didSet { list.style = style } }

    private var context: CompletionContext?
    private let list = CompletionList()
    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.contentView = self.list
        return p
    }()
    private let observers = Observers()

    init(_ textView: LeafTextView) {
        self.textView = textView
        list.onPick = { [weak self] i in
            guard let self, self.list.items.indices.contains(i) else { return }
            _ = self.accept(self.list.items[i])
        }
    }

    var isShowing: Bool { context != nil }

    /// Match again after the text or the caret changed. The list opens by itself after typing a
    /// command's letter or into an argument that holds a name (`opening`), and when the caret
    /// comes to an empty one, such as `\ref{}` or after a comma in `\cite{a,}`, by a click or a key;
    /// walking through names already written leaves it closed. `explicit`: asked for with Esc.
    func update(opening: Bool, explicit: Bool = false) {
        guard isShowing || explicit || automatic else { return }
        guard let tv = textView, tv.selectedRange().length == 0, let table = table(),
              let found = CompletionContext.at(tv.selectedRange().location, in: tv.string as NSString) else { return close() }
        let wanted = explicit || isShowing || (tv.window?.firstResponder === tv
            && (found.inArgument && found.range.length == 0 || opening && (found.inArgument || !found.typed.isEmpty)))
        guard wanted else { return close() }
        guard found != context else { return }
        let ns = tv.string as NSString
        let items = table.matches(for: found, first: found.command == "end" ? Self.innermostOpen(before: found.range.location, in: ns) : nil)
        // Nothing left to add to what is there; nothing matches a name being typed. An empty
        // argument (or Esc) with nothing to offer says so, so the list's silence isn't a mystery.
        let there = ns.substring(with: found.range)
        if items.isEmpty ? !(explicit || found.typed.isEmpty) : !(explicit || items.contains { $0.name != there }) { return close() }
        context = found
        list.note = Self.nothing(for: found.slot)
        list.prefix = found.inArgument ? "" : "\\"
        list.typed = found.typed
        list.items = items
        show(at: NSRange(location: found.range.location - list.prefix.utf16.count, length: 0), in: tv)
    }

    /// What the list says when there is nothing to offer.
    private static func nothing(for slot: CompletionContext.Slot) -> String {
        switch slot {
        case .names(.label): return "No labels in this project yet"
        case .names(.citation): return "No references in this project yet"
        case .files: return "No such files in this project"
        default: return "Nothing to offer"
        }
    }

    /// Esc: close the list, or open it. False when there is nothing to complete at the caret.
    func toggle() -> Bool {
        if isShowing { close(); return true }
        update(opening: true, explicit: true)
        return isShowing
    }

    func close() {
        guard isShowing else { return }
        context = nil
        observers.removeAll()
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// A key's command while the list is open; true if the list took it.
    func handle(_ selector: Selector) -> Bool {
        guard isShowing else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): list.move(by: -1)
        case #selector(NSResponder.moveDown(_:)): list.move(by: 1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): list.move(by: -CompletionList.rows)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): list.move(by: CompletionList.rows)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)): close()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
            guard list.items.indices.contains(list.selected) else { close(); return false }
            return accept(list.items[list.selected])
        default: return false
        }
        return true
    }

    /// Put `item` in place of the name typed. In an argument it also closes the argument, and a
    /// `\begin{…}` alone on its line, with no `\end` for it yet, gets one. One undo step. False
    /// (the key goes on to the text) when it would change nothing.
    private func accept(_ item: Completion) -> Bool {
        guard let tv = textView, let context else { return false }
        close()
        let ns = tv.string as NSString
        var range = context.range, insert = item.name
        var caret = range.location + insert.utf16.count
        if context.inArgument {
            let next = NSMaxRange(range) < ns.length ? ns.character(at: NSMaxRange(range)) : 0
            if next != 44 {                                                  // not before a `,`: close the argument
                if next == 125 { range.length += 1 }
                insert += "}"
                caret += 1
            }
            if context.command == "begin", let indent = Self.indentForEnd(of: insert, replacing: range, in: ns) {
                insert += "\n" + indent + "\n" + indent + "\\end{" + item.name + "}"
                caret += 1 + indent.utf16.count
            }
        }
        guard insert != ns.substring(with: range) else { return false }
        guard tv.shouldChangeText(in: range, replacementString: insert) else { return true }
        tv.textStorage?.replaceCharacters(in: range, with: insert)
        tv.didChangeText()
        tv.undoManager?.setActionName("Completion")
        tv.setSelectedRange(NSRange(location: caret, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        return true
    }

    /// The indent of a `\begin{…}` about to be completed (`insert` in place of `range`), if it
    /// gets an `\end`: when nothing follows it on its line and nothing ends it yet.
    private static func indentForEnd(of insert: String, replacing range: NSRange, in ns: NSString) -> String? {
        let line = ns.lineRange(for: range)
        var contentsEnd = 0
        ns.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: range)
        let rest = ns.substring(with: NSRange(location: NSMaxRange(range), length: max(contentsEnd - NSMaxRange(range), 0)))
        let head = ns.substring(with: NSRange(location: line.location, length: range.location - line.location))
        guard rest.allSatisfy(\.isWhitespace), let begin = head.range(of: "\\begin", options: .backwards) else { return nil }
        let start = line.location + head[..<begin.lowerBound].utf16.count
        let completed = ns.replacingCharacters(in: range, with: insert) as NSString
        if let mark = Delimiters(completed).mark(at: start + 1), mark.range.location == start { return nil }
        return String(head.prefix { $0 == " " || $0 == "\t" })
    }

    /// The innermost environment open at `location`: the first one an `\end{` closes.
    private static func innermostOpen(before location: Int, in ns: NSString) -> String? {
        let before = ProjectNames.uncommented(ns.substring(to: location))
        var open: [String] = []
        environment.enumerateMatches(in: before, range: NSRange(location: 0, length: (before as NSString).length)) { m, _, _ in
            guard let m else { return }
            let name = (before as NSString).substring(with: m.range(at: 2))
            if (before as NSString).substring(with: m.range(at: 1)) == "begin" { open.append(name) }
            else if let i = open.lastIndex(of: name) { open.removeSubrange(i...) }
        }
        return open.last
    }
    private static let environment = try! NSRegularExpression(pattern: #"\\(begin|end)\s*\{([^}\n]+)\}"#)

    /// The list under the start of the name (above it, near the screen's bottom edge), its names
    /// in line with the text.
    private func show(at start: NSRange, in tv: LeafTextView) {
        guard let window = tv.window else { return close() }
        let caret = tv.firstRect(forCharacterRange: start, actualRange: nil)
        let size = list.fittingSize
        var origin = NSPoint(x: caret.minX - CompletionList.inset, y: caret.minY - size.height - 2)
        if let screen = window.screen?.visibleFrame {
            if origin.y < screen.minY { origin.y = caret.maxY + 2 }
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        list.needsDisplay = true
        guard panel.parent == nil else { return }
        window.addChildWindow(panel, ordered: .above)
        // Gone once the text scrolls, the window loses the keyboard, or the editor does.
        if let clip = tv.enclosingScrollView?.contentView {
            observers.observe(NSView.boundsDidChangeNotification, object: clip) { [weak self] _ in
                MainActor.assumeIsolated { self?.followScroll() }
            }
        }
        observers.observe(NSWindow.didResignKeyNotification, object: window) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// The caret's line scrolled: the list goes with it while it is in view.
    private func followScroll() {
        guard let tv = textView, let context else { return }
        let r = tv.firstRectInView(context.range)
        guard tv.visibleRect.contains(NSPoint(x: r.minX, y: r.midY)) else { return close() }
        show(at: NSRange(location: context.range.location - list.prefix.utf16.count, length: 0), in: tv)
    }
}

private extension NSTextView {
    /// A range's first rect in this view's coordinates.
    func firstRectInView(_ range: NSRange) -> NSRect {
        guard let window else { return .zero }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        return convert(window.convertFromScreen(screen), from: nil)
    }
}

/// The list itself: a few rows in the editor's font and colours, each a name (the letters typed
/// stronger) and, at the right, a word about it.
final class CompletionList: NSView {
    struct Style {
        var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        var background = NSColor.textBackgroundColor, text = NSColor.textColor, detail = NSColor.secondaryLabelColor
        var mark = NSColor.controlAccentColor, selection = NSColor.selectedTextBackgroundColor
    }
    var style = Style() { didSet { needsDisplay = true } }
    var items: [Completion] = [] { didSet { selected = 0; top = 0; needsDisplay = true } }
    /// Shown, dimmed, in place of rows when there are none.
    var note = ""
    /// Shown before each name: a backslash for commands.
    var prefix = ""
    var typed = ""
    private(set) var selected = 0
    private var top = 0
    var onPick: ((Int) -> Void)?

    static let rows = 6
    /// From the list's edge to its names' text.
    static let inset: CGFloat = 10
    private var rowHeight: CGFloat { (style.font.ascender - style.font.descender + style.font.leading).rounded(.up) + 6 }
    private var detailFont: NSFont { .systemFont(ofSize: max(style.font.pointSize - 2, 10)) }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func move(by n: Int) {
        guard !items.isEmpty else { return }
        selected = min(max(selected + n, 0), items.count - 1)
        if selected < top { top = selected } else if selected >= top + Self.rows { top = selected - Self.rows + 1 }
        needsDisplay = true
    }

    /// As wide as the widest row of the first screenful or so (within limits), as tall as the rows shown.
    override var fittingSize: NSSize {
        let names = items.prefix(40).map { (prefix + $0.name as NSString).size(withAttributes: [.font: style.font]).width }
        let details = items.prefix(40).map { $0.detail.isEmpty ? 0 : ($0.detail as NSString).size(withAttributes: [.font: detailFont]).width + 24 }
        let widest = zip(names, details).map(+).max() ?? (note as NSString).size(withAttributes: [.font: detailFont]).width
        return NSSize(width: min(max(widest + 2 * Self.inset, 200), 520), height: CGFloat(min(max(items.count, 1), Self.rows)) * rowHeight + 8)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        style.background.setFill()
        shape.fill()
        style.text.withAlphaComponent(0.14).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        if items.isEmpty {
            let f = detailFont
            NSAttributedString(string: note, attributes: [.font: f, .foregroundColor: style.detail])
                .draw(at: NSPoint(x: Self.inset, y: 4 + (rowHeight - (f.ascender - f.descender)) / 2))
            return
        }
        let strong = NSFontManager.shared.convert(style.font, toHaveTrait: .boldFontMask)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        for (row, i) in (top..<min(top + Self.rows, items.count)).enumerated() {
            let r = NSRect(x: 4, y: 4 + CGFloat(row) * rowHeight, width: bounds.width - 8, height: rowHeight)
            if i == selected {
                style.selection.setFill()
                NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            }
            let item = items[i]
            let name = NSMutableAttributedString(string: prefix + item.name,
                                                 attributes: [.font: style.font, .foregroundColor: style.text, .paragraphStyle: paragraph])
            for at in Completions.marked(item.name, typed: typed) {
                name.addAttributes([.font: strong, .foregroundColor: style.mark], range: NSRange(location: prefix.utf16.count + at, length: 1))
            }
            let nameWidth = min(name.size().width, r.width - 2 * (Self.inset - 4))
            let baselineBox = { (font: NSFont) in NSRect(x: 0, y: r.midY - (font.ascender - font.descender) / 2, width: 0, height: font.ascender - font.descender) }
            var box = baselineBox(style.font)
            name.draw(with: NSRect(x: r.minX + Self.inset - 4, y: box.minY, width: nameWidth, height: box.height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            guard !item.detail.isEmpty else { continue }
            box = baselineBox(detailFont)
            let room = r.maxX - (Self.inset - 4) - (r.minX + Self.inset - 4 + nameWidth + 16)
            guard room > 24 else { continue }
            let right = NSMutableParagraphStyle()
            right.lineBreakMode = .byTruncatingTail
            right.alignment = .right
            NSAttributedString(string: item.detail, attributes: [.font: detailFont, .foregroundColor: style.detail, .paragraphStyle: right])
                .draw(with: NSRect(x: r.maxX - (Self.inset - 4) - room, y: box.minY, width: room, height: box.height),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        // More below or above: a thin bar at the right edge shows where the rows shown are.
        if items.count > Self.rows {
            let track = bounds.insetBy(dx: 0, dy: 8)
            let h = max(track.height * CGFloat(Self.rows) / CGFloat(items.count), 16)
            let y = track.minY + (track.height - h) * CGFloat(top) / CGFloat(items.count - Self.rows)
            style.detail.withAlphaComponent(0.5).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.maxX - 5, y: y, width: 2.5, height: h), xRadius: 1.25, yRadius: 1.25).fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y - 4
        let i = top + Int(y / rowHeight)
        guard y >= 0, items.indices.contains(i) else { return }
        selected = i
        needsDisplay = true
        onPick?(i)
    }

    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? Int((-event.scrollingDeltaY / rowHeight).rounded()) : Int(-event.scrollingDeltaY.rounded())
        guard step != 0, items.count > Self.rows else { return }
        top = min(max(top + step, 0), items.count - Self.rows)
        needsDisplay = true
    }
}

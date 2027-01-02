import AppKit
import SwiftUI

/// The cards of a file's comments and changes beside its text, each at its line, as far as there is room: a card moves
/// down for those before it, except that the one you chose stands at its own line and the others make way, as far as
/// there is room above it. Only cards near what shows are made.
final class ReviewColumn: NSView {
    /// What the column takes from the text, and the least width of an editor that has room for it.
    static let width: CGFloat = 272, leastEditor: CGFloat = 560
    private static let gap: CGFloat = 8, inset: CGFloat = 12

    weak var textView: LeafTextView?
    /// The card of a comment or change, by its id.
    var content: ((String) -> AnyView)? { didSet { remake() } }

    /// Where each card belongs: the top of its line.
    private var lines: [(id: String, y: CGFloat)] = []
    private var cards: [String: NSView] = [:], heights: [String: CGFloat] = [:]
    private var isDue = false, isPlacing = false

    override var isFlipped: Bool { true }
    /// Between the cards, a click goes to the text.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard window != nil, let clip = textView?.enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        arrangeSoon()
    }

    @objc private func scrolled() { if !isDue { place() } }

    /// Make every card anew (the theme changed).
    private func remake() {
        cards.values.forEach { $0.removeFromSuperview() }
        cards = [:]
        arrangeSoon()
    }

    /// The marks or the lines moved. Not at once: the text may be in the middle of a change or of its layout.
    func arrangeSoon() {
        guard !isDue else { return }
        isDue = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isDue = false
            guard let tv = textView else { return }
            lines = tv.reviewMarks.filter { !tv.folds.hides($0.range.location) }.map { m in
                (m.id, tv.nsString.length == 0 ? 0 : tv.row(of: min(m.range.location, tv.nsString.length - 1)).minY)
            }
            place()
        }
    }

    /// The top of each card.
    private func tops() -> [CGFloat] {
        func height(_ i: Int) -> CGFloat { (heights[lines[i].id] ?? 90) + Self.gap }
        var tops: [CGFloat] = []
        for (i, line) in lines.enumerated() { tops.append(i == 0 ? line.y : max(line.y, tops[i - 1] + height(i - 1))) }
        guard let chosen = lines.firstIndex(where: { $0.id == textView?.activeReview }) else { return tops }
        tops[chosen] = max(lines[chosen].y, (0..<chosen).reduce(min(lines[0].y, lines[chosen].y)) { $0 + height($1) })
        for i in stride(from: chosen - 1, through: 0, by: -1) { tops[i] = min(tops[i], tops[i + 1] - height(i)) }
        for i in lines.indices.dropFirst(chosen + 1) { tops[i] = max(lines[i].y, tops[i - 1] + height(i - 1)) }
        return tops
    }

    private func place() {
        guard let content, let shown = textView?.visibleRect, !isPlacing else { return }
        isPlacing = true
        defer { isPlacing = false }
        let near = shown.insetBy(dx: 0, dy: -shown.height / 2)
        var kept: Set<String> = []
        // A card just made may be taller or shorter than thought, which moves the next ones.
        for _ in 0..<4 {
            let before = heights
            for (line, top) in zip(lines, tops()) {
                let id = line.id, frame = NSRect(x: 0, y: top, width: bounds.width - Self.inset, height: heights[id] ?? 90)
                guard frame.intersects(NSRect(x: 0, y: near.minY, width: bounds.width, height: near.height)) else { continue }
                kept.insert(id)
                if let card = cards[id] { card.frame = frame; continue }
                let host = NSHostingView(rootView: content(id)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(GeometryReader { [weak self] g in
                        Color.clear.onChange(of: g.size.height, initial: true) { _, h in self?.measured(id, h) }
                    })
                    .frame(maxHeight: .infinity, alignment: .top))
                host.sizingOptions = []
                host.safeAreaRegions = []
                host.frame = frame
                cards[id] = host
                addSubview(host)
                host.layoutSubtreeIfNeeded()
            }
            if heights == before { break }
        }
        // Those gone or far away go, but not one being written in.
        let writing = window?.firstResponder as? NSView
        for (id, card) in cards where !kept.contains(id) && writing?.isDescendant(of: card) != true {
            card.removeFromSuperview()
            cards[id] = nil
        }
    }

    private func measured(_ id: String, _ height: CGFloat) {
        guard heights[id] != height else { return }
        heights[id] = height
        if !isPlacing { DispatchQueue.main.async { [weak self] in self?.place() } }
    }
}

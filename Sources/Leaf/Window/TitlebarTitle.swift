import AppKit
import SwiftUI

/// A window's title, moved with the panes. AppKit draws the title and moves it its own way as the
/// panes change, the sidebar comes or goes or its edge is dragged: late, in steps, not with the
/// panes. So on the way it is shown where it should be, by its layer (`slideContent`), and with it
/// what stands with it on the bar: its pill and the controls after it, which are placed once
/// (`Place.behind`, `carry`), and the control before it (`TitlebarBacking.Mark`), which
/// AppKit moves too.
///
/// It rests a fixed way from where the panes start (`Rests.inset`), but never before a fixed place
/// past the window buttons (`floor`), as AppKit has it; both are noted whenever it has held still,
/// with how far after the control before it (`lead`).
@MainActor final class TitlebarTitle {
    /// The title's text (not its field, which can be wider) where it rests or will, in the title
    /// bar's coordinates; how far that is `ahead` of where AppKit has it; the `room` its field
    /// has there (on the way AppKit may squeeze it, so then none is told); and how far `behind` it
    /// what is carried with it is placed: while an edge is dragged, where it last rested, as every
    /// frame moved in the title bar has AppKit lay the whole bar out again.
    struct Place: Equatable { var field: NSTextField, text: NSRect, ahead: CGFloat, room: CGFloat, behind: CGFloat }

    /// Where AppKit rests a title (the same in every window): `floor` by whether the PDF shows
    /// alone, as the window then has no sidebar button before the title. Kept from one launch to
    /// the next, so even the first toggle after a launch knows them.
    private struct Rests: Codable, Equatable { var inset: CGFloat?, lead: CGFloat?, floor: [Bool: CGFloat] = [:] }
    private static var known = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Rests.self, from: $0) } ?? Rests() {
        didSet { if known != oldValue { UserDefaults.standard.set(try? JSONEncoder().encode(known), forKey: key) } }
    }
    private static let key = "titlebarTitlePlaces"

    private static let titles = NSMapTable<NSWindow, TitlebarTitle>.weakToStrongObjects()
    static func of(_ window: NSWindow) -> TitlebarTitle {
        if let known = titles.object(forKey: window) { return known }
        let title = TitlebarTitle(window)
        titles.setObject(title, forKey: window)
        return title
    }

    /// The room between the title and what follows it.
    static let gap = TitlebarStrip<EmptyView>.spacing / 2

    private weak var window: NSWindow?
    private init(_ window: NSWindow) { self.window = window }

    /// The system's field with the title (it makes a new one with each title).
    var field: NSTextField? {
        guard let w = window else { return nil }
        if let f = found, f.window != nil, f.stringValue == w.title, !f.isHiddenOrHasHiddenAncestor { return f }
        found = TitleMenu.titleField(in: w)
        return found
    }
    private weak var found: NSTextField?

    /// The widest the title may be: up to what else is on the bar, set as that is placed
    /// (`TitlebarHost`). AppKit knows only the window's end.
    var limit = CGFloat.infinity { didSet { if limit != oldValue { _ = place() } } }

    /// The text's width as shown, measured once per title, font and limit (AppKit gives a new field
    /// its font later). A longer one is shortened in its middle, which keeps a file's extension, and
    /// is whole in its tooltip.
    private func width(of field: NSTextField) -> CGFloat {
        // (A title with room to spare is as wide whatever the limit, which changes with every step of a drag.)
        if let m = measured, m.field === field, m.text == field.stringValue, m.font == field.font,
           m.limit == limit || max(m.width, m.whole) <= min(m.limit, limit) { return m.width }
        let text = field.attributedStringValue, whole = text.size().width, line = CTLineCreateWithAttributedString(text)
        let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: text.length > 0 ? text.attributes(at: 0, effectiveRange: nil) : nil))
        let short = whole > limit ? CTLineCreateTruncatedLine(line, limit, .middle, dots) : nil
        let width = short.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? whole
        measured = (field, field.stringValue, field.font, limit, whole, width)
        field.lineBreakMode = .byTruncatingMiddle
        field.toolTip = short == nil ? nil : field.stringValue
        if narrows?.firstItem !== field {
            narrows?.isActive = false
            narrows = field.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        }
        // (The field has a little room of its own around the text.)
        narrows?.constant = (width + field.intrinsicContentSize.width - whole).rounded(.up)
        narrows?.isActive = short != nil
        return width
    }
    /// How wide the title is with nothing left out (measured as it is placed).
    var whole: CGFloat { measured?.whole ?? .infinity }
    private var measured: (field: NSTextField, text: String, font: NSFont?, limit: CGFloat, whole: CGFloat, width: CGFloat)?
    private var narrows: NSLayoutConstraint?

    /// The control before the title, and its middle where it rests or will, in the title bar's coordinates.
    func leading() -> CGFloat? {
        guard let window, let bar = window.standardWindowButton(.closeButton)?.superview,
              let mark = TitlebarBacking.mark(in: window) else { return nil }
        guard !rests, let last, let lead = Self.known.lead else { return bar.convert(mark.bounds, from: mark).midX }
        return last.text.minX - lead
    }

    /// The views that carry the title and the control before it, up to the title bar: when any of
    /// them moves, so do they.
    private var chain: [NSView] = [], leadChain: [NSView] = []
    private let moves = Observers()
    /// What moves with the title: see `carry`.
    private let carried = NSHashTable<NSView>.weakObjects()
    private lazy var glide = Glide { [weak self] in _ = self?.place() }

    /// Whether the title is where AppKit has it, the panes still.
    private(set) var rests = true
    private var last: Place?
    /// Where the title last rested or was to rest, for what is carried with it.
    private var rested: CGFloat?
    /// Where the panes start, and since when.
    private var panes: (start: CGFloat, since: CFTimeInterval)?
    /// The title's own place among still panes, and since when.
    private var own: (x: CGFloat, since: CFTimeInterval)?
    /// How long the panes and the title hold still at rest.
    static let still: CFTimeInterval = 0.1

    /// Shows `view`, placed by `place`, with the title on its way.
    func carry(_ view: NSView) {
        carried.add(view)
        view.slideContent(offset)
    }
    /// How far what is carried is drawn from its place.
    private var offset: CGFloat = 0
    /// How far the control before the title is drawn from its place.
    private(set) var leadOffset: CGFloat = 0

    /// Where the title rests or will; and shows it on its way there. Asked as the bar is laid out,
    /// each frame of a glide, and as AppKit moves the title.
    func place() -> Place? {
        guard let bar = window?.standardWindowButton(.closeButton)?.superview, let field else { return nil }
        let x = bar.convert(field.bounds, from: field).minX
        let goal = bar.window === window ? wayPoint(from: x, in: bar) : nil
        var text = bar.convert(field.bounds, from: field)
        let room = goal == nil ? text.width : .infinity
        text.origin.x = goal ?? x
        text.size.width = min(width(of: field), room)
        let mark = window.flatMap(TitlebarBacking.mark(in:))
        follow(field, after: mark, in: bar)

        // Shown on whole device pixels on the way; at its own place there. (Should that turn out
        // other than foreseen, the last bit glides too.)
        let split = window.flatMap(LeafSplitView.panes(of:)), settled = split?.settled() != nil
        var shown = glide.follow([text.minX], on: bar, glides: goal != nil || !rests, jump: 0.5,
                                 pace: split?.pace, rides: goal != nil && !settled)[0]
        if shown != text.minX { shown = bar.backingAlignedRect(NSRect(x: shown, y: 0, width: 1, height: 1), options: .alignAllEdgesNearest).minX }
        // (By the title bar's own view that holds it, which clips nothing on the way.)
        chain.dropLast(chain.count > 1 ? 1 : 0).last?.slideContent(shown - x)
        // Placed where the title rests, or will if that is known; else, an edge being dragged, where it last did.
        if goal == nil || settled { rested = text.minX }
        let behind = text.minX - (rested ?? text.minX)
        offset = shown - text.minX + behind
        carried.allObjects.forEach { $0.slideContent(offset) }
        // The control before it, one for one (by the toolbar's item that holds it).
        // As the bar takes its size, another view may be that item: the one before goes back to its place.
        if let mark {
            let item = leadChain.last { $0.bounds.width < bar.bounds.width }
            let lead = goal == nil && offset == 0 ? nil : Self.known.lead
            let dx = lead.map { shown - $0 - bar.convert(mark.bounds, from: mark).midX } ?? 0
            leadOffset = dx
            for v in leadChain where v === item || !chain.contains(v) { v.slideContent(v === item ? dx : 0) }
        }

        let place = Place(field: field, text: text, ahead: text.minX - x, room: room, behind: behind), wasStill = rests
        rests = goal == nil
        if place != last || rests != wasStill {
            last = place
            if let window { NotificationCenter.default.post(name: .titlebarTitleMoved, object: window) }
        }
        return place
    }

    /// Where the title, at `x` now, should be while the panes move: by where they will rest, if
    /// that is known (`LeafSplitView.settled`), else by where they are. Nil once they are still.
    private func wayPoint(from x: CGFloat, in bar: NSView) -> CGFloat? {
        guard let split = window.flatMap(LeafSplitView.panes(of:)) else { return nil }
        let now = CACurrentMediaTime(), start = bar.convert(split.bounds, from: split).minX
        if panes.map({ abs($0.start - start) >= 0.5 }) != false { panes = (start, now) }
        if own.map({ abs($0.x - x) >= 0.5 }) != false { own = (x, now) }
        guard let panes, let own else { return nil }
        let settled = split.settled()?.first
        let alone = settled.map { $0.index == 1 } ?? (split.arrangedSubviews.first?.isHidden == true)
        if settled == nil, now - panes.since >= Self.still {
            if now - own.since < Self.still { lookAgain() }
            else {
                if start - bar.bounds.minX < 1 { Self.known.floor[alone] = x } else { Self.known.inset = x - start }
                if let mark = window.flatMap(TitlebarBacking.mark(in:)) { Self.known.lead = x - bar.convert(mark.bounds, from: mark).midX }
            }
            return nil
        }
        lookAgain()
        let ends = settled.map { bar.convert($0.rect, from: split).minX } ?? start
        let buttons = window?.standardWindowButton(.zoomButton).map { bar.convert($0.bounds, from: $0).maxX } ?? bar.bounds.minX
        // (What isn't known yet, from what is: the same way past the window buttons as past the panes' start.)
        guard let inset = Self.known.inset ?? Self.known.floor[alone].map({ $0 - buttons }) else { return x + ends - start }
        return max(ends + inset, Self.known.floor[alone] ?? buttons + inset)
    }

    /// Asks again once all may have held still.
    private func lookAgain() {
        guard !waits else { return }
        waits = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.still) { [weak self] in
            self?.waits = false
            _ = self?.place()
        }
    }
    private var waits = false

    /// Watches the views that carry `title` and `mark`, up to `bar`. At once (no queue): AppKit lays its title
    /// out in the same frame as the rest, which should not show a frame of its own idea of it.
    private func follow(_ title: NSView, after mark: NSView?, in bar: NSView) {
        func carriers(_ v: NSView) -> [NSView] { Array(sequence(first: v, next: \.superview).prefix { $0 !== bar }) }
        let now = carriers(title), before = mark.map(carriers) ?? []
        guard now != chain || before != leadChain else { return }
        (chain + leadChain).forEach { $0.slideContent(0) }
        (chain, leadChain) = (now, before)
        moves.removeAll()
        for v in Set(chain + leadChain) {
            v.postsFrameChangedNotifications = true
            moves.observe(NSView.frameDidChangeNotification, object: v, queue: nil) { [weak self] _ in _ = self?.place() }
        }
    }
}

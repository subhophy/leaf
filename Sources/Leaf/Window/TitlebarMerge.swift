import AppKit
import SwiftUI

/// Focus Mode (View menu): a window's title bar keeps only the sidebar button and Typeset with its
/// issues. Everything else merges into the nearer of those two and comes out of it again
/// (`TitlebarMerge`); where a PDF shows alone, neither is there and nothing lies over the pages, so all of it
/// just fades. Everything the bar does stays in the menu bar.
enum FocusMode {
    static let key = "titlebarFocus"
}

/// How far what leaves a window's title bar in Focus Mode has merged into what stays. It shrinks towards the
/// middle of the nearest pill that stays, everything about that one point by the same scale s: x' = a + s (x − a), so
/// what stood apart stays apart all the way, and the pills that stay never move. s follows the panes'
/// spring (`Glide`), and turned round half way it goes back from where it is.
///
/// Nothing is laid out for it: what leaves keeps its place, only drawn otherwise, then hidden.
@MainActor final class TitlebarMerge: ObservableObject {
    /// Whether all of it is in: the system's title can be taken off the bar.
    @Published private(set) var isIn = UserDefaults.standard.bool(forKey: FocusMode.key)
    private lazy var goesIn = isIn
    /// How much of the way in: 0 out, 1 in.
    private lazy var part: CGFloat = isIn ? 1 : 0
    private lazy var glide = Glide { [weak self] in self?.step() }
    /// The window's controls, and the pills under the title and before it.
    private let hosts = NSHashTable<NSView>.weakObjects()
    private weak var backing: TitlebarBacking.Anchor?

    /// (In thousandths, as `Glide` goes by points.)
    private func along() -> CGFloat { backing.map { glide.follow([goesIn ? 1000 : 0], on: $0, jump: 1)[0] / 1000 } ?? (goesIn ? 1 : 0) }

    func add(_ host: any TitlebarLayer) { hosts.add(host) }
    func add(_ pills: TitlebarBacking.Anchor) {
        guard backing !== pills else { return }
        backing = pills
        _ = along()                      // where it starts from
    }

    func turn(_ merged: Bool) {
        guard merged != goesIn else { return }
        goesIn = merged
        if !merged { isIn = false }
        step()
    }

    private func step() {
        part = along()
        if goesIn, part > 0.97 {          // out of sight by then (`TitlebarMerged.opacity`)
            glide.stop()
            part = 1
            isIn = true
        }
        apply()
    }

    /// Whether anything is drawn other than in its place.
    private var applied = false

    /// Draws everything as far in as it is: at each step, and as the bar is laid out meanwhile.
    func apply() {
        guard part > 0 || applied, let backing, let window = backing.window else { return }
        applied = part > 0
        let hosts = hosts.allObjects.compactMap { $0 as? any TitlebarLayer }.filter { $0.window === window }
        func middle(_ r: NSRect, of v: NSView) -> NSPoint { v.convert(NSPoint(x: r.midX, y: v.bounds.midY), to: nil) }
        // What stays: the control before the title, and the last one of each row that does.
        let stays = [TitlebarBacking.mark(in: window).map { middle($0.bounds, of: $0) }].compactMap { $0 }
            + hosts.compactMap { h in h.goes ? nil : h.cells.last.map { middle($0, of: h) } }
        func merged(from p: NSPoint) -> TitlebarMerged? {
            part > 0 ? TitlebarMerged(part: part, point: stays.min { abs($0.x - p.x) < abs($1.x - p.x) }) : nil
        }
        let title = backing.merge(merged)                   // the title, and what is on its pill
        for h in hosts {
            h.mergeContent(!h.goes ? nil : h.placement == .afterTitle ? title : merged(from: middle(h.bounds, of: h)))
            let hidden = h.goes && part == 1
            if h.isHidden != hidden { h.isHidden = hidden; backing.needsLayout = true }
            let row = h.goes || part == 0 ? nil : TitlebarMerged(part: part, point: h.cells.last.map { NSPoint(x: $0.midX, y: 0) })
            if h.row.merged != row { h.row.merged = row }
        }
    }
}

/// How something is drawn `part` of the way into `point` (none: it only fades).
struct TitlebarMerged: Equatable {
    var part: CGFloat, point: NSPoint?
    var scale: CGFloat { point == nil ? 1 : max(1 - part, 0.01) }
    /// Whole near its own place, gone a little before the point, where it is too small to read.
    var opacity: CGFloat { min(max((0.8 - part) / 0.7, 0), 1) }
}

extension View {
    /// A group of a row that stays, which goes in Focus Mode: into the row's last control.
    func titlebarMerges() -> some View { modifier(TitlebarMerging()) }
}

private struct TitlebarMerging: ViewModifier {
    @Environment(\.titlebarMerged) private var merged

    func body(content: Content) -> some View {
        let scale = merged?.scale ?? 1, opacity = merged?.opacity ?? 1, x = merged?.point?.x ?? 0
        content
            .visualEffect { v, g in
                let own = g.frame(in: .named(TitlebarCells.space))
                return v.scaleEffect(scale, anchor: UnitPoint(x: (x - own.minX) / max(own.width, 1), y: 0.5)).opacity(opacity)
            }
            .accessibilityHidden(merged != nil)
            .disabled(merged?.part == 1)
            .transformPreference(TitlebarCells.self) { if merged != nil { $0 = [] } }
    }
}

private struct TitlebarMergedKey: EnvironmentKey { static let defaultValue: TitlebarMerged? = nil }

extension EnvironmentValues {
    /// How far the groups of this row that go are merged into its last control.
    var titlebarMerged: TitlebarMerged? {
        get { self[TitlebarMergedKey.self] }
        set { self[TitlebarMergedKey.self] = newValue }
    }
}

/// How a view's content is drawn away from its place.
private final class Drawn { var slid: CGFloat = 0, merged: TitlebarMerged? }

extension NSView {
    private var drawn: Drawn? { layer?.value(forKey: "leafDrawn") as? Drawn }

    /// How far `slideContent` draws this view's content from its place.
    var slid: CGFloat { drawn?.slid ?? 0 }

    /// Draws what is in this view `dx` from its place, by its layer alone (clicks still go to its
    /// place, unless it moves them, as `TitlebarHost.Host` does). By the layer's sublayers: AppKit
    /// sets the layer's own transform back whenever it lays the title bar out, which dropped what
    /// glides there to its place mid-way; it leaves the sublayers' alone.
    func slideContent(_ dx: CGFloat) {
        guard slid != dx else { return }
        draw { $0.slid = dx }
        if dx == 0 { (self as? any TitlebarLayer)?.pointerMoved() }     // put down: what the pointer is over now
    }

    /// Draws it `merged` (its point in the window), the same way, and faded as far; nil for as it is.
    func mergeContent(_ merged: TitlebarMerged?) {
        var own = merged
        own?.point = merged?.point.map { convert($0, from: nil) }
        guard drawn?.merged != own else { return }
        draw { $0.merged = own }
        alphaValue = own?.opacity ?? 1
    }

    private func draw(_ change: (Drawn) -> Void) {
        wantsLayer = true
        guard let layer else { return }
        let drawn = self.drawn ?? Drawn()
        change(drawn)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.setValue(drawn, forKey: "leafDrawn")
        // About the layer's anchor point, which is where its sublayers' transform has its origin.
        let at = NSPoint(x: layer.bounds.minX + layer.bounds.width * layer.anchorPoint.x,
                         y: layer.bounds.minY + layer.bounds.height * layer.anchorPoint.y)
        let s = drawn.merged?.scale ?? 1, a = drawn.merged?.point ?? at
        layer.sublayerTransform = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: (a.x - at.x) * (1 - s) + drawn.slid, ty: (a.y - at.y) * (1 - s)))
        CATransaction.commit()
    }

    /// Where a point of this view's content is drawn, in the window.
    func drawnInWindow(_ p: NSPoint) -> NSPoint {
        sequence(first: self, next: \.superview).reduce(p) { p, v in
            var p = p
            if let d = v.drawn {
                let s = d.merged?.scale ?? 1, a = d.merged?.point ?? p
                p = NSPoint(x: a.x + s * (p.x - a.x) + d.slid, y: a.y + s * (p.y - a.y))
            }
            return v.superview.map { v.convert(p, to: $0) } ?? v.convert(p, to: nil)
        }
    }
}

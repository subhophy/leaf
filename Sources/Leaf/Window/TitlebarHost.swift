import AppKit
import SwiftUI

/// Puts SwiftUI controls into the window's own title bar view, at the place this view takes in
/// the layout (trailing, centred vertically).
///
/// Controls drawn by the content under a see-through title bar get their clicks only after the
/// title bar (and the toolbar in it) has decided the click isn't the start of a window drag, so
/// some clicks were lost to a drag and the rest felt late. Inside the title bar view, above the
/// toolbar, they are hit first, like the window buttons: every click lands at once, also the
/// first click in an inactive window. AppKit rebuilds and re-stacks the title bar as the window
/// is set up, so before each click the controls are put back on top if needed. In full screen
/// the toolbar strip only slides in on hover (see `transparentToolbar`), and the controls stay
/// in the content.
///
/// This view itself takes no clicks: the area around the controls still moves the window.
///
/// Where the controls go (`TitlebarPlacement`): at the window's end, whatever its panes; in a row over the last pane, up to those; just after the window's title, on its line and its pill; beside that
/// pill, on their own; or centred over the first pane under this view it fits in, never across the edge between two
/// panes (the view switcher, so it moves with the sidebar and the divider).
///
/// The bar is one line, shared as a toolbar's is, by priority: the title, what follows it and
/// what stands beside them first, then the trailing controls (up to those, within their pane), then the
/// centrepiece (between the two). Each row is offered the room it has left (`room`), and a row
/// that is short of room steps down to a smaller form (`TitlebarFit`): its least needed controls
/// go into a » menu, and the centrepiece leaves the bar. So nothing overlaps,
/// at any width; everything the bar does is in the menu bar too.
struct TitlebarHost<Content: View>: NSViewRepresentable {
    let content: Content
    var placement: TitlebarPlacement
    /// What the controls are made from, besides what they observe themselves: they are made and measured again only
    /// when it changes, not whenever the window is updated (twice in a change of view). Nil: always.
    var inputs: AnyHashable?

    init(_ placement: TitlebarPlacement = .trailing, of inputs: AnyHashable? = nil, @ViewBuilder content: () -> Content) {
        self.placement = placement
        self.inputs = inputs
        self.content = content()
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    /// The title's follower takes its controls' size; a row or the centrepiece takes what it is
    /// offered, which is where it may go: the panes it may go over, for the centrepiece (see
    /// `Anchor.centre`). (Sized to its controls, a centrepiece with no room shrank to nothing,
    /// and with no width of its own was never offered room again.)
    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: Anchor, context: Context) -> CGSize? {
        placement == .afterTitle ? v.host.fittingSize : nil
    }

    func updateNSView(_ v: Anchor, context: Context) {
        let host = v.host
        host.placement = placement
        defer {
            v.needsLayout = true
            // Again once the window has applied this update (a new title moves what follows it).
            DispatchQueue.main.async { [weak v] in v?.needsLayout = true }
        }
        let signals = [context.environment.signals, context.environment.paperSignals]
        guard inputs == nil || host.madeOf?.inputs != inputs || host.madeOf?.signals != signals else { return }
        host.madeOf = (inputs, signals)
        // Offered their room (see `Host.room`), at the size they take in it: the host is sized to
        // fit them. When they change size (a page field appears, the sync status changes, a row
        // steps down), place them again: at once, so that they and their pill are drawn at the
        // new size together. (A turn later, a frame could show them centred in their old place.)
        v.host.content = AnyView(content
            .modifier(TitlebarInk())
            .modifier(TitlebarActive(window: host.keyState))
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak v] size in v?.place(taking: size) }
            .environmentObject(host.pointer)
            .environment(\.signals, signals[0])                     // a host of its own: pass the window's on
            .environment(\.paperSignals, signals[1])
            .onPreferenceChange(TitlebarCells.self) { [weak host] cells in MainActor.assumeIsolated { host?.cells = cells } })
    }

    static func dismantleNSView(_ v: Anchor, coordinator: Void) { v.detach() }

    /// Whatever may move the controls only asks for a layout (`needsLayout`): a frame that moves a
    /// pane moves much else too, each with its own notice, and the controls are placed once for
    /// all of them, in the window's layout of that same frame (`layout`), after what moved.
    final class Anchor: NSView {
        let host = Host(rootView: AnyView(EmptyView()))
        private var placement: TitlebarPlacement { host.placement }
        private let observers = Observers()
        /// Where each split view's panes were when it last said they moved.
        private var splits: [ObjectIdentifier: [NSRect]] = [:]
        private var monitor: Any?
        /// The control last clicked (its area; see `Host.cell(at:)`), nil after a click elsewhere.
        private var pressed: CGRect?
        /// Watches for a press while one of these controls' menus is open (see `menuOpened`).
        private var watch: Timer?

        /// Clicks go to the controls (when they are a subview here, in full screen) or through.
        override func hitTest(_ point: NSPoint) -> NSView? {
            let v = super.hitTest(point)
            return v === self ? nil : v
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let w = window else { host.removeFromSuperview(); return }
            FocusMode.add(host)
            if placement == .end { TitlebarEnd.controls.setObject(host, forKey: w) }
            // Before a click is dispatched (and so hit-tested), make sure the controls are still
            // in the current title bar and on top of it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
                var sent = e
                MainActor.assumeIsolated {
                    guard let self, let ew = e.window, ew === self.window || ew === self.host.window else { return }
                    if e.type == .leftMouseDown || e.type == .rightMouseDown {
                        self.ensureOnTop()
                        self.host.press(e)
                    }
                    sent = e.moved(by: -self.host.grip)
                    if e.type == .leftMouseDown { self.pressed = self.host.cell(at: sent.locationInWindow) }
                    if e.type == .rightMouseDown { self.pressed = nil }
                    if e.type == .leftMouseUp { TitlebarPress.ended() }
                }
                return sent
            }
            host.keyState.watch(w)
            host.row.reshaped = { [weak self] in self?.needsLayout = true }
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                observers.observe(name, object: w) { [weak self] _ in self?.needsLayout = true }
            }
            observers.observe(NSMenu.didBeginTrackingNotification, queue: nil) { [weak self] n in
                if let menu = n.object as? NSMenu { self?.menuOpened(menu) }
            }
            // At once (no queue), while the click that closed the menu is still the current one.
            observers.observe(NSMenu.didEndTrackingNotification, queue: nil) { [weak self] _ in
                self?.menuClosed()
            }
            // What comes before these controls in priority moved: the place or the room left here
            // changed. (The title's follower goes by the title and the trailing controls' smallest
            // size, neither of which goes by it, so this ends.)
            for name in [Notification.Name.titlebarTitleMoved, .titlebarControlsMoved] {
                observers.observe(name, object: w) { [weak self] _ in
                    guard let self, !self.placing else { return }
                    self.needsLayout = true
                }
            }
            // A divider or the sidebar moved: the panes moved too. (Split views also say so when
            // nothing did, which is no reason to place again.)
            observers.observe(NSSplitView.didResizeSubviewsNotification) { [weak self] n in
                guard let self, let split = n.object as? NSSplitView, split.window === self.window else { return }
                let now: [NSRect] = split.arrangedSubviews.map { $0.isHidden ? .zero : $0.convert($0.bounds, to: nil) }
                guard self.splits[ObjectIdentifier(split)] != now else { return }
                self.splits[ObjectIdentifier(split)] = now
                self.needsLayout = true
            }
            needsLayout = true                    // (it has no place of its own before that)
        }

        // A pane that holds these is hidden or shown (a change of view).
        override func viewDidHide() { super.viewDidHide(); place() }
        override func viewDidUnhide() { super.viewDidUnhide(); needsLayout = true }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsLayout = true }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); needsLayout = true }
        override func layout() { super.layout(); place() }

        private func stopObserving() {
            glide.stop()
            watch?.invalidate()
            watch = nil
            observers.removeAll()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func detach() {
            stopObserving()
            host.removeFromSuperview()
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        /// The window's own title bar view. None in full screen, where the title bar is a strip
        /// in a window of its own that only slides in on hover: there the controls stay here.
        private var titlebarView: NSView? {
            guard let w = window, !w.styleMask.contains(.fullScreen),
                  let bar = w.standardWindowButton(.closeButton)?.superview, bar.window === w else { return nil }
            return bar
        }

        /// A click outside an open menu only closes it, in AppKit. When that click is on another of
        /// these controls, it goes on to that control, as in the menu bar: one menu straight after
        /// another, or Typeset straight after a menu. A click on the open menu's own control just
        /// closes it.
        /// While a menu is open its tracking takes every event, and AppKit closes it only when the
        /// outside click is released. As in the menu bar, a press on another of these controls
        /// closes it at once instead, so the next one opens on the press (see `menuClosed`). The
        /// press shows only in the button state, which is looked at for as long as the menu is open.
        private func menuOpened(_ menu: NSMenu) {
            guard let own = pressed, host.window != nil else { return }
            watch?.invalidate()
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self, weak menu] _ in
                MainActor.assumeIsolated {
                    guard let self, NSEvent.pressedMouseButtons & 1 != 0, let w = self.host.window else { return }
                    let p = w.convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin
                    guard let cell = self.host.cell(at: p), cell != own else { return }
                    self.watch?.invalidate()
                    menu?.cancelTrackingWithoutAnimation()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            watch = t
        }

        private func menuClosed() {
            TitlebarPress.ended()                     // (the menu took the button's release)
            watch?.invalidate()
            watch = nil
            host.pointerMoved()
            // The menu ends on the closing click's release (or on the press itself).
            guard let e = NSApp.currentEvent, e.type == .leftMouseUp || e.type == .leftMouseDown,
                  let w = host.window else { return }
            let screen = NSEvent.mouseLocation
            guard NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == w.windowNumber else { return }
            let p = w.convertFromScreen(NSRect(origin: screen, size: .zero)).origin
            guard let cell = host.cell(at: p), cell != pressed else { return }
            func click(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: p, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            }
            // The click again, ahead of anything queued: its press, and its release unless the
            // button is still down (the real release then follows).
            if NSEvent.pressedMouseButtons & 1 == 0, let up = click(.leftMouseUp) { NSApp.postEvent(up, atStart: true) }
            if let down = click(.leftMouseDown) { NSApp.postEvent(down, atStart: true) }
        }

        /// Re-places the controls if the title bar was rebuilt, or lifts them back on top if
        /// something was stacked over them.
        func ensureOnTop() {
            let parent = titlebarView ?? self
            guard host.superview === parent else { place(); return }
            if !isOnTop(in: parent) { lift(in: parent) }
        }

        /// Nothing lies over the controls. What is stacked above them but lies elsewhere on the bar
        /// doesn't count: macOS keeps the window buttons on top, so the controls would be taken out
        /// and put back at every step of a drag. Nor do other title bar controls, which never overlap
        /// them. (Lifting one pane's controls over another's would take turns forever.)
        private func isOnTop(in parent: NSView) -> Bool {
            guard let i = parent.subviews.firstIndex(of: host) else { return false }
            return parent.subviews[(i + 1)...].allSatisfy { $0 is TitlebarLayer || !$0.frame.intersects(host.frame) }
        }

        /// Put the controls on top. Moving a view drops its tracking area's idea of whether the
        /// pointer is inside, so the hover is taken afresh from where the pointer is.
        private func lift(in parent: NSView) {
            host.removeFromSuperview()
            parent.addSubview(host, positioned: .above, relativeTo: nil)
            if placement == .end { host.layer?.zPosition = 1 }       // over those that shrink into it
            host.pointerMoved()
        }

        /// The controls at the window's end, which a trailing row ends before; how much of that they take.
        private var ending: TitlebarLayer? { placement == .trailing ? window.flatMap(TitlebarEnd.controls.object(forKey:)) as? TitlebarLayer : nil }
        private var taken: CGFloat { ending.map { $0.wanted - TitlebarStrip<EmptyView>.leading } ?? 0 }

        /// The window's title, where it rests or will (`TitlebarTitle`).
        private var title: TitlebarTitle.Place? { placed ?? window.flatMap { TitlebarTitle.of($0).place() } }
        /// The same while these controls are placed by it, asked for once.
        private var placed: TitlebarTitle.Place?

        /// What comes before these controls in priority, in `parent`'s coordinates: the end of
        /// the window buttons, the title and what follows it (`lead`), and, for the centrepiece,
        /// the start of the trailing controls (`trail`).
        private func obstacles(in parent: NSView) -> (lead: CGFloat, trail: CGFloat?) {
            let others = parent.subviews.compactMap { $0 as? TitlebarLayer }.filter { $0 !== host }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
                window?.standardWindowButton($0).map { b in parent.convert(b.bounds, from: b).maxX }
            }
            // Its pill reaches past the title (`TitlebarBacking.pad`), and what follows it goes half
            // a gap after it (see `place`).
            let title = self.title?.text.maxX
            let after = others.filter { $0.placement == .afterTitle && $0.frame.width > 0 }
                .map { o in title.map { $0 + TitlebarTitle.gap + o.frame.width } ?? o.frame.maxX }
            let lead = (buttons + [title.map { $0 + TitlebarBacking.pad }].compactMap { $0 } + after).max() ?? parent.bounds.minX
            let beside = others.filter { $0.placement == .besideTitle && $0.resting.width > 0 }
                .reduce(0) { $0 + TitlebarStrip<EmptyView>.spacing + $1.resting.width }
            let trail = placement == .centre
                ? others.filter { $0.placement.isLast && $0.resting.width > 0 && $0.wanted > 0 }.map(\.resting.minX).min() : nil
            return (lead + beside, trail)
        }

        /// Where what is placed by the title must end: with the title's pane, or before the trailing
        /// controls at their smallest if they are over the same one (`full` as in `fit`); less the
        /// room of what stands `beside` the title, whether or not it finds enough.
        private func titleEnd(full: NSRect, in parent: NSView, beside: Bool) -> CGFloat? {
            let panes = panes(in: parent, full: full), gap = TitlebarStrip<EmptyView>.spacing
            let layers = parent.subviews.compactMap { $0 as? TitlebarLayer }
            guard let pane = panes.first else { return nil }
            let last = panes.count == 1 ? layers.filter { $0.placement.isLast && $0.wanted > 0 }.map(\.least) : []
            return pane.maxX - gap - last.reduce(0, +) + CGFloat(max(last.count - 1, 0)) * TitlebarStrip<EmptyView>.leading
                - (beside ? layers.filter { $0.placement == .besideTitle && $0.wanted > 0 }.reduce(0) { $0 + gap + $1.wanted } : 0)
        }

        /// Shortens a title too long for the bar (`TitlebarTitle.limit`), once what follows it has
        /// stepped down as far as it goes; never to less than a few letters.
        private func limitTitle(full: NSRect, in parent: NSView) {
            guard let window, let start = title?.text.minX else { return }
            let followers = parent.subviews.compactMap { $0 as? TitlebarLayer }.filter { $0.placement == .afterTitle }
            let after = followers.map(\.least).filter { $0 > 0 }.map { TitlebarTitle.gap + $0 }.max() ?? TitlebarBacking.pad
            guard let end = titleEnd(full: full, in: parent, beside: true) else { return }
            TitlebarTitle.of(window).limit = max((end - after - start).rounded(.down), 48)
        }

        /// The room these controls have in the title bar (`full` is this view's rect there), and
        /// where they go in it from `x`, their own place: trailing controls take their pane's
        /// width from the title on; the centrepiece takes what is left between the title and the
        /// trailing controls, within one pane (`panes`), with room to breathe (`centre`).
        private func fit(_ x: CGFloat, width: CGFloat, full: NSRect, in parent: NSView) -> (room: CGFloat?, x: CGFloat) {
            let gap = TitlebarStrip<EmptyView>.spacing
            let (lead, trail) = obstacles(in: parent)
            switch placement {
            case .afterTitle, .besideTitle:
                let after = placement == .afterTitle
                guard let start = after ? title.map({ $0.text.maxX + TitlebarTitle.gap }) : title.map({ _ in lead + gap }),
                      let end = titleEnd(full: full, in: parent, beside: after) else {
                    return after ? (nil, x) : (host.room ?? 0, host.frame.minX)
                }
                return (max(end - start, 0), after ? x : start)
            case .trailing:
                let span = rowSpan(full, lead: lead + gap, in: parent)
                host.spreads = span.spreads
                return (span.to - span.from, x)
            case .end: return (nil, x)
            case .centre:
                let c = centre(width, among: panes(in: parent, full: full), from: lead, to: trail ?? parent.bounds.maxX)
                return (c.room, c.x)
            }
        }

        /// The room the centrepiece keeps clear on either side, from its neighbours and from the
        /// edges of its pane, so it never looks squeezed in.
        private static var air: CGFloat { 2 * TitlebarStrip<EmptyView>.spacing }

        /// Where a centrepiece `width` wide goes over `panes`, between its neighbours at `from` and
        /// `to`: over the first pane with room for it and `air` on either side (else the roomiest),
        /// centred in the room that pane leaves it, so the space on its two sides is the same; and
        /// that room.
        private func centre(_ width: CGFloat, among panes: [NSRect], from: CGFloat, to: CGFloat) -> (room: CGFloat, x: CGFloat) {
            let free = panes.map { (from: max($0.minX, from) + Self.air, to: min($0.maxX, to) - Self.air) }
            let room = free.map { $0.to - $0.from }
            guard let best = room.indices.max(by: { room[$0] < room[$1] }) else { return (0, from) }
            let home = room.firstIndex { $0 >= width } ?? best
            return (room[best], (free[home].from + free[home].to - width) / 2)
        }

        /// The width of the centrepiece in the title bar (`parent`), if it goes into the pane after
        /// `before`: it does when none of them has room for it (see `centre`).
        private func centrepiece(before: [NSRect], parent: NSView) -> CGFloat? {
            guard let centre = parent.subviews.compactMap({ $0 as? TitlebarLayer })   // (each host is a type of its own)
                .first(where: { $0 !== host && $0.placement == .centre && !$0.isHidden }) else { return nil }
            let lead = obstacles(in: parent).lead, wanted = centre.wanted
            return before.contains { $0.maxX - max($0.minX, lead) - 2 * Self.air >= wanted } ? nil : wanted
        }

        /// The stretch a pane's row of controls has (`full` is this view's rect, over its pane),
        /// from `lead` (the title's end) on, to the pane's end: from `air` in, or from after the
        /// centrepiece when that goes into this pane (room is kept for it, as it ranks above a
        /// row's least needed controls, and the row steps down first). A row with a group to
        /// centre spreads (`spreads`) from that group, centred over the pane where it can be, to
        /// the rest at the pane's end; any other keeps packed to the pane's end.
        private func rowSpan(_ full: NSRect, lead: CGFloat, in parent: NSView) -> (from: CGFloat, to: CGFloat, spreads: Bool) {
            let panes = panes(in: parent, full: full), pane = panes[panes.count - 1], before = Array(panes.dropLast())
            let kept = centrepiece(before: before, parent: parent).map { $0 + 2 * Self.air }
            let end = pixels(min(pane.maxX, parent.bounds.maxX - taken))       // never past the window's edge
            let start = before.isEmpty ? max(pane.minX, lead + (kept ?? 0)) : pane.minX + (kept ?? Self.air)
            guard let from = centred(over: pane, from: start, to: end) else { return (start, end, false) }
            return (from, end, true)
        }

        /// Where a row whose form for the stretch from `from` to `to` has a group to centre (`TitlebarCentred`)
        /// starts: that group in the middle of `pane` where there is room for it so, else as near as there is; nil
        /// for one with none.
        private func centred(over pane: NSRect, from: CGFloat, to: CGFloat) -> CGFloat? {
            guard host.wanted > 0 else { return nil }
            let row = host.row, step = row.step(in: to - from)
            guard let w = row.form(step)?.centred else { return nil }
            let x = pane.midX - w / 2 - TitlebarStrip<EmptyView>.leading
            // (Whole points, so that rounding to pixels never leaves the row short and a step down.)
            return pixels(Swift.max(Swift.min(x, to - row.width(step).rounded(.up)), from))
        }

        /// The nearest whole device pixel: a row's stretch lies as its frame will, or it is laid out a hair off its place.
        private func pixels(_ x: CGFloat) -> CGFloat { let k = window?.backingScaleFactor ?? 2; return (x * k).rounded() / k }

        /// Where a pane's row of controls `width` wide starts and ends (see `rowSpan`): spread, from the
        /// stretch's start; packed, at its end. Always up to that end, whatever its width was last told as,
        /// so what stands there keeps still.
        private func row(_ width: CGFloat, full: NSRect, in parent: NSView) -> (from: CGFloat, to: CGFloat) {
            let span = rowSpan(full, lead: obstacles(in: parent).lead + TitlebarStrip<EmptyView>.spacing, in: parent)
            // (One that spreads fills the stretch: by its own width, told now exactly and now in whole points, it went to
            // and fro by half a point, laid out twice a frame. It counts only while it is still too wide for its room.)
            return (span.spreads && width < span.to - span.from + 1 ? span.from : span.to - width, span.to)
        }

        /// The window's panes that show, left to right, in `parent`'s coordinates; with none, this
        /// view (`full`). While they slide from one view to another, or the sidebar comes or goes, as
        /// they will rest (`LeafSplitView.settled`), so what is placed by them heads straight for
        /// where it will rest (see `follow`), not by way of a pane that goes or a frame laid out half way.
        private func panes(in parent: NSView, full: NSRect) -> [NSRect] {
            guard let split = window.flatMap(LeafSplitView.panes(of:)) else { return [full] }
            var panes = split.settled()?.map { parent.convert($0.rect, from: split) }
                ?? split.arrangedSubviews.filter { !$0.isHidden && $0.bounds.width > 0 }.map { parent.convert($0.bounds, from: $0) }
            guard let last = panes.popLast() else { return [full] }
            // The last one ends with the window, though the system may slide it along at its old width as the
            // sidebar comes or goes: what stands at the window's end has no reason to move.
            return panes + [NSRect(x: last.minX, y: last.minY, width: max(parent.bounds.maxX - last.minX, 0), height: last.height)]
        }

        /// Their two edges, gliding when their place jumps (a view changes, the sidebar comes or goes,
        /// or the divider takes the switcher to the other pane).
        private lazy var glide = Glide { [weak self] in self?.needsLayout = true }
        /// How far the groups that come and go with the view are out of the row's last (`TitlebarForms`), as last followed.
        private var out: CGFloat = 1
        /// Whether the row spread when it was last placed (see `follow`), among which panes, over which of them, and when
        /// those last moved.
        private var spread = false, seat: (panes: [NSRect], home: Int?, moved: CFTimeInterval) = ([], nil, 0)

        /// Where the controls are shown for their place `rect`: between their two edges, each gliding
        /// there on its own (a row that spreads re-spreads as it goes, so each control keeps its own
        /// path), but never closer than the controls need: new ones come in beside the rest. A row goes by its
        /// place from the window's end, so it moves with that edge however fast it is dragged.
        private func follow(_ rect: NSRect, in parent: NSView) -> NSRect {
            let origin = placement == .trailing ? parent.bounds.maxX : 0
            // The start of a row that spreads is its group to centre: one that has only just come is there at once,
            // not sent across the pane from where the row used to start.
            if host.spreads, !spread { glide.jump(0, to: rect.minX - origin) }
            let split = window.flatMap(LeafSplitView.panes(of:)), panes = panes(in: parent, full: parent.bounds)
            let home = placement == .centre ? panes.firstIndex { $0.maxX > rect.midX } : nil
            // Moved by the edge of a pane, over the same one as before. (Placed more than once in a step: again once
            // what they stand beside has its place.)
            let now = CACurrentMediaTime(), moved = seat.panes == panes ? seat.moved : now
            let rides = split?.settled() == nil && spread == host.spreads && seat.home == home
                && seat.panes.count == panes.count && now - moved < TitlebarTitle.still
            spread = host.spreads
            seat = (panes, home, moved)
            // (The groups that come or go do so on the same glide, as a place 0 or `whole`: with the panes, from the first frame.)
            let whole: CGFloat = 400, places = [rect.minX - origin, rect.maxX - origin, host.row.isWhole ? whole : 0]
            let followed = glide.follow(places, on: self, glides: host.frame.width > 0,
                                        jump: split?.settled() == nil ? 12 : 1, pace: split?.pace, rides: rides)
            let at = followed.map { $0 + origin }
            out = min(max(followed[2] / whole, 0), 1)
            // (A point over, so that rounding to pixels never leaves them short and a step down.)
            let lo = min(at[0], at[1] - min(host.wanted.rounded(.up) + 1, rect.width))
            return NSRect(x: lo, y: rect.minY, width: at[1] - lo, height: rect.height)
        }

        /// Places the controls at once at `size`, their new one, told from inside their host's own
        /// layout, where the host can't be asked its size (it answers zero); and again a turn
        /// later, from the host itself.
        func place(taking size: CGSize) {
            host.taken = nil
            guard host.shown == nil else { return }          // (gliding: they are drawn at a size of the glide's)
            host.incoming = size
            place()
            host.incoming = nil
            DispatchQueue.main.async { [weak self] in self?.needsLayout = true }
        }

        /// Whether the controls' place, at `x` now, has changed within the last moment; if so, they are placed again
        /// after it.
        private func isMoving(_ x: CGFloat) -> Bool {
            let now = CACurrentMediaTime()
            if let goal, goal.x == x { return now - goal.since < TitlebarTitle.still }
            let known = goal != nil
            goal = (x, now)
            guard known else { return false }
            DispatchQueue.main.asyncAfter(deadline: .now() + TitlebarTitle.still) { [weak self] in
                if self?.goal?.since == now { self?.needsLayout = true }
            }
            return true
        }
        private var goal: (x: CGFloat, since: CFTimeInterval)?

        /// Whether the centrepiece, which shows, has just lost its `room`: it stays as it is until the lack has lasted a
        /// moment. As a view changes, the row beside it may not have its new size yet, and the switcher was dropped and
        /// made again on the way, deaf to clicks as it came back.
        private func isShort(_ room: CGFloat?) -> Bool {
            guard let room, room < host.wanted, let had = host.room, had >= host.wanted else { short = nil; return false }
            let now = CACurrentMediaTime()
            if let short { return now - short < TitlebarTitle.still }
            short = now
            DispatchQueue.main.asyncAfter(deadline: .now() + TitlebarTitle.still) { [weak self] in self?.needsLayout = true }
            return true
        }
        private var short: CFTimeInterval?

        /// Whether `place` is under way: what it announces (`titlebarControlsMoved`) comes back to
        /// it, and is not for it then.
        private var placing = false

        /// Moves the controls into the title bar view (or here, when there is none) at their
        /// placement.
        func place() {
            let outer = !placing
            placing = true
            defer { if outer { placing = false } }
            guard window != nil, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else {
                glide.stop()
                host.removeFromSuperview(); return
            }
            let parent = titlebarView ?? self
            // Nothing to follow in full screen, where the title is off the window.
            if parent === self, placement == .afterTitle { host.removeFromSuperview(); return }
            if host.superview !== parent || !isOnTop(in: parent) { lift(in: parent) }
            let full = parent === self ? bounds : parent.convert(convert(bounds, to: nil), from: nil)
            if parent !== self, placement != .centre { limitTitle(full: full, in: parent) }
            placed = title
            defer { placed = nil }
            // The room first (it can change their size), where it is limited: in the title bar.
            if parent !== self {
                let room = fit(0, width: 0, full: full, in: parent).room
                if placement == .centre, isShort(room) { return }
                host.room = room
            } else {
                host.room = nil
                host.spreads = false
            }
            let size = host.incoming ?? host.size
            // (In full screen, where the controls stay here, as in the title bar: by their panes.)
            let x = switch placement {
            case .trailing, .end: bounds.maxX - taken - size.width      // (packed: in full screen they have no room set)
            case .centre: centre(size.width, among: panes(in: self, full: bounds), from: bounds.minX, to: bounds.maxX).x
            case .afterTitle: bounds.minX
            case .besideTitle: panes(in: self, full: bounds)[0].minX + TitlebarStrip<EmptyView>.spacing     // (no title there)
            }
            let mine = NSRect(x: x, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
            var r = mine
            if parent !== self {
                r = parent.convert(convert(mine, to: nil), from: nil)
                r.origin.y = parent.bounds.midY - size.height / 2       // centred in the bar itself
                if placement == .afterTitle, let place = title {
                    let title = place.field
                    r.origin.x = place.text.maxX + TitlebarTitle.gap
                    // On the line of the title's text, not its field (which is taller than the text):
                    // the middles of the two texts' lowercase letters (half their x-heights above
                    // their baselines) level, as the status is set smaller than the title.
                    let own = host.firstBaselineOffsetFromTop
                    if own > 0 {
                        let fb = title.firstBaselineOffsetFromTop
                        let b = parent.convert(NSPoint(x: 0, y: title.isFlipped ? fb : title.bounds.height - fb), from: title).y
                        let up = ((title.font?.xHeight ?? 0) - TitlebarHover.statusFont.xHeight) / 2
                        r.origin.y = parent.isFlipped ? b - up - own : b + up - (size.height - own)
                    }
                }
                if placement == .end { r.origin.x = parent.bounds.maxX - r.width }
                if placement == .trailing {
                    let row = row(r.width, full: full, in: parent)
                    (r.origin.x, r.size.width) = (row.from, row.to - row.from)
                }
                if placement == .centre || placement == .besideTitle { r.origin.x = fit(r.minX, width: r.width, full: full, in: parent).x }
                if placement.followsTitle, let title { r.origin.x -= title.behind }
            }
            // On whole device pixels, as the system's own buttons are (a half point on Retina).
            let rounded = parent.backingAlignedRect(r, options: .alignAllEdgesNearest)
            let replaced = host.resting != rounded
            host.resting = rounded
            // (What follows the title, or stands beside it, is carried with it, `TitlebarTitle`.)
            let carried = placement.followsTitle && parent !== self
            let shown = carried || placement == .end ? rounded : parent.backingAlignedRect(follow(rounded, in: parent), options: .alignAllEdgesNearest)
            // A frame that moves each frame in the title bar has AppKit lay its title out again
            // each time (the title stepped back and forth by 11 pt), so while they glide the frame
            // stays put. Controls that keep their width are carried by their layer, from their
            // place, by the edge they rest against (the centrepiece by its middle). A spreading row
            // changes width on the way: its frame holds every place it passes (it grows, at most),
            // and the row is laid out at `shown` within it. Likewise in a drag, in which their place moves on
            // step by step: they are carried from where they were, and put down once it holds still.
            let glides = shown != rounded, spreads = glides && host.spreads
            let drags = !carried && !glides && !host.spreads && host.frame.size == rounded.size && isMoving(rounded.minX)
            let frame = spreads ? host.frame.union(shown).union(rounded) : drags ? host.frame : rounded
            let moved = host.frame != frame, resized = host.frame.size != frame.size
            // At once, whatever is animating around this layout: the glide alone moves the controls, so one
            // whose place stays the same never moves.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                CATransaction.setDisableActions(true)
                if moved { host.frame = frame }
                host.shown = glides ? shown : nil
                if carried, let w = window { TitlebarTitle.of(w).carry(host) }
                // The frame takes effect in this frame's drawing, the row's new span only at SwiftUI's
                // next update: lay it out now, so both are drawn together.
                let spans = host.span(spreads ? shown : nil, in: frame), comes = host.comes(out)
                if spans || comes || resized { host.layoutSubtreeIfNeeded() }
                if !carried || window == nil {
                    host.draw(spreads ? 0 : placement == .centre ? shown.midX - frame.midX : shown.maxX - frame.maxX,
                              about: host.bounds.maxX + (ending?.wanted ?? 0) / 2 - TitlebarStrip<EmptyView>.leading)
                }
            }
            guard let w = window else { return }
            if moved {
                NotificationCenter.default.post(name: .titlebarPaperMoved, object: w)
                host.pointerMoved()                                       // moved under the pointer
            }
            // (What follows the title moves with it, which all hear of: only its width is news.)
            if placement.isLast ? moved || replaced : placement.followsTitle && resized {
                NotificationCenter.default.post(name: .titlebarControlsMoved, object: w)
            }
        }
    }

    final class Host: NSHostingView<AnyView>, TitlebarLayer {
        var placement = TitlebarPlacement.trailing
        /// What the controls were last made from (`TitlebarHost.inputs`).
        var madeOf: (inputs: AnyHashable?, signals: [Signals])?
        /// The controls' new size while this is still laying them out (`Anchor.place(taking:)`).
        var incoming: CGSize?
        /// The controls' size in their room, asked of SwiftUI only once until they, their room or
        /// their own size change (`Anchor.place(taking:)`), not in every frame of a glide.
        var size: CGSize {
            if let taken { return taken }
            let size = fittingSize
            taken = size
            return size
        }
        var taken: CGSize?
        /// The controls, shown in `room`.
        var content = AnyView(EmptyView()) { didSet { taken = nil; row.measured = false; show() } }
        /// The width the controls may take, offered to them (see `TitlebarFit`); nil for any.
        /// Set before their size is asked for: the new room is laid out at once.
        var room: CGFloat? {
            didSet {
                // (Room to spare is any room to controls that keep their own width: they aren't laid out and
                // measured again as it changes, in every frame of a drag. A row that spreads fills it.)
                let offered = room.flatMap { !spreads && $0 > wanted + 1 ? nil : $0 }
                let step = row.step(in: offered)
                if step != row.step { taken = nil; row.step = step }
                guard offered.map({ ($0 * 2).rounded() }) != row.room.map({ ($0 * 2).rounded() }) else { return }
                taken = nil
                row.room = offered
            }
        }
        /// Where the controls rest, in the title bar.
        var resting = NSRect.zero
        /// Where the controls are drawn while they glide (`Anchor.follow`), in the title bar; nil
        /// at rest.
        var shown: NSRect? { didSet { if (shown == nil) != (oldValue == nil) { pointerMoved() } } }
        /// Lays a spreading row out over `rect` (in the title bar) within `frame`; nil to fill
        /// the frame. Whether that changed.
        func span(_ rect: NSRect?, in frame: NSRect) -> Bool {
            let span = rect.map { NSRect(x: $0.minX - frame.minX, y: 0, width: $0.width, height: frame.height) }
            guard row.span != span else { return false }
            row.span = span
            return true
        }

        /// How far the controls that come and go with the view are out of the one at the window's end (see `draw`).
        private var out: CGFloat = 1
        /// Has them drawn that far out. Whether their row hears of it: only as they set out or are there.
        func comes(_ out: CGFloat) -> Bool {
            self.out = out
            let way: TitlebarRowModel.Way = out == 0 ? .gone : out == 1 ? .there : .moving
            guard row.way != way else { return false }
            row.way = way
            pointerMoved()
            return true
        }

        /// Draws the controls `dx` from their frame. Come or gone with the view, they grow out of the control at the window's
        /// end, whose middle is `x` here, and shrink back into it: drawn so about it, so that no two groups ever overlap on
        /// the way. By their layer as it is: told of it, SwiftUI laid them out and drew the menus' icons again each frame.
        func draw(_ dx: CGFloat, about x: CGFloat) {
            // (Gone too: new controls are laid out a moment before they set out.)
            let grows = out < 1
            slideContent(dx, scale: grows ? max(out, 0.01) : 1, about: x)
            if grows {
                let mask = layer?.mask ?? CALayer()
                mask.backgroundColor = NSColor.black.cgColor
                // (Past the frame: gone from their row, they are drawn from where they stood in it.)
                mask.frame = bounds.insetBy(dx: -(window?.frame.width ?? 0), dy: -bounds.height)
                mask.opacity = Float(out)
                layer?.mask = mask
            } else if layer?.mask != nil { layer?.mask = nil }
        }

        /// Whether the controls spread across their room (see `Anchor.rowSpan`).
        var spreads: Bool {
            get { row.spreads }
            set { if newValue != row.spreads { taken = nil; row.spreads = newValue } }
        }

        /// The room and spreading as the controls are shown them, and what they tell of their row.
        let row = TitlebarRowModel()

        private func show() {
            // (Controls move only as they are placed, but the switcher's thumb slides.)
            rootView = AnyView(TitlebarHostedRow(row: row, animates: placement == .centre, atEnd: placement.isLast) { content })
        }

        /// Told by the controls' own layout (`TitlebarRoom`): asked for with new content, and as it was when that is
        /// laid out no differently.
        var wanted: CGFloat { measure(); return row.isEmpty ? 0 : row.width(0) }
        var least: CGFloat { measure(); return row.isEmpty ? 0 : row.width(.max) }
        private func measure() {
            if !row.measured { row.measured = true; _ = fittingSize }
        }
        /// Each control's whole highlighted area (see `TitlebarHover`), top-left origin.
        var cells: [CGRect] = []
        let pointer = TitlebarPointer()
        /// Whether the window these controls belong to is key (see `TitlebarWindow`).
        let keyState = TitlebarWindow()

        // MARK: Pointer

        /// How far from their frame the controls are drawn, carried by their layer on their way (`slideContent`).
        private var carried: CGFloat { out < 1 ? 0 : layer?.sublayerTransform.m41 ?? 0 }
        /// The same as the button went down on them, until it goes down again: a click counts where the controls are
        /// drawn, so its events are moved back by this onto their frame, all alike, so that a click stays one while
        /// they move on under it.
        private(set) var grip: CGFloat = 0

        /// The button goes down: on these controls, if they are drawn there and no others have taken it (those have
        /// moved the event already).
        func press(_ e: NSEvent) {
            TitlebarPress.begins(e)
            let p = convert(NSPoint(x: e.locationInWindow.x - carried, y: e.locationInWindow.y), from: nil)
            let hit = window != nil && !isHidden && (abs(carried) > 1 ? bounds.contains(p) : cells.contains { $0.contains(topLeft(p)) })
            if hit, TitlebarPress.on == nil { TitlebarPress.on = self }
            grip = TitlebarPress.on === self ? carried : 0
        }

        /// A click on controls is theirs alone: the frame of others on their way may lie over them (a row that
        /// spreads, over the switcher). And controls drawn away from their frame leave the clicks there to what shows
        /// there (the status's frame lies over the sidebar button as the sidebar goes).
        override func hitTest(_ point: NSPoint) -> NSView? {
            if let on = TitlebarPress.on, on.window === window { return on === self ? super.hitTest(point) : nil }
            return abs(carried) > 1 ? nil : super.hitTest(point)
        }

        // The control under the pointer is lit. It is taken from where the pointer is, not from
        // enter and exit events, which a menu's tracking swallows: after one menu opens straight
        // from another, the control it left would otherwise stay lit.

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if !trackingAreas.contains(where: { $0.owner === self && $0.userInfo?["pointer"] != nil }) {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                                      .activeAlways, .inVisibleRect],
                                               owner: self, userInfo: ["pointer": true]))
            }
        }
        override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); pointerMoved() }
        override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); pointerMoved() }
        override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); pointerMoved() }

        /// Where the pointer is now, over these controls or not. On their way they pass under it by chance: none is lit,
        /// which would have it grow and shrink as they go, until they are put down.
        func pointerMoved() {
            guard let w = window, shown == nil, abs(carried) <= 1, out == 1 else {
                if pointer.location != nil { pointer.location = nil }
                return
            }
            var p = topLeft(convert(w.convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin, from: nil))
            p.x -= carried
            let location = CGRect(origin: .zero, size: bounds.size).contains(p) ? p : nil
            if pointer.location != location { pointer.location = location }
        }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// A click anywhere in a control's highlighted area belongs to that control, as on a
        /// toolbar. SwiftUI's own buttons take their whole shape already; a menu is an AppKit
        /// pop-up button only as big as its label (and follows a click only within it), so a click
        /// elsewhere in its area presses it.
        override func mouseDown(with event: NSEvent) {
            if let menu = control(at: event.locationInWindow) { menu.performClick(nil) }
            else { super.mouseDown(with: event) }
        }

        /// The area of the control at this point of the window, if any.
        func cell(at windowPoint: NSPoint) -> CGRect? {
            let p = topLeft(convert(windowPoint, from: nil))
            return cells.first { $0.contains(p) }
        }

        private func control(at windowPoint: NSPoint) -> NSControl? {
            guard let cell = cell(at: windowPoint) else { return nil }
            return controls(in: self).first { c in
                let r = topLeft(c.convert(c.bounds, to: self))
                return cell.contains(CGPoint(x: r.midX, y: r.midY))
            }
        }

        private func topLeft(_ p: NSPoint) -> CGPoint { isFlipped ? p : CGPoint(x: p.x, y: bounds.height - p.y) }
        private func topLeft(_ r: NSRect) -> CGRect {
            isFlipped ? r : CGRect(x: r.minX, y: bounds.height - r.maxY, width: r.width, height: r.height)
        }
        private func controls(in v: NSView) -> [NSControl] {
            v.subviews.flatMap { s in (s as? NSControl).map { [$0] } ?? controls(in: s) }
        }
    }
}

private extension NSEvent {
    /// The same mouse event `dx` to the right.
    func moved(by dx: CGFloat) -> NSEvent {
        guard dx != 0 else { return self }
        return NSEvent.mouseEvent(with: type, location: NSPoint(x: locationInWindow.x + dx, y: locationInWindow.y),
                                  modifierFlags: modifierFlags, timestamp: timestamp, windowNumber: windowNumber, context: nil,
                                  eventNumber: eventNumber, clickCount: clickCount, pressure: pressure) ?? self
    }
}

/// Where `TitlebarHost` puts its controls.
enum TitlebarPlacement {
    case trailing, centre, afterTitle, besideTitle
    /// At the window's end, whatever its panes: the trailing row ends before it.
    case end
    /// Placed by the window's title, and moved with it (`TitlebarTitle.carry`).
    var followsTitle: Bool { self == .afterTitle || self == .besideTitle }
    /// Over the last pane.
    var isLast: Bool { self == .trailing || self == .end }
}

/// Offers its content `width` (none: any), and takes the size the content takes in it. Tells `row`
/// the room its content takes around the controls' row (`TitlebarRow`).
private struct TitlebarRoom: Layout {
    let row: TitlebarRowModel
    let width: CGFloat?
    let step: Int
    /// While a spreading row glides (see `Anchor.follow`): where in the host it is laid out.
    var span: CGRect? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let packed = subviews.first?.sizeThatFits(.unspecified).width ?? 0
        row.around = packed - (row.form(step)?.width ?? 0)
        row.measured = true
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let controls = subviews.first else { return }
        guard let span else { return controls.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
        // (By its end, which stays: a row that has just lost groups is narrower than its span until it is placed again.)
        controls.place(at: CGPoint(x: bounds.minX + span.maxX, y: bounds.minY), anchor: .topTrailing,
                       proposal: ProposedViewSize(width: span.width, height: nil))
    }
}

/// Title bar controls that step down when their row is short of room (see `TitlebarHost`), through
/// `steps` forms after the full one: each group shows in the forms it says (`titlebarForms`), all
/// of them if it doesn't, as the least needed go into a » menu (`TitlebarOverflow`). The host shows
/// the first form that fits its room, always at its own size; with no room for any, the last. Every group is
/// there all along, so that a row changing its form in a drag only moves them: making them anew
/// each time held the drag up for two frames.
struct TitlebarFit<Content: View>: View {
    /// How many steps down there are.
    let steps: Int
    @ViewBuilder let content: Content
    @Environment(\.titlebarRow) private var row
    @Environment(\.titlebarSpreads) private var spreads
    @Environment(\.titlebarStep) private var step
    @Environment(\.titlebarWay) private var way

    var body: some View {
        TitlebarRow(steps: steps, step: min(step, steps), spreads: spreads, leaves: way != .gone, model: row) { content }
    }
}

extension View {
    /// The forms of its row (`TitlebarFit`) that a group of controls shows in; 0 is the full one. Nil: none for now.
    /// (Rather than leave it out: made anew as the view changes, it held up the first frame.)
    func titlebarForms(_ forms: ClosedRange<Int>?) -> some View { modifier(TitlebarForms(forms: forms)) }
}

private struct TitlebarForms: ViewModifier {
    let forms: ClosedRange<Int>?
    @Environment(\.titlebarStep) private var step
    @Environment(\.titlebarWay) private var way
    @State private var place = Place()

    func body(content: Content) -> some View {
        let shows = forms?.contains(step) == true, there = shows && way == .there
        content
            .opacity(shows || forms == nil && way != .gone ? 1 : 0)
            .accessibilityHidden(!shows)
            .disabled(!shows && way == .gone || forms?.contains(step) == false)     // out of the Tab key's way too
            .allowsHitTesting(there)
            .transformPreference(TitlebarCells.self) { if !there { $0 = [] } }
            .layoutValue(key: Key.self, value: forms)
            .layoutValue(key: Place.Key.self, value: place)
    }
    struct Key: LayoutValueKey { static let defaultValue: ClosedRange<Int>? = 0...Int.max }

    /// Where a group stood in its row when that last had all its groups, from the row's end, as the row notes it.
    final class Place {
        var start: CGFloat?
        struct Key: LayoutValueKey { static let defaultValue: Place? = nil }
    }
}

/// What a host's controls are shown (`room`, whether they `spread`), and what their row tells
/// of itself (`forms`, `around`).
final class TitlebarRowModel: ObservableObject {
    @Published var room: CGFloat?
    @Published var spreads = false
    /// Where in the host a spreading row is laid out while it glides; nil to fill it.
    @Published var span: NSRect?
    /// How far down the row steps (`TitlebarFit`) in its room.
    @Published var step = 0
    /// Whether the groups that come and go with the view (`titlebarForms`) are there, gone or on their way.
    @Published var way = Way.there
    enum Way { case gone, moving, there }
    /// Whether none of them is gone.
    var isWhole = true
    /// The row's forms: how wide each is, and the group it centres (`TitlebarCentred`), if it has one.
    var forms: [(width: CGFloat, centred: CGFloat?)] = []
    /// The width of what stands around the row; of all the controls, for those that don't step down.
    var around: CGFloat = 0
    /// Whether both were told since the controls were last made.
    var measured = false
    /// Told a turn after the forms' widths change, which may change the one that fits.
    var reshaped: () -> Void = {}

    /// The form `step` steps down, or the last.
    func form(_ step: Int) -> (width: CGFloat, centred: CGFloat?)? { forms.isEmpty ? nil : forms[min(step, forms.count - 1)] }
    /// Whether it steps down but no group shows.
    var isEmpty: Bool { forms.first?.width == 0 }
    /// The controls' width `step` steps down.
    func width(_ step: Int) -> CGFloat { around + (form(step)?.width ?? 0) }
    /// How far down the row steps in `room` (nil: any).
    func step(in room: CGFloat?) -> Int {
        guard let room else { return 0 }
        return forms.indices.first { width($0) <= room + 0.01 } ?? max(forms.count - 1, 0)
    }
}

/// A host's controls in their room, the row model passed down to `TitlebarFit`.
private struct TitlebarHostedRow<Content: View>: View {
    @ObservedObject var row: TitlebarRowModel
    /// Whether an animation around a change (the sidebar's, the switcher's) reaches the controls.
    let animates: Bool
    /// Whether they stand at their frame's end, however wide that is until they are placed again.
    let atEnd: Bool
    @ViewBuilder let content: Content

    var body: some View {
        TitlebarRoom(row: row, width: row.room, step: row.step, span: row.span) { content }
            .environment(\.titlebarRow, row)
            .environment(\.titlebarSpreads, row.spreads)       // (values: the model stays the same object)
            .environment(\.titlebarStep, row.step)
            .environment(\.titlebarWay, row.way)
            // (A span is from the frame's start.)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: atEnd && row.span == nil ? .trailing : .leading)
            .coordinateSpace(.named(TitlebarCells.space))      // the host's: a gliding row lies further on in it
            .transaction { if !animates { $0.animation = nil } }
    }
}

/// A row of title bar controls, `TitlebarStrip.spacing` apart, in the form `step` steps down
/// (`TitlebarFit`). Spreading, it takes all the width it is offered: a group to centre
/// (`TitlebarCentred`) at its start (placed by `Anchor.rowSpan`), the rest packed at its end.
private struct TitlebarRow: Layout {
    /// The groups' own sizes, and each form's width, packed.
    typealias Cache = (sizes: [CGSize], widths: [CGFloat])
    let steps: Int, step: Int
    let spreads: Bool
    /// Whether the groups that have gone are still on their way, drawn from where they were.
    let leaves: Bool
    let model: TitlebarRowModel?

    /// Kept until the groups change, as a row is laid out at a new width in every frame of a glide or a drag.
    func makeCache(subviews: Subviews) -> Cache {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let forms = (0...steps).map { step in
            let shown = shown(step, of: subviews)
            let gaps = CGFloat(max(shown.count - 1, 0)) * TitlebarStrip<EmptyView>.spacing
            return (width: shown.reduce(gaps) { $0 + sizes[$1].width },
                    centred: shown.first.flatMap { shown.count > 1 && subviews[$0][TitlebarCentred.self] ? sizes[$0].width : nil })
        }
        if let model {
            if model.forms.map(\.width) != forms.map(\.width) { DispatchQueue.main.async { model.reshaped() } }
            model.forms = forms
            model.isWhole = subviews.allSatisfy { $0[TitlebarForms.Key.self] != nil }
        }
        return (sizes, forms.map(\.width))
    }

    /// The groups that show in the form `step`.
    private func shown(_ step: Int, of subviews: Subviews) -> [Int] {
        subviews.indices.filter { subviews[$0][TitlebarForms.Key.self]?.contains(step) == true }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = cache.widths[step]
        let height = cache.sizes.map(\.height).max() ?? 0
        guard spreads, let offered = proposal.width, offered.isFinite, offered > width else { return CGSize(width: width, height: height) }
        return CGSize(width: offered, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let shown = shown(step, of: subviews)
        let centres = shown.count > 1 && subviews[shown[0]][TitlebarCentred.self]
        // The room over: after the group to centre, else before them all (packed at the end).
        let over = spreads ? max(bounds.width - cache.widths[step], 0) : 0
        var x = bounds.minX + (centres ? 0 : over)
        for i in shown {
            if model?.isWhole == true { subviews[i][TitlebarForms.Place.Key.self]?.start = x - bounds.maxX }
            subviews[i].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(cache.sizes[i]))
            x += cache.sizes[i].width + TitlebarStrip<EmptyView>.spacing + (centres && i == shown[0] ? over : 0)
        }
        // The rest wait far above the window; one that has just gone leaves from its old place.
        for i in subviews.indices where !shown.contains(i) {
            if model?.isWhole == true { subviews[i][TitlebarForms.Place.Key.self]?.start = nil }      // (it stood in none)
            let old = leaves && subviews[i][TitlebarForms.Key.self] == nil ? subviews[i][TitlebarForms.Place.Key.self]?.start : nil
            let at = old.map { CGPoint(x: bounds.maxX + $0, y: bounds.midY) } ?? CGPoint(x: bounds.minX, y: bounds.midY - 10_000)
            subviews[i].place(at: at, anchor: .leading, proposal: ProposedViewSize(cache.sizes[i]))
        }
    }

    /// On the line of the first group that shows (the title's follower stands on the title's).
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout Cache) -> CGFloat? {
        guard let first = shown(step, of: subviews).first else { return nil }
        let own = subviews[first].dimensions(in: .unspecified)
        return bounds.midY - own.height / 2 + own[guide]
    }
}

/// Marks the group a `TitlebarRow` centres over its pane, as its first.
private struct TitlebarCentred: LayoutValueKey { static let defaultValue = false }

extension View {
    /// Has a `TitlebarRow` that starts with this centre it over its pane where there is room.
    func titlebarCentred() -> some View { layoutValue(key: TitlebarCentred.self, value: true) }
}

private struct TitlebarRowKey: EnvironmentKey { static let defaultValue: TitlebarRowModel? = nil }
private struct TitlebarSpreadsKey: EnvironmentKey { static let defaultValue = false }
private struct TitlebarStepKey: EnvironmentKey { static let defaultValue = 0 }
private struct TitlebarWayKey: EnvironmentKey { static let defaultValue = TitlebarRowModel.Way.there }

extension EnvironmentValues {
    /// The row model of the host the controls are in (`TitlebarRow`).
    fileprivate var titlebarRow: TitlebarRowModel? {
        get { self[TitlebarRowKey.self] }
        set { self[TitlebarRowKey.self] = newValue }
    }
    /// Whether that row spreads across its room (`TitlebarRowModel.spreads`).
    fileprivate var titlebarSpreads: Bool {
        get { self[TitlebarSpreadsKey.self] }
        set { self[TitlebarSpreadsKey.self] = newValue }
    }
    /// Whether the row's groups that come and go are there (`TitlebarRowModel.way`).
    fileprivate var titlebarWay: TitlebarRowModel.Way {
        get { self[TitlebarWayKey.self] }
        set { self[TitlebarWayKey.self] = newValue }
    }
    /// How far down the controls' row has stepped (`TitlebarFit`).
    var titlebarStep: Int {
        get { self[TitlebarStepKey.self] }
        set { self[TitlebarStepKey.self] = newValue }
    }
}

extension View {
    /// A title bar control's tooltip, which is also its name for VoiceOver (an icon has no text of
    /// its own), without the shortcut in brackets.
    func titlebarHelp(_ text: String) -> some View {
        let shortcut = text.hasSuffix(")") ? text.range(of: " (", options: .backwards) : nil
        return help(text).accessibilityLabel(shortcut.map { String(text[..<$0.lowerBound]) } ?? text)
    }
}

/// A title bar control that opens a menu, looking like the bar's buttons (`TitlebarHover`).
struct TitlebarMenu<Label: View, Items: View>: View {
    let help: String
    @ViewBuilder let items: Items
    @ViewBuilder let label: Label

    var body: some View {
        Menu { items } label: { label }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .modifier(TitlebarHover())
            .titlebarHelp(help)
    }
}

/// The » menu of a row that stepped down (`TitlebarFit`): what left the bar, as menu items, as
/// on a toolbar.
struct TitlebarOverflow<Items: View>: View {
    @ViewBuilder let items: Items

    var body: some View {
        TitlebarGroup { TitlebarMenu(help: "More") { items } label: { TitlebarSymbol(name: "chevron.right.2") } }
    }
}

extension Notification.Name {
    /// The window's title rests elsewhere (`TitlebarTitle`); the object is the window.
    static let titlebarTitleMoved = Notification.Name("LeafTitlebarTitleMoved")
    /// Title bar controls other than the centrepiece moved (see `TitlebarHost`); the object is
    /// the window.
    static let titlebarControlsMoved = Notification.Name("LeafTitlebarControlsMoved")
}

/// Each window's controls at its end (`TitlebarPlacement.end`).
@MainActor private enum TitlebarEnd {
    static let controls = NSMapTable<NSWindow, NSView>.weakToWeakObjects()
}

/// The controls the button is down on (see `TitlebarHost.Host.press`).
@MainActor private enum TitlebarPress {
    static weak var on: NSView?
    private static var time: TimeInterval = 0

    /// Every host hears of the same press.
    static func begins(_ e: NSEvent) {
        if time != e.timestamp { on = nil }
        time = e.timestamp
    }
    /// The button is up again: once the controls have had that.
    static func ended() {
        let was = time
        DispatchQueue.main.async { if time == was { on = nil } }
    }
}

/// The views `TitlebarHost` puts into the title bar, whatever their content.
protocol TitlebarLayer: NSView {
    var placement: TitlebarPlacement { get }
    /// Where the controls rest (their frame may be wider while they glide there).
    var resting: NSRect { get }
    /// The controls' width with all the room they want.
    var wanted: CGFloat { get }
    /// The controls' width stepped down as far as they go.
    var least: CGFloat { get }
    /// Each control's area in it.
    var cells: [CGRect] { get }
    /// Has it light the control the pointer is over now, if any.
    func pointerMoved()
}

/// A window's controls in its title bar: `content`, in a row at the end of its last pane
/// (see `TitlebarHost`). One view for the window whatever panes show, so
/// that it stays, and what stays in it glides, as they change. Every row shares this spacing (and `TitlebarInk`).
/// (The window moves from its whole bar, `TitlebarDragBand`.)
///
/// While its pane's content is scrolled under the bar (`titlebarFloats`), each group of controls
/// stands on its own pill of Liquid Glass (`TitlebarGlass`), which comes up out of the plain bar
/// as the content leaves its resting place and settles back into it when the content returns.
struct TitlebarStrip<Content: View>: View {
    /// Space between two groups of controls.
    static var spacing: CGFloat { 10 }
    /// Room before the first control, and after the last.
    static var leading: CGFloat { 8 }
    static var trailing: CGFloat { 10 }
    var placement = TitlebarPlacement.trailing
    /// The title bar's height, toolbar included (see `TitlebarHeight`).
    let height: CGFloat
    /// See `TitlebarHost.inputs`.
    var inputs: AnyHashable?
    @ViewBuilder let content: Content

    var body: some View {
        TitlebarHost(placement, of: inputs) {
            HStack(spacing: Self.spacing) { content }
                .padding(.leading, Self.leading)
                .padding(.trailing, Self.trailing)
        }
            .frame(maxWidth: .infinity)
            .frame(height: TitlebarHover.band(height))
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    /// A popover from a title bar pill, in the window's own tone, panel and content alike, on a
    /// solid panel. It hangs from a stand-in behind the pill that keeps the window's tone: a
    /// popover takes its panel's appearance where it is attached, so one attached to a pill gone
    /// light over a page drew a white panel in a dark window. Solid, because a see-through panel
    /// turned grey over a white page, where no ink reads well.
    func titlebarPopover<P: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> P) -> some View {
        background {
            Color.clear
                .popover(isPresented: isPresented, arrowEdge: .bottom) { content().presentationBackground(.background) }
                .modifier(TitlebarTone.Undone())
        }
    }
}

private struct TitlebarOnPaperKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Whether a pill lies over paper (`TitlebarTone`).
    var titlebarOnPaper: Bool {
        get { self[TitlebarOnPaperKey.self] }
        set { self[TitlebarOnPaperKey.self] = newValue }
    }
}

/// The window's own scheme and signal colours (the theme's), kept under a pill's tone.
struct WindowTone: Equatable {
    let scheme: ColorScheme
    let signals: Signals
}

private struct WindowToneKey: EnvironmentKey {
    static let defaultValue: WindowTone? = nil
}

extension EnvironmentValues {
    /// See `TitlebarTone`.
    var windowTone: WindowTone? {
        get { self[WindowToneKey.self] }
        set { self[WindowToneKey.self] = newValue }
    }
}

/// Every pill on the title bars, for the haze round them (`TitlebarHaze`).
@MainActor enum TitlebarPills {
    static let views = NSHashTable<NSView>.weakObjects()

    /// The pills on `window`'s title bar, in window coordinates.
    static func frames(in window: NSWindow) -> [NSRect] {
        views.allObjects.filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
            .map { $0.convert($0.bounds, to: nil) }.filter { $0.minY < window.frame.height }     // (not those waiting: `TitlebarRow`)
    }
}

/// The pages under the title bar, as the PDF views show them there (`LeafPDFView.pagesInWindow`):
/// whether a pill lies over paper or over the theme's own colours decides its tone
/// (`TitlebarGlass`). Asked again whenever pages or pills move (`titlebarPaperMoved`).
@MainActor enum TitlebarPaper {
    private static let views = NSHashTable<LeafPDFView>.weakObjects()
    static func add(_ view: LeafPDFView) { views.add(view) }

    /// Whether `rect` (window coordinates) lies over a page: once two thirds of it does (a
    /// page's edge, faded, still reads dark), until under 60% does. Between, it keeps what it
    /// `was`, so a tone doesn't flip back and forth on an edge.
    static func overPages(_ rect: NSRect, in window: NSWindow, was: Bool? = nil) -> Bool {
        let paper = coverage(of: rect, in: window)
        return was == true ? paper >= 0.6 : paper > 2.0 / 3
    }

    /// The colour of the page that `rect` lies over (`was`: did already), or nil if it isn't over one.
    static func page(under rect: NSRect, in window: NSWindow, was: Bool) -> NSColor? {
        guard overPages(rect, in: window, was: was) else { return nil }
        func shared(_ sheet: TitlebarHaze.Sheet) -> CGFloat {
            let part = sheet.frame.intersection(rect)
            return part.width * part.height
        }
        let most = shown(in: window).flatMap(\.sheets).max { shared($0) < shared($1) }
        return most?.ground.flatMap(NSColor.init(cgColor:)) ?? .white
    }

    /// The pages in `pane` that cast a shade, in window coordinates (`LeafPDFView.shaded`).
    static func shaded(in pane: NSView) -> [NSRect] {
        views.allObjects.filter { $0.isDescendant(of: pane) && !$0.isHiddenOrHasHiddenAncestor }.flatMap(\.shaded)
    }

    private static func shown(in window: NSWindow) -> [LeafPDFView] {
        views.allObjects.filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// The narrow gap between one page and the next counts as paper: passing under a control,
    /// it would flip the ink for a moment.
    private static let pageBreak: CGFloat = 24

    /// The share of `rect` (window coordinates) that lies over a page.
    private static func coverage(of rect: NSRect, in window: NSWindow) -> CGFloat {
        guard rect.width > 0, rect.height > 0 else { return 0 }
        let paper = shown(in: window).flatMap(\.pagesInWindow)
            .map { $0.insetBy(dx: 0, dy: -pageBreak / 2).intersection(rect) }.filter { !$0.isNull }
            .reduce(0) { $0 + $1.width * $1.height }
        return min(1, paper / (rect.width * rect.height))           // page breaks may overlap
    }
}

extension Notification.Name {
    /// What lies under a window's title bar pills changed: pages or pills moved (posted with
    /// the window).
    static let titlebarPaperMoved = Notification.Name("LeafTitlebarPaperMoved")
}

/// The areas of the title bar's controls, in the `TitlebarHost`'s coordinates.
struct TitlebarCells: PreferenceKey {
    static let space = "titlebar"
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

private struct TitlebarGrowKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    /// How much larger a title bar control's icon is drawn: under the pointer, or pressed.
    var titlebarGrow: CGFloat {
        get { self[TitlebarGrowKey.self] }
        set { self[TitlebarGrowKey.self] = newValue }
    }
}

/// Whether the window that title bar controls belong to is key, main or neither, for
/// `controlActiveState`. SwiftUI takes that from the window of the hosting view, and the title
/// bar's hosting views (see `TitlebarHost`) are moved out of the SwiftUI hierarchy, where it
/// reports them inactive while their window is key. So the window is watched here instead.
@MainActor final class TitlebarWindow: ObservableObject {
    @Published private(set) var state = ControlActiveState.key
    /// The window's display scale: SwiftUI's own doesn't follow a window to another display in the
    /// title bar's hosting views (see `TitlebarHost`).
    @Published private(set) var scale: CGFloat = 2
    private let observers = Observers()

    func watch(_ w: NSWindow) {
        observers.removeAll()
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                     NSWindow.didChangeBackingPropertiesNotification] {
            observers.observe(name, object: w) { [weak self, weak w] _ in
                self?.update(w)
            }
        }
        update(w)
    }

    private func update(_ w: NSWindow?) {
        let s: ControlActiveState = w?.isKeyWindow == true ? .key : w?.isMainWindow == true ? .active : .inactive
        if s != state { state = s }
        if let w, w.backingScaleFactor != scale { scale = w.backingScaleFactor }
    }
}

/// Gives title bar controls their window's `controlActiveState` and display scale (see `TitlebarWindow`).
struct TitlebarActive: ViewModifier {
    @ObservedObject var window: TitlebarWindow
    func body(content: Content) -> some View {
        content.environment(\.controlActiveState, window.state).environment(\.displayScale, window.scale)
    }
}

/// Where the pointer is over the title bar's controls (in the `TitlebarHost`'s coordinates), or
/// nil; see `TitlebarHost.Host`.
final class TitlebarPointer: ObservableObject {
    @Published var location: CGPoint?
}

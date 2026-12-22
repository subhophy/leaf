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
/// Where the controls go (`TitlebarPlacement`): a pane's row at the end of the first pane (which
/// holds the title) or centred over a later one; just after the window's title, on its line; or
/// centred over the first pane under this view it fits in, never across the edge between two
/// panes (the view switcher, so it moves with the sidebar and the divider).
///
/// The bar is one line, shared as a toolbar's is, by priority: the title and what follows it
/// first, then each pane's trailing controls (up to the title, within their pane), then the
/// centrepiece (between the two). Each row is offered the room it has left (`room`), and a row
/// that is short of room steps down to a smaller form (`TitlebarFit`): its least needed controls
/// go into a » menu, and the centrepiece leaves the bar. So nothing overlaps,
/// at any width; everything the bar does is in the menu bar too.
struct TitlebarHost<Content: View>: NSViewRepresentable {
    let content: Content
    var placement: TitlebarPlacement

    init(_ placement: TitlebarPlacement = .trailing, @ViewBuilder content: () -> Content) {
        self.placement = placement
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
        // Offered their room (see `Host.room`), at the size they take in it: the host is sized to
        // fit them. When they change size (a page field appears, the sync status changes, a row
        // steps down), place them again: at once, so that they and their pill are drawn at the
        // new size together. (A turn later, a frame could show them centred in their old place.)
        v.host.content = AnyView(content
            .modifier(TitlebarInk())
            .modifier(TitlebarActive(window: host.keyState))
            .onGeometryChange(for: CGSize.self, of: \.size) { [weak v] size in v?.place(taking: size) }
            .environmentObject(host.pointer)
            .environment(\.signals, context.environment.signals)    // a host of its own: pass the window's on
            .environment(\.paperSignals, context.environment.paperSignals)
            .coordinateSpace(.named(TitlebarCells.space))
            .onPreferenceChange(TitlebarCells.self) { [weak host] cells in MainActor.assumeIsolated { host?.cells = cells } })
        v.place()
        // Again once the window has applied this update (a new title moves what follows it).
        DispatchQueue.main.async { [weak v] in v?.place() }
    }

    static func dismantleNSView(_ v: Anchor, coordinator: Void) { v.detach() }

    final class Anchor: NSView {
        let host = Host(rootView: AnyView(EmptyView()))
        private var placement: TitlebarPlacement { host.placement }
        private let observers = Observers()
        /// The title and the views that carry it, up to the title bar: when any of them moves
        /// (the sidebar comes or goes, the toolbar is laid out again), so does the title, and what
        /// follows it (see `follow`).
        private var titleChain: [NSView] = []
        private let titleObservers = Observers()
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
            // Before a click is dispatched (and so hit-tested), make sure the controls are still
            // in the current title bar and on top of it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                MainActor.assumeIsolated {
                    if let self, let ew = e.window, ew === self.window || ew === self.host.window {
                        self.ensureOnTop()
                        self.pressed = e.type == .leftMouseDown ? self.host.cell(at: e.locationInWindow) : nil
                    }
                }
                return e
            }
            host.keyState.watch(w)
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                observers.observe(name, object: w) { [weak self] _ in self?.place() }
            }
            observers.observe(NSMenu.didBeginTrackingNotification, queue: nil) { [weak self] n in
                if let menu = n.object as? NSMenu { self?.menuOpened(menu) }
            }
            // At once (no queue), while the click that closed the menu is still the current one.
            observers.observe(NSMenu.didEndTrackingNotification, queue: nil) { [weak self] _ in
                self?.menuClosed()
            }
            // Controls with a higher priority moved: the room left here changed. (The title's
            // follower ranks first and moves for none, so this ends.)
            observers.observe(.titlebarControlsMoved, object: w) { [weak self] _ in
                if let self, self.placement != .afterTitle, !self.placing { self.place() }
            }
            // A divider or the sidebar moved: the panes, and this view with them, moved too.
            observers.observe(NSSplitView.didResizeSubviewsNotification) { [weak self] n in
                guard let self, (n.object as? NSView)?.window === self.window else { return }
                self.place()
            }
            place()
        }

        // A pane that holds these is hidden or shown (a change of view).
        override func viewDidHide() { super.viewDidHide(); place() }
        override func viewDidUnhide() { super.viewDidUnhide(); place() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); place() }
        override func layout() { super.layout(); place() }

        private func stopObserving() {
            stopGliding()
            watch?.invalidate()
            watch = nil
            observers.removeAll()
            follow(nil, in: self)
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

        /// Nothing lies over the controls but other panes' title bar controls, which never
        /// overlap them. (Lifting one pane's controls over another's would take turns forever.)
        private func isOnTop(in parent: NSView) -> Bool {
            guard let i = parent.subviews.firstIndex(of: host) else { return false }
            return parent.subviews[(i + 1)...].allSatisfy { $0 is TitlebarLayer }
        }

        /// Put the controls on top. Moving a view drops its tracking area's idea of whether the
        /// pointer is inside, so the hover is taken afresh from where the pointer is.
        private func lift(in parent: NSView) {
            host.removeFromSuperview()
            parent.addSubview(host, positioned: .above, relativeTo: nil)
            host.pointerMoved()
        }

        /// Where the title, starting at `x` now, will start once the window settles, as the panes
        /// change or the sidebar comes or goes (nil at rest). AppKit moves it its own way, in steps, and not with the
        /// panes: it rests a fixed way from where the panes start, but never before a fixed place
        /// past the window buttons, where it rests with the sidebar hidden (`LeafSplitView.Title`,
        /// noted here whenever the title and the panes have held still).
        private func titleRest(_ x: CGFloat, in parent: NSView) -> CGFloat? {
            if leafSplit?.window !== window {
                leafSplit = window?.contentView.flatMap { Self.splitViews(in: $0) }?.compactMap { $0 as? LeafSplitView }.first
            }
            guard let split = leafSplit else { return nil }
            let now = parent.convert(split.bounds, from: split).minX
            guard let settled = split.settled(), let first = settled.first else {
                defer { titleSample = (x, now) }
                guard let last = titleSample, abs(last.x - x) < 0.5, abs(last.panes - now) < 0.5 else { return nil }
                let alone = split.arrangedSubviews.first?.isHidden == true
                if now - parent.bounds.minX < 1 { LeafSplitView.title.floor[alone] = x } else { LeafSplitView.title.inset = x - now }
                return nil
            }
            titleSample = nil
            let start = parent.convert(first.rect, from: split).minX, alone = first.index == 1
            let buttons = window?.standardWindowButton(.zoomButton).map { parent.convert($0.bounds, from: $0).maxX } ?? parent.bounds.minX
            let t = LeafSplitView.title
            // (What isn't known yet, from what is: the same way past the window buttons as past the panes' start.)
            guard let inset = t.inset ?? t.floor[alone].map({ $0 - buttons }), let floor = t.floor[alone] ?? t.inset.map({ buttons + $0 })
            else { return x + start - now }
            return max(start + inset, floor)
        }

        /// The title's start and the panes', when last placed at rest (see `titleRest`).
        private var titleSample: (x: CGFloat, panes: CGFloat)?

        /// The window's panes (found once, again only when they leave it).
        private weak var leafSplit: LeafSplitView?

        /// The window title's text (not its field, which is wider), in `parent`'s coordinates.
        private func titleText(in parent: NSView) -> (field: NSTextField, rect: NSRect)? {
            guard let w = window, let title = TitleMenu.titleField(in: w) else { return nil }
            var t = parent.convert(title.bounds, from: title)
            t.size.width = min(title.attributedStringValue.size().width, t.width)
            return (title, t)
        }

        /// Watches `title` and the views up to `parent` that carry it, to follow it wherever it moves.
        private func follow(_ title: NSView?, in parent: NSView) {
            var chain: [NSView] = [], v = title
            while let view = v, view !== parent { chain.append(view); v = view.superview }
            guard chain != titleChain else { return }
            titleChain = chain
            titleObservers.removeAll()
            for v in chain {
                v.postsFrameChangedNotifications = true
                titleObservers.observe(NSView.frameDidChangeNotification, object: v) { [weak self] _ in self?.place() }
            }
        }

        /// What comes before these controls in priority, in `parent`'s coordinates: the end of
        /// the window buttons, the title and what follows it (`lead`), and, for the centrepiece,
        /// the start of the trailing controls (`trail`).
        private func obstacles(in parent: NSView) -> (lead: CGFloat, trail: CGFloat?) {
            let others = parent.subviews.compactMap { $0 as? TitlebarLayer }.filter { $0 !== host }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap {
                window?.standardWindowButton($0).map { b in parent.convert(b.bounds, from: b).maxX }
            }
            // The title as it will rest (`titleRest`), by its whole text while it moves (AppKit may
            // squeeze its field on the way); its pill reaches past it (`TitlebarBacking.pad`), and
            // what follows it goes half a gap after it (see `place`).
            let title = titleText(in: parent).map { t -> CGFloat in
                guard let x = titleRest(t.rect.minX, in: parent) else { return t.rect.maxX }
                return x + t.field.attributedStringValue.size().width
            }
            let after = others.filter { $0.placement == .afterTitle && $0.frame.width > 0 }
                .map { o in title.map { $0 + TitlebarStrip<EmptyView>.spacing / 2 + o.frame.width } ?? o.frame.maxX }
            let lead = (buttons + [title.map { $0 + TitlebarBacking.pad }].compactMap { $0 } + after).max() ?? parent.bounds.minX
            let trail = placement == .centre
                ? others.filter { $0.placement == .trailing && $0.resting.width > 0 }.map(\.resting.minX).min() : nil
            return (lead, trail)
        }

        /// The room these controls have in the title bar (`full` is this view's rect there), and
        /// where they go in it from `x`, their own place: trailing controls take their pane's
        /// width from the title on; the centrepiece takes what is left between the title and the
        /// trailing controls, within one pane (`panes`), with room to breathe (`centre`).
        private func fit(_ x: CGFloat, width: CGFloat, full: NSRect, in parent: NSView) -> (room: CGFloat?, x: CGFloat) {
            let gap = TitlebarStrip<EmptyView>.spacing
            let (lead, trail) = obstacles(in: parent)
            switch placement {
            case .afterTitle:
                return (nil, x)
            case .trailing:
                guard let span = rowSpan(full, lead: lead + gap, in: parent) else { return (host.room, x) }
                host.spreads = span.spreads
                return (span.to - span.from, x)
            case .centre:
                let c = centre(width, among: panes(in: parent, full: full), from: lead, to: trail ?? parent.bounds.maxX)
                return (c.room, c.x)
            }
        }

        /// The room the centrepiece keeps clear on either side, from its neighbours and from the
        /// edges of its pane, so it never looks squeezed in.
        private static var air: CGFloat { 24 }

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
        /// row's least needed controls, and the row steps down first). Across it the row's groups
        /// spread evenly (`spreads`), rather than huddle in one place; only right after the title,
        /// with nothing between, they keep packed to the pane's end. Nil in a pane on its way
        /// out: the row stays put.
        private func rowSpan(_ full: NSRect, lead: CGFloat, in parent: NSView) -> (from: CGFloat, to: CGFloat, spreads: Bool)? {
            guard let own = ownPane(full, in: parent) else { return nil }
            let (pane, before) = own
            let kept = centrepiece(before: before, parent: parent).map { $0 + 2 * Self.air }
            let end = min(pane.maxX, parent.bounds.maxX)       // never past the window's edge
            guard !before.isEmpty else {
                let start = max(pane.minX, lead + (kept ?? 0))
                if let from = centred(over: pane, from: start, to: end) { return (from, end, true) }
                guard let kept, host.row.slots > 0 else { return (start, end, kept != nil) }
                return (evenStart(after: lead - TitlebarStrip<EmptyView>.spacing, centrepiece: kept - 2 * Self.air,
                                  slots: CGFloat(host.row.slots), end: end, min: start), end, true)
            }
            let start = pane.minX + (kept ?? Self.air)
            return (centred(over: pane, from: start, to: end) ?? start, end, true)
        }

        /// Where a row with a group to centre (`TitlebarRow.centred`) starts: that group in the
        /// middle of `pane` where the stretch from `from` to `to` has room for it so, else as near
        /// as it does; nil for a row with none.
        private func centred(over pane: NSRect, from: CGFloat, to: CGFloat) -> CGFloat? {
            guard let w = host.row.centred else { return nil }
            let x = pane.midX - w / 2 - TitlebarStrip<EmptyView>.leading
            return Swift.max(Swift.min(x, to - host.wanted), from)
        }

        /// Where a row that spreads to `end` starts, after the centrepiece (`centrepiece` wide), which
        /// goes centred between the title's end (`lead`) and it, so the centrepiece's two gaps and
        /// the row's `slots` gaps between its groups all come out alike (from `min` on, which
        /// leaves the centrepiece its air). With the row's start r, its packed width P, its leading
        /// padding p and its packed gap between groups s₀ (two gaps and a divider):
        ///   (r − lead − w)/2 + p = s₀ + (end − r − P)/q  ⇒  r = (q(lead + w + 2s₀ − 2p) + 2(end − P))/(q + 2).
        private func evenStart(after lead: CGFloat, centrepiece w: CGFloat, slots q: CGFloat, end: CGFloat, min: CGFloat) -> CGFloat {
            let p = TitlebarStrip<EmptyView>.leading, s0 = 2 * TitlebarStrip<EmptyView>.spacing + 1, packed = host.wanted
            let r = (q * (lead + w + 2 * s0 - 2 * p) + 2 * (end - packed)) / (q + 2)
            return Swift.max(Swift.min(r, end - packed), min)
        }

        /// Where a pane's row of controls `width` wide goes (see `rowSpan`): spread, from the
        /// stretch's start; packed, at its end.
        private func row(_ width: CGFloat, full: NSRect, in parent: NSView) -> CGFloat {
            guard let span = rowSpan(full, lead: obstacles(in: parent).lead + TitlebarStrip<EmptyView>.spacing, in: parent)
            else { return host.resting.minX }
            return span.spreads ? span.from : span.to - width
        }

        /// This view's pane, and the panes shown before it, in the split view that holds it (as
        /// they end, see `ending`); `full`, and none before, outside a split view; nil in a pane
        /// on its way out.
        private func ownPane(_ full: NSRect, in parent: NSView) -> (rect: NSRect, before: [NSRect])? {
            var v: NSView = self
            while let up = v.superview {
                if let s = up as? NSSplitView, s.isVertical, s.arrangedSubviews.contains(v) {
                    let panes = ending(s, in: parent)
                    guard let i = panes.firstIndex(where: { $0.pane === v }) else { return nil }
                    return (panes[i].rect, panes[..<i].map(\.rect))
                }
                v = up
            }
            return (full, [])
        }

        /// The panes under this view, left to right, in `parent`'s coordinates (as they end, see
        /// `ending`): those of a side-by-side split view spanning it (one window's editor and
        /// PDF), else this view.
        private func panes(in parent: NSView, full: NSRect) -> [NSRect] {
            func spans(_ s: NSSplitView) -> Bool {
                guard s.isVertical, s.window === window else { return false }
                let r = parent.convert(s.bounds, from: s)
                return abs(r.minX - full.minX) < 1 && abs(r.maxX - full.maxX) < 1
            }
            // The innermost that spans it: the window's sidebar split can span the same width when its
            // sidebar is hidden, with all the panes as one.
            if split.map(spans) != true { split = window?.contentView.flatMap { Self.splitViews(in: $0) }?.last(where: spans) }
            let panes = split.map { ending($0, in: parent).map(\.rect) } ?? []
            return panes.isEmpty ? [full] : panes
        }

        /// The split view whose panes `panes` reads (found once, again only when it no longer spans this view).
        private weak var split: NSSplitView?

        /// The panes of `split` that show, and where, in `parent`'s coordinates: while they slide
        /// from one view to another, or the sidebar comes or goes, as they will rest
        /// (`LeafSplitView.settled`), so what is placed by them heads straight for where it will
        /// rest (see `follow`), not by way of a pane that goes or a frame laid out half way.
        private func ending(_ split: NSSplitView, in parent: NSView) -> [(pane: NSView, rect: NSRect)] {
            if let s = split as? LeafSplitView, let panes = s.settled() {
                return panes.map { (s.arrangedSubviews[$0.index], parent.convert($0.rect, from: s)) }
            }
            return split.arrangedSubviews.filter { !$0.isHidden && $0.bounds.width > 0 }
                .map { ($0, parent.convert($0.bounds, from: $0)) }
        }

        /// The split views in `view`, each before those inside it.
        private static func splitViews(in view: NSView) -> [NSSplitView] {
            [view as? NSSplitView].compactMap { $0 } + view.subviews.flatMap(splitViews)
        }

        /// Where the controls' place was last.
        private var target: NSRect?

        /// Where the controls are while they glide, and when: each edge on its own spring.
        private var glider: (lo: Spring, hi: Spring, time: CFTimeInterval)?
        private var ticker: Ticker?
        /// A move of an edge of the place larger than this, at once, is a jump.
        private static var jump: CGFloat { 12 }

        /// Where the controls are shown for their place `rect`: there, as their place moves along
        /// with the window, a pane or the divider; but when it jumps (a view changes, the sidebar
        /// comes or goes, or the divider takes the switcher to the other pane), its two edges glide
        /// after it on the panes' own spring (`PaneSlide`), from where and as fast as they are, so
        /// a new jump mid-way bends their path rather than breaking it, and the controls are laid
        /// out between them meanwhile (a row that spreads re-spreads as it goes, so each control
        /// keeps its own path). Time on it goes at most a frame's worth a frame, so a busy frame
        /// slows the glide rather than skipping it. None under Reduce Motion.
        private func follow(_ rect: NSRect, in parent: NSView) -> NSRect {
            defer { target = rect }
            let now = CACurrentMediaTime()
            if glider == nil, let last = target, abs(rect.minX - last.minX) > Self.jump || abs(rect.maxX - last.maxX) > Self.jump,
               host.superview === parent, host.frame.width > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let shown = host.shown ?? host.frame
                glider = (Spring(x: shown.minX), Spring(x: shown.maxX), now)
                let t = Ticker()
                t.onFrame = { [weak self] _ in self?.place() }
                t.start(on: self)
                ticker = t
            }
            guard var g = glider else { return rect }
            let dt = CGFloat(min(now - g.time, 1.0 / 30))
            g = (g.lo.step(to: rect.minX, dt), g.hi.step(to: rect.maxX, dt), now)
            if g.lo.rests(at: rect.minX), g.hi.rests(at: rect.maxX) { stopGliding(); return rect }
            glider = g
            return NSRect(x: g.lo.x, y: rect.minY, width: max(g.hi.x - g.lo.x, 0), height: rect.height)
        }

        /// A critically damped spring at `x`, moving at `speed`, solved exactly over each step.
        private struct Spring {
            var x: CGFloat, speed: CGFloat = 0
            func step(to goal: CGFloat, _ dt: CGFloat) -> Spring {
                let w = PaneSlide.omega, k = exp(-w * dt), off = x - goal, push = speed + w * off
                return Spring(x: goal + (off + push * dt) * k, speed: (speed - w * push * dt) * k)
            }
            func rests(at goal: CGFloat) -> Bool { abs(x - goal) < 0.25 && abs(speed) < 4 }
        }

        private func stopGliding() {
            glider = nil
            ticker?.stop()
            ticker = nil
        }

        /// Places the controls at once at `size`, their new one, told from inside their host's own
        /// layout, where the host can't be asked its size (it answers zero); and again a turn
        /// later, from the host itself.
        func place(taking size: CGSize) {
            guard host.shown == nil else { return }          // (gliding: they are drawn at a size of the glide's)
            host.incoming = size
            place()
            host.incoming = nil
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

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
                host.removeFromSuperview(); return
            }
            let parent = titlebarView ?? self
            // Nothing to follow in full screen, where the title is off the window.
            if parent === self, placement == .afterTitle { host.removeFromSuperview(); return }
            if host.superview !== parent || !isOnTop(in: parent) { lift(in: parent) }
            let full = parent === self ? bounds : parent.convert(convert(bounds, to: nil), from: nil)
            // The room first (it can change their size), where it is limited: in the title bar.
            if parent !== self { host.room = fit(0, width: 0, full: full, in: parent).room } else { host.room = nil; host.spreads = false }
            let size = host.incoming ?? host.fittingSize
            // (In full screen, where the controls stay here, as in the title bar: by their panes.)
            let x = switch placement {
            case .trailing: bounds.maxX - size.width        // (packed: in full screen they have no room set)
            case .centre: centre(size.width, among: panes(in: self, full: bounds), from: bounds.minX, to: bounds.maxX).x
            case .afterTitle: bounds.minX
            }
            let mine = NSRect(x: x, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
            var r = mine
            if parent !== self {
                r = parent.convert(convert(mine, to: nil), from: nil)
                r.origin.y = parent.bounds.midY - size.height / 2       // centred in the bar itself
                let text = placement == .afterTitle ? titleText(in: parent) : nil
                if placement == .afterTitle { follow(text?.field, in: parent) }
                if let text {
                    let title = text.field, t = text.rect
                    r.origin.x = t.maxX + TitlebarStrip<EmptyView>.spacing / 2
                    // On the line of the title's text, not its field (which is taller than the text):
                    // the middles of the two texts' lowercase letters (half their x-heights above
                    // their baselines) level, as the status is set smaller than the title. Over a
                    // subtitle the title moves up, and the controls stay in the middle of the bar,
                    // beside the two lines.
                    let own = host.firstBaselineOffsetFromTop
                    if own > 0, window?.subtitle.isEmpty != false {
                        let fb = title.firstBaselineOffsetFromTop
                        let b = parent.convert(NSPoint(x: 0, y: title.isFlipped ? fb : title.bounds.height - fb), from: title).y
                        let up = ((title.font?.xHeight ?? 0) - TitlebarHover.statusFont.xHeight) / 2
                        r.origin.y = parent.isFlipped ? b - up - own : b + up - (size.height - own)
                    }
                }
                if placement == .trailing { r.origin.x = row(r.width, full: full, in: parent) }
                if placement == .centre { r.origin.x = fit(r.minX, width: r.width, full: full, in: parent).x }
            }
            // On whole device pixels, as the system's own buttons are (a half point on Retina).
            let rounded = parent.backingAlignedRect(r, options: .alignAllEdgesNearest)
            host.resting = rounded
            let shown = placement == .afterTitle ? rounded : parent.backingAlignedRect(follow(rounded, in: parent), options: .alignAllEdgesNearest)
            // A frame that moves each frame in the title bar has AppKit lay its title out again
            // each time (the title stepped back and forth by 11 pt), so while they glide the frame
            // stays put. Controls that keep their width are carried by their layer, from their
            // place, by the edge they rest against (the centrepiece by its middle). A spreading row
            // changes width on the way: its frame holds every place it passes (it grows, at most),
            // and the row is laid out at `shown` within it.
            let glides = shown != rounded, slides = glides && !host.spreads
            let frame = glides && !slides ? host.frame.union(shown).union(rounded) : rounded
            let moved = host.frame != frame
            if moved { host.frame = frame }
            host.shown = glides ? shown : nil
            host.slide(!slides ? 0 : placement == .centre ? shown.midX - rounded.midX : shown.maxX - rounded.maxX)
            // The frame takes effect in this frame's drawing, the row's new span only at SwiftUI's
            // next update: lay it out now, so both are drawn together.
            if host.span(glides && !slides ? shown : nil, in: frame) || moved { host.layoutSubtreeIfNeeded() }
            guard moved else { return }
            if let w = window { NotificationCenter.default.post(name: .titlebarPaperMoved, object: w) }
            host.pointerMoved()                                           // moved under the pointer
            if placement != .centre, let w = window {
                NotificationCenter.default.post(name: .titlebarControlsMoved, object: w)
            }
        }
    }

    final class Host: NSHostingView<AnyView>, TitlebarLayer {
        var placement = TitlebarPlacement.trailing
        /// The controls' new size while this is still laying them out (`Anchor.place(taking:)`).
        var incoming: CGSize?
        /// The controls, shown in `room`.
        var content = AnyView(EmptyView()) { didSet { show() } }
        /// The width the controls may take, offered to them (see `TitlebarFit`); nil for any.
        /// Set before their size is asked for: the new room is laid out at once.
        var room: CGFloat? {
            didSet { if room.map({ ($0 * 2).rounded() }) != oldValue.map({ ($0 * 2).rounded() }) { row.room = room } }
        }
        /// Where the controls rest, in the title bar.
        var resting = NSRect.zero
        /// Where the controls are drawn while they glide (`Anchor.follow`), in the title bar; nil
        /// at rest.
        var shown: NSRect?
        /// Lays a spreading row out over `rect` (in the title bar) within `frame`; nil to fill
        /// the frame. Whether that changed.
        func span(_ rect: NSRect?, in frame: NSRect) -> Bool {
            let span = rect.map { NSRect(x: $0.minX - frame.minX, y: 0, width: $0.width, height: frame.height) }
            guard row.span != span else { return false }
            row.span = span
            return true
        }
        /// Draws the controls `dx` from their frame, by their layer alone (clicks meanwhile go to
        /// where they are headed). By the layer's sublayers: AppKit sets the layer's own transform
        /// back whenever it lays the title bar out, which dropped the controls to their place
        /// mid-glide; it leaves the sublayers' alone.
        func slide(_ dx: CGFloat) {
            wantsLayer = true
            guard let layer, layer.sublayerTransform.m41 != dx else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayerTransform = CATransform3DMakeTranslation(dx, 0, 0)
            CATransaction.commit()
        }

        /// Whether the controls spread across their room (see `Anchor.rowSpan`).
        var spreads: Bool {
            get { row.spreads }
            set { if newValue != row.spreads { row.spreads = newValue } }
        }

        /// The room and spreading as the controls are shown them, and what they tell of their row.
        let row = TitlebarRowModel()

        private func show() { rootView = AnyView(TitlebarHostedRow(row: row) { content }) }

        var wanted: CGFloat {
            measure.rootView = AnyView(TitlebarRoom(width: nil) { content })     // else its smallest form
            return measure.fittingSize.width
        }
        private lazy var measure = NSHostingView(rootView: AnyView(EmptyView()))
        /// Each control's whole highlighted area (see `TitlebarHover`), top-left origin.
        var cells: [CGRect] = []
        let pointer = TitlebarPointer()
        /// Whether the window these controls belong to is key (see `TitlebarWindow`).
        let keyState = TitlebarWindow()

        // MARK: Pointer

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

        /// Where the pointer is now, over these controls or not.
        func pointerMoved() {
            guard let w = window else { pointer.location = nil; return }
            let p = topLeft(convert(w.convertFromScreen(NSRect(origin: NSEvent.mouseLocation, size: .zero)).origin, from: nil))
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

/// Where `TitlebarHost` puts its controls.
enum TitlebarPlacement { case trailing, centre, afterTitle }

/// Offers its content `width` (none: any), and takes the size the content takes in it.
private struct TitlebarRoom: Layout {
    let width: CGFloat?
    /// While a spreading row glides (see `Anchor.follow`): where in the host it is laid out.
    var span: CGRect? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let row = subviews.first else { return }
        guard let span else { return row.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)) }
        row.place(at: CGPoint(x: bounds.minX + span.minX, y: bounds.minY), proposal: ProposedViewSize(width: span.width, height: nil))
    }
}

/// Title bar controls that step down when their row is short of room (see `TitlebarHost`):
/// `content(0)` is the full row, `content(n)` the row with its `n` least needed controls gone
/// (into a » menu, `TitlebarOverflow`). The first that fits is shown, always at its own size;
/// with no room for any, the last. Each step is one row (spaced as `TitlebarStrip`'s), so that it
/// is weighed whole, not control by control.
struct TitlebarFit<Content: View>: View {
    /// How many steps down there are.
    let steps: Int
    @ViewBuilder let content: (Int) -> Content
    @Environment(\.titlebarRow) private var row

    var body: some View {
        let spreads = row?.spreads == true
        ViewThatFits(in: .horizontal) {
            ForEach(0...steps, id: \.self) { step in
                TitlebarRow(spreads: spreads, model: row) { content(step) }
                    .fixedSize(horizontal: !spreads, vertical: true)
            }
        }
    }
}

/// What a host's controls are shown (`room`, whether they `spread`), and what their row tells
/// of itself: how many gaps between groups it spreads over (`slots`).
final class TitlebarRowModel: ObservableObject {
    @Published var room: CGFloat?
    @Published var spreads = false
    /// Where in the host a spreading row is laid out while it glides; nil to fill it.
    @Published var span: NSRect?
    var slots = 0
    /// The width of the group the row centres (`TitlebarCentred`), if it has one.
    var centred: CGFloat?
}

/// A host's controls in their room, the row model passed down to `TitlebarFit`.
private struct TitlebarHostedRow<Content: View>: View {
    @ObservedObject var row: TitlebarRowModel
    @ViewBuilder let content: Content

    var body: some View {
        TitlebarRoom(width: row.room, span: row.span) { content }
            .environment(\.titlebarRow, row)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)   // from the frame's start, however wide it is meanwhile
    }
}

/// A row of title bar controls, `TitlebarStrip.spacing` apart. Spreading, it takes all the
/// width it is offered, the room over shared evenly between its groups (a divider stays midway
/// between two), a lone control at its end; a row that starts with a group to centre
/// (`TitlebarCentred`) has that group at its start (placed by `Anchor.rowSpan`) and the rest
/// packed at its end. Its ideal width, which `TitlebarFit` fits by, stays the packed one.
private struct TitlebarRow: Layout {
    let spreads: Bool
    let model: TitlebarRowModel?

    private func packed(_ subviews: Subviews) -> (sizes: [CGSize], width: CGFloat) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let gaps = CGFloat(max(subviews.count - 1, 0)) * TitlebarStrip<EmptyView>.spacing
        return (sizes, sizes.reduce(gaps) { $0 + $1.width })
    }

    /// Each gap's group gap (the gaps on either side of a divider make one), and how many.
    private func slots(_ subviews: Subviews) -> (of: [Int], count: Int) {
        var of: [Int] = [], slot = -1
        for i in subviews.indices.dropLast() {
            if !subviews[i][TitlebarSeparator.self] { slot += 1 }
            of.append(max(slot, 0))
        }
        return (of, slot + 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (sizes, width) = packed(subviews)
        let height = sizes.map(\.height).max() ?? 0
        guard spreads, let offered = proposal.width, offered.isFinite, offered > width else { return CGSize(width: width, height: height) }
        return CGSize(width: offered, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (sizes, width) = packed(subviews), (of, count) = slots(subviews)
        let centres = subviews.count > 1 && subviews[0][TitlebarCentred.self]
        model?.slots = count
        model?.centred = centres ? sizes[0].width : nil
        let over = spreads ? max(bounds.width - width, 0) : 0
        // The room over, by gap: all after a group to centre, else shared evenly between the groups.
        func extra(_ i: Int) -> CGFloat {
            centres ? (i == 0 ? over : 0) : over / CGFloat(count) / CGFloat(of.filter { $0 == of[i] }.count)
        }
        var x = bounds.minX + (subviews.count == 1 ? over : 0)
        for (i, (view, size)) in zip(subviews, sizes).enumerated() {
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
            guard i < of.count else { break }
            x += size.width + TitlebarStrip<EmptyView>.spacing + extra(i)
        }
    }
}

/// Marks a divider between groups in a `TitlebarRow`.
private struct TitlebarSeparator: LayoutValueKey { static let defaultValue = false }
/// Marks the group a `TitlebarRow` centres over its pane, as its first.
private struct TitlebarCentred: LayoutValueKey { static let defaultValue = false }

extension View {
    /// Has a `TitlebarRow` that starts with this centre it over its pane where there is room.
    func titlebarCentred() -> some View { layoutValue(key: TitlebarCentred.self, value: true) }
}

private struct TitlebarRowKey: EnvironmentKey { static let defaultValue: TitlebarRowModel? = nil }

extension EnvironmentValues {
    /// The row model of the host the controls are in (`TitlebarRow`).
    fileprivate var titlebarRow: TitlebarRowModel? {
        get { self[TitlebarRowKey.self] }
        set { self[TitlebarRowKey.self] = newValue }
    }
}

extension View {
    /// A title bar control's tooltip, which is also its name for VoiceOver (an icon has no text of
    /// its own), without the shortcut in brackets.
    func titlebarHelp(_ text: String) -> some View {
        help(text).accessibilityLabel(text.replacing(#/ \([^)]*\)$/#, with: ""))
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
    /// Title bar controls other than the centrepiece moved (see `TitlebarHost`); the object is
    /// the window.
    static let titlebarControlsMoved = Notification.Name("LeafTitlebarControlsMoved")
}

/// The views `TitlebarHost` puts into the title bar, whatever their content.
protocol TitlebarLayer: NSView {
    var placement: TitlebarPlacement { get }
    /// Where the controls rest (their frame may be wider while they glide there).
    var resting: NSRect { get }
    /// The controls' width with all the room they want.
    var wanted: CGFloat { get }
}

/// A pane's controls in the title bar: `content`, in a row at the pane's trailing end, or
/// centred over a pane after the first (see `TitlebarHost`). Every pane's controls share this spacing (and `TitlebarInk`).
/// (The window moves from its whole bar, `TitlebarDragBand`.)
///
/// While its pane's content is scrolled under the bar (`titlebarFloats`), each group of controls
/// stands on its own pill of Liquid Glass (`TitlebarGlass`), which comes up out of the plain bar
/// as the content leaves its resting place and settles back into it when the content returns.
struct TitlebarStrip<Content: View>: View {
    /// Space between two groups of controls.
    static var spacing: CGFloat { 10 }
    /// Room before the first control.
    static var leading: CGFloat { 8 }
    /// The title bar's height, toolbar included (see `TitlebarHeight`).
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        TitlebarHost {
            HStack(spacing: Self.spacing) { content }
                .padding(.leading, Self.leading)
                .padding(.trailing, 10)
        }
            .frame(maxWidth: .infinity)
            .frame(height: TitlebarHover.band(height))
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// Title bar controls on a pill of frosted glass, floating over the content under the bar, every
/// pill alike (`Glass`). The glass takes the tone of what lies under it: light, with dark ink, over pages;
/// the theme's own over text, so a pill over a dark editor is dark glass, not a light patch.
/// The same glass in an inactive window, as the system draws it there (no outline or backing
/// of Leaf's own).
struct TitlebarGlass: ViewModifier {
    /// On a pill of its own; or, false, on the title's (`TitlebarBacking`), taking only the ink.
    var pill = true
    /// Whether the whole content fades in an inactive window; false where it fades its own ink.
    var fadesInk = true

    func body(content: Content) -> some View {
        content
            .modifier(TitlebarInk.Fade(shown: fadesInk))
            .modifier(Glass(shown: pill))
            .modifier(TitlebarTone())
    }

    /// Glass of Leaf's own: the clearest material (a blur of what lies under it, faintly
    /// tinted) and the lit rim. Over paper the material lets a little of the page through as it
    /// is (`paperClear`): on white, with no colour for a blur to carry, it read as flat frosted
    /// grey (7% of what lies under it showing, against 9 to 14% over the editor). The haze
    /// under the bar keeps the ink readable on it. macOS's Liquid Glass drew pills made after the window opened (on a view
    /// switch) whiter and clearer than the ones made with it, whatever variant was asked for.
    private struct Glass: ViewModifier {
        var shown: Bool
        @Environment(\.titlebarOnPaper) private var onPaper
        /// How much of the page shows through the material over paper, unblurred.
        private static let paperClear = 0.03
        func body(content: Content) -> some View {
            content
                .background {
                    if shown {
                        Capsule().fill(.ultraThinMaterial).opacity(onPaper ? 1 - Self.paperClear : 1)
                    }
                }
                .overlay { if shown { Rim() } }
        }
    }

    /// The glass's lit edge, as iOS draws it: bright along the top, fading round the sides, a
    /// little light again at the bottom. Dark on light glass, where a bright edge vanishes.
    private struct Rim: View {
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            let ink: Color = scheme == .dark ? .white : .black
            let top = scheme == .dark ? 0.35 : 0.14
            Capsule()
                .strokeBorder(LinearGradient(colors: [ink.opacity(top), ink.opacity(top / 5), ink.opacity(top / 2)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// A pill takes the tone of what lies under most of it (`TitlebarPaper`): light over a page,
/// the theme's elsewhere, its glass and all its ink alike (frosted glass hides what lies
/// behind, so ink reads on the glass, not on what is under it). Crisp: no glow, which read
/// as blur.
struct TitlebarTone: ViewModifier {
    @State private var overPages = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.signals) private var signals
    @Environment(\.paperSignals) private var paperSignals
    @Environment(\.windowTone) private var window

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, overPages ? .light : scheme)
            .environment(\.signals, overPages ? paperSignals : signals)       // amber that reads on light glass
            .environment(\.titlebarOnPaper, overPages)
            .environment(\.windowTone, window ?? WindowTone(scheme: scheme, signals: signals))
            .background(Probe(overPages: $overPages))
    }

    /// The window's own tone again, not the pill's: for what a pill opens (`titlebarPopover`).
    struct Undone: ViewModifier {
        @Environment(\.colorScheme) private var scheme
        @Environment(\.signals) private var signals
        @Environment(\.windowTone) private var window
        func body(content: Content) -> some View {
            content
                .environment(\.colorScheme, window?.scheme ?? scheme)
                .environment(\.signals, window?.signals ?? signals)
        }
    }

    /// Asks `TitlebarPaper` about its own frame whenever pages or pills move.
    private struct Probe: NSViewRepresentable {
        @Binding var overPages: Bool
        func makeNSView(context: Context) -> Tracker { Tracker() }
        func updateNSView(_ v: Tracker, context: Context) {
            v.report = { now in DispatchQueue.main.async { overPages = now } }
            v.check()
        }

        final class Tracker: NSView {
            var report: (Bool) -> Void = { _ in }
            private var over: Bool?
            private let observers = Observers()

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                observers.removeAll()
                TitlebarPills.views.add(self)
                if let w = window {
                    observers.observe(.titlebarPaperMoved, object: w) { [weak self] _ in self?.check() }
                }
                check()
            }

            override func layout() {
                super.layout()
                check()
            }

            func check() {
                guard let w = window else { return }
                let now = TitlebarPaper.overPages(convert(bounds, to: nil), in: w, was: over)
                guard now != over else { return }
                over = now
                report(now)
            }
        }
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
            .map { $0.convert($0.bounds, to: nil) }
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

    /// The narrow gap between one page and the next counts as paper: passing under a control,
    /// it would flip the ink for a moment.
    private static let pageBreak: CGFloat = 24

    /// The share of `rect` (window coordinates) that lies over a page.
    private static func coverage(of rect: NSRect, in window: NSWindow) -> CGFloat {
        guard rect.width > 0, rect.height > 0 else { return 0 }
        let paper = views.allObjects
            .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
            .flatMap(\.pagesInWindow)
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

/// Title bar controls that belong together, side by side, on one pill of glass.
struct TitlebarGroup<Content: View>: View {
    /// False where its pill is drawn for it (`TitlebarGlass.pill`).
    var pill = true
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .font(TitlebarHover.font)
            .modifier(TitlebarGlass(pill: pill))
    }
}

/// The title bar controls' colour: the label colour, faded to the strength of the secondary label
/// colour when the window is not the key window. The fade is an opacity, not a colour, because a
/// menu's label (the sync status, the settings) is drawn by AppKit in the label colour whatever
/// SwiftUI's foreground style.
/// The ink fades on its pill, not with it (`TitlebarGlass`).
struct TitlebarInk: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.primary)
    }

    struct Fade: ViewModifier {
        var shown = true
        @Environment(\.controlActiveState) private var state
        @Environment(\.colorScheme) private var scheme

        func body(content: Content) -> some View {
            content.opacity(shown && state == .inactive ? TitlebarInk.fade(scheme) : 1)
        }
    }

    /// The secondary label colour's strength over the label colour's, in the scheme's appearance
    /// (the tertiary one, the plain title bar's, all but vanished on clear glass).
    static func fade(_ scheme: ColorScheme) -> CGFloat {
        var fade: CGFloat = 1
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            func alpha(_ c: NSColor) -> CGFloat { c.usingColorSpace(.sRGB)?.alphaComponent ?? 1 }
            fade = alpha(.secondaryLabelColor) / alpha(.labelColor)
        }
        return fade
    }
}

/// The gap between two groups of title bar controls, each on its own pill.
struct TitlebarDivider: View {
    var body: some View { Color.clear.frame(width: 1, height: 18).layoutValue(key: TitlebarSeparator.self, value: true) }
}

/// The title bar's buttons: a highlight under the pointer and while pressed, as the system's
/// title bar buttons have, so a click shows at once.
struct TitlebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration)
    }

    private struct StyledLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .modifier(TitlebarHover(pressed: configuration.isPressed))
                .opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// The areas of the title bar's controls, in the `TitlebarHost`'s coordinates.
struct TitlebarCells: PreferenceKey {
    static let space = "titlebar"
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

/// The hit area and highlight of a title bar control: a capsule at least `size`, the whole
/// of which takes the click (not only the glyph's pixels; see `TitlebarHost.Host`), lit under
/// the pointer and when pressed: on its glass, the control's icon grows a little under the pointer
/// and shrinks while pressed, as glass controls do (a lit capsule would be a pill inside the
/// pill), drawn at each size (`TitlebarSymbol`) so it stays sharp.
struct TitlebarHover: ViewModifier {
    /// The height of the band the controls are centred in: the title bar's, or in full screen,
    /// where there is none, room for a pill clear of the screen's edge.
    static func band(_ bar: CGFloat) -> CGFloat { max(bar, size.height + TitlebarStrip<EmptyView>.spacing) }

    /// The controls' scale (their hover area).
    static let scale: CGFloat = 1.1
    /// Every title bar control's size, in whole points so that it lands on the pixel grid.
    static let size = CGSize(width: (32 * scale).rounded(), height: (30 * scale).rounded())
    /// The size of every icon on the bar, a little taller than the traffic lights. Icons are
    /// drawn with the same optical area (`SymbolInk`), so a wide one is a little lower, a tall
    /// one a little narrower, and a heavy one a little smaller.
    static let glyph = CGSize(width: 16.5, height: 14.5)
    /// How much larger an outlined sheet (a document, a window, the sidebar) is drawn: a thin
    /// outline round an empty sheet reads smaller than a line drawing of the same size.
    static let outlineScale: CGFloat = 1.12
    /// Whether a symbol is an outlined sheet, by SF Symbols' names: one with a sheet (`doc`,
    /// `rectangle`, `sidebar`, `macwindow`, as in `arrow.down.doc`) and nothing filled.
    static func isOutlinedSheet(_ symbol: String) -> Bool {
        let parts = symbol.split(separator: ".")
        return parts.contains { ["doc", "rectangle", "sidebar", "macwindow"].contains($0) }
            && !parts.contains { $0.hasPrefix("fill") }
    }
    /// The bar's labels (the page).
    static let font = Font.system(size: 15.5)
    /// The status beside the title (`SyncBadge`), set as body text.
    static var statusFont: NSFont { .preferredFont(forTextStyle: .body) }
    /// Space either side of a control's text, as on a toolbar's text button.
    static let textInset: CGFloat = 14 * scale
    /// The room an icon has on either side in its control: the gap between a control's ink and
    /// the next thing on its pill.
    static var room: CGFloat { (size.width - glyph.width) / 2 }

    var pressed = false
    @EnvironmentObject private var pointer: TitlebarPointer
    @Environment(\.isEnabled) private var isEnabled
    @State private var cell = CGRect.zero

    func body(content: Content) -> some View {
        let lit = isEnabled && pointer.location.map { cell.contains($0) } == true
        content
            .frame(minWidth: Self.size.width, minHeight: Self.size.height)
            .contentShape(Capsule())
            .environment(\.titlebarGrow, pressed ? 0.94 : lit ? 1.06 : 1)
            .background(GeometryReader { g in
                Color.clear.preference(key: TitlebarCells.self, value: [g.frame(in: .named(TitlebarCells.space))])
            })
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TitlebarCells.space)) } action: { cell = $0 }
    }
}

/// An icon on the title bar: its symbol's ink, with the area of `TitlebarHover.glyph`. A symbol's
/// image carries padding that differs from symbol to symbol (room for text alignment), so sizing
/// images draws their shapes at different sizes and heights; the ink alone, at one area, draws
/// every icon the same size to the eye, centred. Under the pointer it is drawn a little larger,
/// pressed a little smaller (`titlebarGrow`): drawn at that size, never a scaled bitmap.
struct TitlebarSymbol: View {
    let name: String
    @Environment(\.titlebarGrow) private var grow

    /// Each side's scale from the common optical area: `TitlebarHover.outlineScale` for an
    /// outlined sheet, wherever it is on the bar.
    static func scale(_ name: String) -> CGFloat {
        TitlebarHover.isOutlinedSheet(name) ? TitlebarHover.outlineScale : 1
    }

    var body: some View {
        Image(nsImage: SymbolInk.image(name, scale: Self.scale(name) * grow)).renderingMode(.template)
    }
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

/// A symbol sized by its ink, at the optical area of `TitlebarHover.glyph` (each side times
/// `scale`), and centred on its ink to the eye (see `image`). How large a glyph reads goes with both the box its ink spans
/// and how much ink fills it: a tall document reads larger than a square magnifier of the same box
/// area. So a sparse icon is drawn larger: each side is √(glyph area / A) · (lineCoverage /
/// coverage)^¼, the optical area (box area A times √coverage) of a line drawing of
/// `TitlebarHover.glyph`'s box at `lineCoverage`. A dense one (a solid ▶) keeps the box area,
/// never smaller: on the bar, shrunk by its ink, it read smaller than the rest. The symbol is drawn once, large (`fine` times the text size), to measure its ink;
/// each icon is that drawing, cropped to the ink and resampled to the display's pixels, so what is
/// measured is what is shown, in the symbol's own proportions. (Drawing the symbol again at the
/// small size let the system fit it to whole pixels, a little flatter or narrower each time.) The
/// image is whole points with room around the ink, so it lands on the pixel grid and its
/// anti-aliased edges are never cut.
@MainActor enum SymbolInk {
    private static let fine: CGFloat = 8
    /// The share of its box a regular-weight line drawing inks (the bar's magnifiers, palette and
    /// » measure 0.26 to 0.34); a symbol at this coverage or more keeps the plain box area.
    private static let lineCoverage: CGFloat = 0.3
    /// The share of its box a solid shape inks: ▶ measures 0.58; the bar's outlined sheets, the
    /// densest line drawings, 0.32 to 0.48.
    private static let solidCoverage: CGFloat = 0.53
    private static var drawn: [String: (symbol: NSImage, ink: CGRect, centre: CGPoint, coverage: CGFloat)] = [:]
    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String, scale larger: CGFloat = 1) -> NSImage {
        let key = "\(name)@\(larger)"
        if let i = cache[key] { return i }
        guard let (symbol, ink, centre, coverage) = inked(name) else { return NSImage(size: NSSize(width: 1, height: 1)) }
        // The ink's size in points, at one optical area for every symbol.
        let g = TitlebarHover.glyph
        let k = larger * (g.width * g.height / (ink.width * ink.height)).squareRoot()   // points per pixel of the large drawing
            * max(1, pow(lineCoverage / coverage, 0.25))
        let inked = CGSize(width: ink.width * k, height: ink.height * k)
        let margin: CGFloat = 1                          // room for the edges' anti-aliasing
        // The point drawn at the image's centre. A solid shape is seen by its mass: halfway from
        // its box centre to its centre of mass, so a ▶, heavy at its flat side, sits centred to
        // the eye. A line drawing is seen by its outline (its strokes' mass says little about its
        // shape), so it stays centred on its box, as does any symmetric symbol.
        let pull: CGFloat = coverage >= solidCoverage ? 0.5 : 0
        let optical = CGPoint(x: ink.midX + pull * (centre.x - ink.midX), y: ink.midY + pull * (centre.y - ink.midY))
        let shift = CGSize(width: abs(optical.x - ink.midX) * k, height: abs(optical.y - ink.midY) * k)
        let size = NSSize(width: (inked.width + 2 * (margin + shift.width)).rounded(.up),
                          height: (inked.height + 2 * (margin + shift.height)).rounded(.up))
        // The symbol's own outlines, drawn at the size they are shown (for whatever display, at
        // whatever scale), its optical centre at the image's: as sharp as the system's own
        // symbols. (A bitmap of the large drawing, resampled, smeared straight strokes across pixels.)
        let origin = CGPoint(x: size.width / 2 - optical.x * k, y: size.height / 2 - optical.y * k)
        let image = NSImage(size: size, flipped: true) { _ in
            symbol.draw(in: NSRect(x: origin.x, y: origin.y, width: symbol.size.width * k, height: symbol.size.height * k),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }

    /// The symbol at `fine` times its text size, its ink's bounds in its pixels when drawn so, the
    /// ink's centre of mass, and the share of those bounds its ink covers.
    private static func inked(_ name: String) -> (NSImage, CGRect, CGPoint, CGFloat)? {
        if let d = drawn[name] { return (d.symbol, d.ink, d.centre, d.coverage) }
        // The symbol itself drawn large (its image at the default size is whole points, a little
        // off its proportions), one pixel per point.
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: fine * NSFont.systemFontSize, weight: .regular)),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(symbol.size.width.rounded(.up)),
                                         pixelsHigh: Int(symbol.size.height.rounded(.up)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let data = rep.bitmapData else { return nil }
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current = context
        symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
        NSGraphicsContext.restoreGraphicsState()
        var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1, alpha = 0, sumX = 0, sumY = 0
        for y in 0..<rep.pixelsHigh {                    // rows from the top
            for x in 0..<rep.pixelsWide {
                let a = Int(data[y * rep.bytesPerRow + x * 4 + 3])
                guard a > 0 else { continue }
                alpha += a; sumX += a * x; sumY += a * y
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        // Top-left origin, as CGImage cropping counts.
        let ink = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        // Pixel centres, so a symmetric ink's centre of mass is its box's centre.
        let centre = CGPoint(x: CGFloat(sumX) / CGFloat(alpha) + 0.5, y: CGFloat(sumY) / CGFloat(alpha) + 0.5)
        let coverage = CGFloat(alpha) / 255 / (ink.width * ink.height)
        drawn[name] = (symbol, ink, centre, coverage)
        return (symbol, ink, centre, coverage)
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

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
/// the title bar is a strip in a window of its own, and the controls go there.
///
/// This view itself takes no clicks: the area around the controls still moves the window.
struct TitlebarHost<Content: View>: NSViewRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ v: Anchor, context: Context) {
        v.host.rootView = AnyView(content)
        v.place()
    }

    static func dismantleNSView(_ v: Anchor, coordinator: Void) { v.detach() }

    final class Anchor: NSView {
        let host = Host(rootView: AnyView(EmptyView()))
        private var tokens: [NSObjectProtocol] = []
        private var monitor: Any?

        override init(frame: NSRect) {
            super.init(frame: frame)
            host.anchor = self
        }
        required init?(coder: NSCoder) { fatalError() }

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
                    }
                }
                return e
            }
            let nc = NotificationCenter.default
            for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                         NSWindow.didExitFullScreenNotification] {
                tokens.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            // A divider or the sidebar moved: the panes, and this view with them, moved too.
            tokens.append(nc.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: nil,
                                         queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self, (n.object as? NSView)?.window === self.window else { return }
                    self.place()
                }
            })
            place()
        }

        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
        override func setFrameOrigin(_ p: NSPoint) { super.setFrameOrigin(p); place() }
        override func layout() { super.layout(); place() }

        private func stopObserving() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func detach() {
            stopObserving()
            host.removeFromSuperview()
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        /// The window's title bar view: in its own title bar, or in full screen in the strip
        /// window that holds it.
        private var titlebarView: NSView? {
            guard let bar = window?.standardWindowButton(.closeButton)?.superview, bar.window != nil else { return nil }
            return bar
        }

        /// Re-places the controls if the title bar was rebuilt, or lifts them back on top if
        /// something was stacked over them.
        func ensureOnTop() {
            let parent = titlebarView ?? self
            guard host.superview === parent else { place(); return }
            if parent.subviews.last !== host { parent.addSubview(host, positioned: .above, relativeTo: nil) }
        }

        /// Moves the controls into the title bar view (or here, when there is none) over this
        /// view's trailing end.
        func place() {
            guard let w = window, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else {
                host.removeFromSuperview(); return
            }
            let size = host.fittingSize
            let parent = titlebarView ?? self
            if host.superview !== parent || parent.subviews.last !== host {
                host.removeFromSuperview()
                parent.addSubview(host, positioned: .above, relativeTo: nil)
            }
            let mine = NSRect(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
            var r = mine
            if parent !== self, let pw = parent.window {
                // Through the screen, as in full screen the title bar is in another window.
                let onScreen = w.convertToScreen(convert(mine, to: nil))
                r = parent.convert(pw.convertFromScreen(onScreen), from: nil)
                r.origin.y = parent.bounds.midY - size.height / 2       // centred in the bar itself
            }
            let rounded = r.integral
            if host.frame != rounded { host.frame = rounded }
        }
    }

    final class Host: NSHostingView<AnyView> {
        weak var anchor: Anchor?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// The controls changed size (e.g. the sync status text): place them again.
        override func invalidateIntrinsicContentSize() {
            super.invalidateIntrinsicContentSize()
            DispatchQueue.main.async { [weak self] in self?.anchor?.place() }
        }
    }
}

/// The title bar's buttons: a rounded highlight under the pointer and while pressed, as the
/// system's title bar buttons have, so a click shows at once.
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

/// The hit area and highlight of a title bar control: at least 28×24 points, the whole of which
/// takes the click (not only the glyph's pixels), lit under the pointer and when pressed.
struct TitlebarHover: ViewModifier {
    var pressed = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .frame(minWidth: 28, minHeight: 24)
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.primary.opacity(pressed ? 0.16 : hovering && isEnabled ? 0.08 : 0))
            }
            .onHover { hovering = $0 }
    }
}

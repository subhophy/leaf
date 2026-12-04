import AppKit
import SwiftUI

/// Puts SwiftUI controls into the window's own title bar view, at the place this view takes in
/// the layout (trailing, centred vertically).
///
/// Controls drawn by the content under a see-through title bar get their clicks only after the
/// title bar (and the toolbar in it) has decided the click isn't the start of a window drag, so
/// some clicks were lost to a drag and the rest felt late. Inside the title bar view they are
/// hit first, like the window buttons: every click lands at once, also the first click in an
/// inactive window. In full screen the title bar lives in a window of its own that slides in,
/// so there the controls stay in the content.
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
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard let w = window else { host.removeFromSuperview(); return }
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

        func detach() {
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            host.removeFromSuperview()
        }

        /// Moves the controls to the title bar view (or here, in full screen) over this view's
        /// trailing end.
        func place() {
            guard let w = window, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else {
                host.removeFromSuperview(); return
            }
            let size = host.fittingSize
            let bar = w.standardWindowButton(.closeButton)?.superview
            let parent: NSView = (bar?.window === w && !w.styleMask.contains(.fullScreen)) ? bar! : self
            if host.superview !== parent {
                host.removeFromSuperview()
                parent.addSubview(host)         // last, so above the toolbar in the title bar
            }
            let mine = NSRect(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
            let r = parent === self ? mine : parent.convert(convert(mine, to: nil), from: nil)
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

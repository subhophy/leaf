import AppKit
import SwiftUI

/// The AppKit side of a project window: ties the window to its store (so it can be brought to
/// the front, and the project closes with it), keeps each project's window size and place, and
/// gives the title the usual document behaviour.
/// ⌘-click on the title shows the path menu (from the window's represented file), and a
/// right-click or two-finger tap on the title shows Show in Finder, Copy Path and Open Project
/// Folder. Double-clicks are left to the title bar.
struct WindowHooks: NSViewRepresentable {
    let store: ProjectStore
    /// The open file, else the project folder.
    let document: URL?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> HookView {
        let v = HookView()
        v.coordinator = context.coordinator
        return v
    }

    func updateNSView(_ v: HookView, context: Context) {
        let c = context.coordinator
        c.store = store
        c.document = document
        c.attach(v.window)
        if let w = v.window, w.representedURL != document {
            // A file that comes or goes does so with a change of view (PDF Only shows none): once that has moved, as
            // AppKit lays the title bar out again for it.
            if (w.representedURL == nil) == (document == nil) { w.representedURL = document }
            else {
                DispatchQueue.main.asyncAfter(deadline: .now() + PaneSlide.duration + 0.05) { [weak w, weak c] in
                    if let w, let c, w.representedURL != c.document { w.representedURL = c.document }
                }
            }
        }
        if let w = v.window, let root = store.root { c.place(w, for: root) }
    }

    static func dismantleNSView(_ v: HookView, coordinator: Coordinator) { coordinator.detach() }

    final class HookView: NSView {
        weak var coordinator: Coordinator?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.attach(window)
            if let w = window, let doc = coordinator?.document, w.representedURL != doc { w.representedURL = doc }
            // Place the window now, not on SwiftUI's next update, which may only come with the
            // first change of layout (and would then undo a resize made before it).
            DispatchQueue.main.async { [weak self] in
                guard let self, let w = self.window, let c = self.coordinator, let root = c.store?.root else { return }
                c.place(w, for: root)
            }
        }
    }

    @MainActor final class Coordinator {
        weak var store: ProjectStore?
        var document: URL?
        private weak var window: NSWindow?
        private var monitor: Any?
        private let observers = Observers()

        func attach(_ w: NSWindow?) {
            guard let w, w !== window else { return }
            detach()
            window = w
            store?.window = w
            observers.observe(NSWindow.willCloseNotification, object: w) { [weak self] _ in
                self?.store?.close()
                self?.detach()
            }
            // Once it is placed, and by whichever coordinator has the window by then.
            w.saveFrame(observers) { [weak w] in Projects.remembersLast ? w.flatMap { Self.placed.object(forKey: $0) }.map { $0 as String } : nil }
            // Back from another window (the PDF's, say, closed) with nothing focused: the editor
            // takes the keys again, so typing goes on where it left off.
            observers.observe(NSWindow.didBecomeKeyNotification, object: w) { [weak w] _ in
                guard let w, w.firstResponder === w, let text = w.contentView?.firstSubview(LeafTextView.self),
                      !text.isHiddenOrHasHiddenAncestor else { return }
                w.makeFirstResponder(text)
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] e in
                MainActor.assumeIsolated { self?.titleMenu(for: e) == true } ? nil : e
            }
        }

        /// The project each window was placed for: a window is placed once, even when SwiftUI
        /// makes this view and its coordinator again (place() ran again on switching to PDF Only).
        private static let placed = NSMapTable<NSWindow, NSString>.weakToStrongObjects()

        /// Each project's window comes back where and at the size it was last left; one with no
        /// saved frame gets the default size (SwiftUI gives only the first window its default).
        func place(_ w: NSWindow, for root: URL) {
            let name = "Project " + Projects.key(root)
            guard Self.placed.object(forKey: w).map({ $0 as String }) != name else { return }
            Self.placed.setObject(name as NSString, forKey: w)
            let remember = Projects.remembersLast             // test runs leave the saved frames alone
            if !(remember && w.takeFrame(savedAs: name)) {
                let area = (w.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
                let size = NSSize(width: min(1280, area.width), height: min(800, area.height))
                if w.frame.width < size.width - 1 || w.frame.height < size.height - 1 {
                    var f = w.frameRect(forContentRect: NSRect(origin: .zero, size: size))
                    f.origin = NSPoint(x: w.frame.minX, y: w.frame.maxY - f.height)   // keep the top-left corner
                    w.setFrame(f, display: true)
                }
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            observers.removeAll()
        }

        /// Shows the title's menu for a right-click (or control-click) on the title; true if it did.
        private func titleMenu(for e: NSEvent) -> Bool {
            guard let w = window, e.window === w, let doc = document else { return false }
            if e.type == .leftMouseDown, !e.modifierFlags.contains(.control) { return false }
            guard let title = TitleMenu.hitTarget(in: w, at: e.locationInWindow) else { return false }
            NSMenu.popUpContextMenu(TitleMenu.menu(for: doc, project: store?.root), with: e, for: title)
            return true
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

enum TitleMenu {
    /// The window's title text, wherever the title bar or toolbar puts it.
    static func titleField(in w: NSWindow) -> NSTextField? {
        guard let frame = w.contentView?.superview, !w.title.isEmpty else { return nil }
        func find(_ v: NSView) -> NSTextField? {
            if v === w.contentView { return nil }
            if let t = v as? NSTextField, t.stringValue == w.title, !t.isHiddenOrHasHiddenAncestor,
               t.bounds.width > 0 { return t }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        return find(frame)
    }

    /// The title text or the document icon beside it, if `p` (window coordinates) is on one.
    static func hitTarget(in w: NSWindow, at p: NSPoint) -> NSView? {
        let targets: [NSView] = [titleField(in: w), w.standardWindowButton(.documentIconButton)].compactMap { $0 }
        return targets.first { !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(p) }
    }

    static func menu(for doc: URL, project: URL?) -> NSMenu {
        let m = NSMenu()
        m.addItem(MenuAction("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([doc]) })
        m.addItem(MenuAction("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(doc.path, forType: .string)
        })
        if let project {
            m.addItem(.separator())
            m.addItem(MenuAction("Open Project Folder") { NSWorkspace.shared.open(project) })
        }
        return m
    }
}

/// A window's size and place, saved by Leaf itself: SwiftUI's windows save theirs only under a name of SwiftUI's,
/// so `setFrameAutosaveName` has no effect on them.
extension NSWindow {
    func takeFrame(savedAs name: String) -> Bool {
        guard let saved = UserDefaults.standard.string(forKey: "Frame " + name) else { return false }
        setFrame(from: saved)
        // That only moves a window that isn't resizable, as SwiftUI's first isn't until it is laid out.
        let numbers = saved.split(separator: " ").compactMap { Double($0) }
        if !styleMask.contains(.resizable), numbers.count >= 4 {
            let room = screen?.visibleFrame.size ?? frame.size
            let size = NSSize(width: min(numbers[2], room.width), height: min(numbers[3], room.height))
            setFrame(NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height), display: false)
        }
        return true
    }

    /// Save it from now on under `name`, if there is one by then, as long as `observers` last; not in full screen,
    /// which has no size of its own.
    @MainActor func saveFrame(_ observers: Observers, as name: @escaping @MainActor () -> String?) {
        for change in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification] {
            observers.observe(change, object: self) { [weak self] _ in
                guard let self, !self.inLiveResize, !self.styleMask.contains(.fullScreen), let name = name() else { return }
                UserDefaults.standard.set(self.frameDescriptor, forKey: "Frame " + name)
            }
        }
    }
}

extension NSView {
    /// The first view of type `T` in this view's subtree, depth first.
    func firstSubview<T: NSView>(_ type: T.Type) -> T? {
        for v in subviews {
            if let t = v as? T ?? v.firstSubview(type) { return t }
        }
        return nil
    }
}

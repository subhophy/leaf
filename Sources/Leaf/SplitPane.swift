import AppKit
import SwiftUI

/// NSSplitView with a 7 pt divider that draws as a hairline. Because the divider is a real
/// strip that neither pane covers, the resize cursor appears reliably over it; with SwiftUI's
/// HSplitView the 1 pt divider shares its edge with the text view's and PDF view's own cursors.
final class LeafSplitView: NSSplitView {
    override var dividerThickness: CGFloat { 7 }

    override func drawDivider(in rect: NSRect) {
        // Nothing behind the strip: the panes share one background, drawn behind the split view.
        NSColor.separatorColor.setFill()
        let scale = window?.backingScaleFactor ?? 2
        NSRect(x: rect.midX - 0.5 / scale, y: rect.minY, width: 1 / scale, height: rect.height).fill()
    }
}

/// Two SwiftUI views side by side in a `LeafSplitView`. The divider position is remembered.
struct SplitPane<Left: View, Right: View>: NSViewRepresentable {
    let left: Left
    let right: Right
    var minLeft: CGFloat = 360
    var minRight: CGFloat = 320

    init(@ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.left = left()
        self.right = right()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LeafSplitView {
        let split = LeafSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = context.coordinator
        // The split view alone sizes the panes. By default a hosting view also pins its frame to
        // its SwiftUI content's min/ideal/max size with constraints; when those disagree with the
        // divider (e.g. after dragging it far), the content can be laid out and drawn beyond the
        // pane's frame, and events there miss the PDF view (hit testing stops at the frame).
        let l = NSHostingView(rootView: left), r = NSHostingView(rootView: right)
        l.sizingOptions = []
        r.sizingOptions = []
        split.addArrangedSubview(l)
        split.addArrangedSubview(r)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        let key = "LeafEditorPDFSplit"
        let hasSaved = UserDefaults.standard.object(forKey: "NSSplitView Subview Frames \(key)") != nil
        split.autosaveName = key
        if !hasSaved {
            DispatchQueue.main.async { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
        }
        return split
    }

    func updateNSView(_ split: LeafSplitView, context: Context) {
        context.coordinator.minLeft = minLeft
        context.coordinator.minRight = minRight
        (split.arrangedSubviews.first as? NSHostingView<Left>)?.rootView = left
        (split.arrangedSubviews.last as? NSHostingView<Right>)?.rootView = right
    }

    final class Coordinator: NSObject, NSSplitViewDelegate {
        var minLeft: CGFloat = 360
        var minRight: CGFloat = 320

        func splitView(_ s: NSSplitView, constrainMinCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            max(p, minLeft)
        }
        func splitView(_ s: NSSplitView, constrainMaxCoordinate p: CGFloat, ofSubviewAt i: Int) -> CGFloat {
            min(p, s.bounds.width - minRight - s.dividerThickness)
        }
    }
}

/// The strip of the window under the (see-through) title bar, over the editor and PDF panes.
/// Those panes extend up under the title bar, and their scroll views would otherwise take
/// drags there; this keeps the whole title bar moving the window, with the system's
/// double-click action (zoom or minimise, from System Settings ▸ Desktop & Dock).
/// Clicks below the title bar pass straight through.
struct TitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let w = window, let sv = superview else { return nil }
            let inWindow = sv.convert(point, to: nil)
            guard frame.contains(point), inWindow.y >= w.contentLayoutRect.maxY else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            guard let w = window else { return }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize" {
                case "Minimize": w.performMiniaturize(nil)
                case "None": break
                default: w.performZoom(nil)
                }
            } else {
                w.performDrag(with: event)
            }
        }
    }
}

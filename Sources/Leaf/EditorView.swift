import AppKit
import SwiftUI

/// Scroll view with thin overlay scrollers that fade out when idle and reappear while you
/// scroll or move the pointer near the right edge, even if System Settings says
/// "Show scroll bars: Always" or a mouse is connected.
final class OverlayScrollView: NSScrollView {
    private var tracking: NSTrackingArea?
    private var styleObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollerStyle = .overlay
        // macOS resets the style when the user plugs in a mouse or changes the setting.
        styleObserver = NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.scrollerStyle = .overlay }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        if p.x > bounds.maxX - 28 { flashScrollers() }       // pointer near the scroller: show it
    }
}

/// NSTextView that reports ⌘-click as "show this line in the PDF".
final class LeafTextView: NSTextView {
    var onCommandClick: ((Int) -> Void)?

    /// Edit ▸ Toggle Comment (⌘/): comment out the lines the selection touches (the caret's line
    /// if nothing is selected), or uncomment them if every non-blank one is already a comment.
    /// As in Xcode and VS Code, "% " goes in at the block's smallest indentation, so indentation
    /// is kept, and uncommenting removes the first "%" and one space after it. One undo step.
    @objc func toggleComment(_ sender: Any?) {
        let ns = string as NSString
        let sel = selectedRange()
        // a selection that ends just after a newline doesn't take in the next line
        let ends = sel.length > 0 && ns.character(at: NSMaxRange(sel) - 1) == 10
        let range = ns.lineRange(for: ends ? NSRange(location: sel.location, length: sel.length - 1) : sel)
        let block = ns.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        func indent(_ l: String) -> Int { l.prefix { $0 == " " || $0 == "\t" }.count }
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !content.isEmpty else { return }
        let commented = content.allSatisfy { $0.dropFirst(indent($0)).hasPrefix("%") }
        let column = content.map(indent).min() ?? 0
        let out = lines.map { l -> String in
            if l.trimmingCharacters(in: .whitespaces).isEmpty { return l }
            if commented {
                var rest = l.dropFirst(indent(l)).dropFirst()            // drop "%"
                if rest.first == " " { rest = rest.dropFirst() }
                return String(l.prefix(indent(l))) + rest
            }
            return String(l.prefix(column)) + "% " + l.dropFirst(column)
        }
        let replacement = out.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        guard shouldChangeText(in: range, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        undoManager?.setActionName("Toggle Comment")
        let length = (replacement as NSString).length - (trailingNewline ? 1 : 0)
        if sel.length == 0 {
            // keep the caret on the same character: shift it by the change if it sat past the marker
            let delta = (replacement as NSString).length - range.length
            let col = sel.location - range.location
            let at = col > (commented ? indent(lines[0]) : column) ? sel.location + delta : sel.location
            setSelectedRange(NSRange(location: min(max(at, range.location), range.location + length), length: 0))
        } else {
            setSelectedRange(NSRange(location: range.location, length: length))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let onCommandClick else {
            super.mouseDown(with: event); return
        }
        let idx = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let ns = string as NSString
        var line = 1
        ns.substring(to: min(idx, ns.length)).utf16.forEach { if $0 == 10 { line += 1 } }   // count "\n"
        setSelectedRange(NSRange(location: min(idx, ns.length), length: 0))
        onCommandClick(line)
    }
}

/// Plain text editor for SwiftUI, with LaTeX highlighting and no "smart" substitutions.
struct EditorView: NSViewRepresentable {
    @Binding var text: String
    /// 1-based line to scroll to and select; reset to nil once handled.
    @Binding var jumpToLine: Int?
    var palette: EditorPalette
    var font: EditorFontChoice
    var fontSize: CGFloat
    /// Leave the background to the view behind (a material) instead of painting the theme colour.
    var translucent = false
    var onCommandClick: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let size = scroll.contentSize
        let tv = LeafTextView(frame: NSRect(origin: .zero, size: size))
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(width: size.width, height: .greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = true

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 28, height: 24)
        // Search: the standard macOS find bar (Edit ▸ Find: ⌘F find, ⌥⌘F find & replace, ⌘G / ⇧⌘G
        // next / previous, ⌘E use selection), with matches highlighted as you type.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true

        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.25
        tv.defaultParagraphStyle = para

        scroll.documentView = tv
        tv.textStorage?.delegate = context.coordinator
        tv.string = text
        context.coordinator.shown = text
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? LeafTextView else { return }
        tv.onCommandClick = onCommandClick
        // `shown` is the very String last put in the view or pushed to the store, so while you
        // type this is an O(1) identity check, not a comparison of the whole document.
        if text != context.coordinator.shown {         // a different file was opened
            tv.string = text
            context.coordinator.shown = text
            tv.undoManager?.removeAllActions()
            context.coordinator.rehighlight(tv)
            tv.scroll(.zero)
            scroll.flashScrollers()                    // show where you are in the new file
        }
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        if let line = jumpToLine {
            context.coordinator.select(line: line, in: tv)
            DispatchQueue.main.async { jumpToLine = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: EditorView
        let highlighter = LaTeXHighlighter()
        private var appliedKey = ""
        /// The text the view and the store last agreed on.
        var shown = ""
        /// Characters edited since the last highlight, in current coordinates.
        private var pending: NSRange?

        init(_ parent: EditorView) { self.parent = parent }

        /// Every change of characters (typing, paste, undo, find & replace) passes through here.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range edited: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            guard let p = pending else { pending = edited; return }
            // Carry the earlier range across this edit: positions after the replaced text shift by
            // delta, positions inside it collapse to its end.
            let oldEnd = NSMaxRange(edited) - delta
            func map(_ x: Int) -> Int {
                x <= edited.location ? x : (x >= oldEnd ? x + delta : NSMaxRange(edited))
            }
            let a = map(p.location), b = max(map(NSMaxRange(p)), a)
            pending = NSUnionRange(NSRange(location: a, length: b - a), edited)
        }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView, let storage = tv.textStorage else { return }
            if let r = pending {
                pending = nil
                highlighter.highlight(storage, around: r)
            }
            let s = tv.string
            shown = s
            parent.text = s
        }

        /// Re-theme only when theme, font or size actually changed.
        func applyAppearance(to tv: NSTextView, scroll: NSScrollView) {
            let key = "\(parent.palette.name)|\(parent.font.rawValue)|\(parent.fontSize)|\(parent.translucent)"
            guard key != appliedKey else { return }
            appliedKey = key
            let p = parent.palette
            highlighter.theme = .init(palette: p, font: parent.font, size: parent.fontSize)

            tv.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
            scroll.appearance = tv.appearance             // overlay scroller contrasts with the background
            tv.drawsBackground = !parent.translucent
            tv.backgroundColor = p.background
            scroll.drawsBackground = !parent.translucent
            scroll.backgroundColor = p.background
            scroll.scrollerKnobStyle = p.isDark ? .light : .dark
            tv.insertionPointColor = p.cursor
            tv.selectedTextAttributes = [.backgroundColor: p.selection]
            tv.font = highlighter.theme.font
            tv.typingAttributes = [
                .font: highlighter.theme.font,
                .foregroundColor: p.text,
                .paragraphStyle: tv.defaultParagraphStyle ?? NSParagraphStyle.default,
            ]
            rehighlight(tv)
        }

        func rehighlight(_ tv: NSTextView) {
            guard let storage = tv.textStorage else { return }
            pending = nil
            highlighter.paragraphStyle = tv.defaultParagraphStyle ?? .default
            highlighter.highlight(storage)
        }

        func select(line: Int, in tv: NSTextView) {
            let ns = tv.string as NSString
            var current = 1, location = 0
            while current < line && location < ns.length {
                location = NSMaxRange(ns.lineRange(for: NSRange(location: location, length: 0)))
                current += 1
            }
            let range = ns.lineRange(for: NSRange(location: min(location, ns.length), length: 0))
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(range)
            tv.scrollRangeToVisible(range)
            tv.showFindIndicator(for: range)
        }
    }
}

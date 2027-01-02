import AppKit
import LeafTextKit
import SwiftUI

/// Plain text editor for SwiftUI, with LaTeX (and BibTeX) highlighting and no "smart" substitutions.
struct EditorView: NSViewRepresentable {
    /// The text to show when `revision` changes; edits go back through `onEdit`.
    var text: String
    var revision: Int
    /// Which file the text belongs to: new text for the same file keeps your place in it.
    var document: URL?
    /// Told the text after each edit, and the `revision` it was made in.
    var onEdit: (String, Int) -> Void
    /// Where you were in each file: a file shown again opens there.
    var places: Places
    /// Hands over the editor's end of what changes the open file from elsewhere, or follows its changes.
    var connect: (Coordinator) -> Void
    /// 1-based line to scroll to and select; reset to nil once handled.
    @Binding var jumpToLine: Int?
    var palette: EditorPalette
    var font: EditorFontChoice
    var fontWeight: EditorFontWeight
    var fontSize: CGFloat
    /// Space between the text and the editor's left and right edges; lines wrap within it.
    var margin = CGFloat(EditorMargin.regular.rawValue)
    var aids: EditorAids = []
    /// Leave the background to the view behind (a material) instead of painting the theme colour.
    var translucent = false
    var onCommandClick: (Int) -> Void
    /// The caret moved: where it is now (UTF-16 offset).
    var onCaret: ((Int) -> Void)? = nil
    /// The last typeset's issues in this file, marked in the text.
    var issues: [CompileIssue] = []
    /// An issue to go to and open the card of; reset to nil once handled.
    @Binding var shownIssue: CompileIssue?
    /// The card for an issue, given its line in the editor and a way to close it.
    var issueCard: (CompileIssue, IssueLine?, @escaping () -> Void) -> AnyView
    /// This file's to-dos, marked in the text, and how the document loads their packages.
    var todos: [Todo] = []
    var todoSetup = TodoSetup()
    /// A to-do to go to and open the card of; reset to nil once handled.
    @Binding var shownTodo: Todo.ID?
    /// The card for a to-do, given a way to close it.
    var todoCard: (Todo, @escaping () -> Void) -> AnyView
    /// The project's comments and tracked changes, and whether their cards stand beside the text.
    var reviewing: Reviewing
    var reviewsBeside = false
    /// Edits to make in this file, as one change you can undo; reset to nil once made.
    @Binding var edits: TodoEdits?
    /// The names completion offers.
    var names: NameIndex?
    /// The project and its main file, for Promote to Macro.
    var root: URL?
    var mainFile: URL?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = OverlayScrollView(frame: .zero)
        scroll.softEdge = true
        scroll.borderType = .noBorder

        let size = scroll.contentSize
        // TextKit 1, laid out in full: every line's height is known, so the view scrolls by exactly
        // the lines the caret moves (TextKit 2 estimates the lines it hasn't laid out yet, and
        // corrects them as they come into view, so holding ↓ made the text jump). Leaf also
        // measures lines through the layout manager, which would switch TextKit 2 off anyway.
        let tv = LeafTextView(size: size)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]

        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false                            // `EditHistory` instead
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        // No text checking at all (grammar, links, data detection, completion, inline predictions):
        // it suits prose, not LaTeX, and its per-keystroke work grows with the paragraph.
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.enabledTextCheckingTypes = 0
        tv.inlinePredictionType = .no
        tv.textContainerInset = NSSize(width: margin, height: 12)     // the title bar's inset is on top of this
        tv.margin = margin
        // Search: the standard macOS find bar (Edit ▸ Find: ⌘F find, ⌥⌘F find & replace, ⌘G / ⇧⌘G
        // next / previous, ⌘E use selection), with matches highlighted as you type.
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true

        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.25
        tv.defaultParagraphStyle = para

        tv.layoutManager?.delegate = tv.folds
        scroll.documentView = tv
        tv.textStorage?.delegate = context.coordinator
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        context.coordinator.textView = tv
        connect(context.coordinator)
        tv.onChange = { [weak coordinator = context.coordinator] in coordinator?.onChange?($0) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? LeafTextView else { return }
        tv.onCommandClick = onCommandClick
        tv.foldColor = palette.comment
        tv.signals = palette.signals
        let numbers = aids.contains(.lineNumbers) ? palette.comment : nil
        let guides = aids.contains(.environmentGuides)
            ? LeafTextView.GuideColors(line: palette.environment.withAlphaComponent(0.3),
                                       active: palette.environment.withAlphaComponent(0.75)) : nil
        tv.margin = margin
        tv.lineNumberColor = numbers
        tv.guideColors = guides
        tv.sectionRuleColor = aids.contains(.sectionLines) ? palette.brace.withAlphaComponent(0.45) : nil
        tv.matchColor = aids.contains(.matchingBrackets) ? palette.selection : nil
        tv.completer.automatic = aids.contains(.autocomplete)
        tv.completer.table = { [weak names] in names?.completions }
        tv.suggestion.enabled = aids.contains(.inlineSuggestions) && Syntax(document) == .latex
        tv.suggestion.table = tv.completer.table
        tv.suggestion.color = palette.text.withAlphaComponent(0.4)
        let c = context.coordinator
        // The same text under another name: the open file was moved. (Another file is always new text.)
        if revision == c.revision, document != c.document { c.document = document }
        let newText = revision != c.revision
        tv.isEditable = document != nil                  // with no file open, typing would go nowhere
        if newText {   // another file, or new text (a pull…)
            c.keepPlace()
            let back = document.flatMap { places[text: $0] }
            tv.load(text)
            c.revision = revision
            c.document = document
            tv.window?.undoManager?.removeAllActions()
            c.rehighlight(tv)
            if let back {                              // the same file, or one come back to: where you were
                tv.setSelectedRange(NSRange(location: back.caret.place(in: tv.nsString), length: 0))
                tv.restore(.init(index: back.top.place(in: tv.nsString), offset: back.offset))
            } else {                                   // a file opened for the first time: at its top
                scroll.scrollToTop()
                scroll.flashScrollers()                // show where you are in the new file
            }
            DispatchQueue.main.async { c.onLoad?() }
        }
        context.coordinator.applyAppearance(to: tv, scroll: scroll)
        tv.completer.style = .init(font: c.highlighter.theme.font, bold: c.highlighter.theme.bold, background: palette.background,
                                   text: palette.text, detail: palette.comment, mark: palette.command, selection: palette.selection)
        if let line = jumpToLine {
            context.coordinator.select(line: line, in: tv)
            DispatchQueue.main.async { jumpToLine = nil }
        }
        if newText || issues != c.issues {
            c.issues = issues
            tv.issueMarks = IssueMark.marks(for: issues, in: tv.nsString)
        }
        if newText || todos != c.todos || todoSetup != c.todoSetup {
            c.todos = todos
            c.todoSetup = todoSetup
            // Read from the text as it was a moment ago: only those still in place (each starts
            // with its `\` or `%`); the rest follow once the outline reads the text again.
            let text = tv.nsString
            tv.todoMarks = todos.filter { t in
                NSMaxRange(t.range) <= text.length && [TeXChar.backslash, TeXChar.percent].contains(text.character(at: t.range.location))
            }.map { TodoMark($0, inPDF: $0.isInPDF(todoSetup)) }
        }
        tv.todoSetup = todoSetup
        tv.onMarkClick = { [weak tv, weak c] mark in if let tv { c?.show(mark, in: tv) } }
        tv.onComment = { [weak tv, weak c] in if let tv { c?.comment(in: tv) } }
        tv.mayComment = { [weak reviewing] in reviewing?.canComment == true }
        c.showReviewCards(in: tv)
        tv.onPromote = Promote.isSource(document?.path ?? "") ? { [weak tv, weak c] in if let tv { c?.promote(in: tv) } } : nil
        if let batch = edits, let root, batch.file == document?.path(inside: root) {
            c.make(batch, in: tv)
            DispatchQueue.main.async { edits = nil }
        }
        if let issue = shownIssue {
            if let mark = tv.issueMarks.first(where: { $0.issue.id == issue.id }) {
                c.go(to: .issue(mark), in: tv)
            } else {
                c.select(line: issue.line, in: tv)
            }
            DispatchQueue.main.async { shownIssue = nil }
        }
        if let id = shownTodo {
            if let mark = tv.todoMarks.first(where: { $0.todo.id == id }) { c.go(to: .todo(mark), in: tv) }
            DispatchQueue.main.async { shownTodo = nil }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: EditorView
        weak var textView: LeafTextView?
        /// Told of each change made here, of a new text shown, and of the caret.
        var onChange: ((TextOp) -> Void)?, onLoad: (() -> Void)?, onCaret: (() -> Void)?
        let highlighter = SyntaxHighlighter()
        private lazy var inks = SyntaxInks(parent.palette)
        private var appliedLook = "", appliedFont = ""
        /// The store's text revision the view shows, and the file it belongs to.
        var revision = -1
        var document: URL?
        /// The issues the marks were made from, and the open card.
        var issues: [CompileIssue] = []
        var todos: [Todo] = []
        var todoSetup = TodoSetup()
        private var card: NSPopover?
        /// Characters edited since the last highlight, in current coordinates.
        private var pending: NSRange?

        init(_ parent: EditorView) { self.parent = parent }

        /// Note where you are in the file on show, to come back to.
        @MainActor func keepPlace() {
            guard let document, let tv = textView, let place = tv.place() else { return }
            let text = tv.nsString
            parent.places[text: document] = TextPlace(top: TextAnchor(place.index, in: text), offset: place.offset,
                                                      caret: TextAnchor(tv.selectedRange().location, in: text))
        }

        /// Every change of characters (typing, paste, undo, find & replace) passes through here.
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range edited: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            (storage.layoutManagers.first?.firstTextView as? LeafTextView)?.textChanged(edited, delta: delta)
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

        func textViewDidChangeSelection(_ note: Notification) {
            guard let tv = note.object as? NSTextView else { return }
            parent.onCaret?(tv.selectedRange().location)
            onCaret?()
        }

        func textDidChange(_ note: Notification) {
            guard let tv = note.object as? NSTextView, let storage = tv.textStorage as? LeafTextStorage else { return }
            if let r = pending {
                pending = nil
                highlighter.highlight(storage, around: r)
            }
            parent.onEdit(tv.string, revision)
        }

        /// New text for the open file from elsewhere (another program, a pull, a merge). Only what differs is
        /// replaced, so the caret, your place and Undo carry on around it. False if `file` isn't shown.
        func take(_ text: String, for file: URL) -> Bool {
            guard document == file, let tv = textView else { return false }
            let old = Array(tv.string.utf16)
            tv.take(TextOp(LineEdit.between(tv.string, text).map { $0.trimmed(in: old) }, in: old), by: .disk)
            return true
        }

        /// Re-theme only when theme, font or size actually changed. New colours are only drawn
        /// (`SyntaxInks`); a new font or other aids are set on the whole text.
        func applyAppearance(to tv: LeafTextView, scroll: NSScrollView) {
            let look = "\(parent.palette.name)|\(parent.translucent)"
            if look != appliedLook {
                appliedLook = look
                applyColors(to: tv, scroll: scroll)
            }
            let font = "\(parent.font.rawValue)|\(parent.fontWeight.rawValue)|\(parent.fontSize)|\(parent.aids.intersection(SyntaxHighlighter.aids).rawValue)"
            if font != appliedFont {
                // Keeping your place: a new font size reflows every line, and the same offset would show other text.
                let place = appliedFont.isEmpty ? nil : tv.place()
                applyFont(to: tv, again: !appliedFont.isEmpty)
                appliedFont = font
                if let place { tv.restore(place) }
            }
        }

        private func applyColors(to tv: LeafTextView, scroll: NSScrollView) {
            let p = parent.palette
            inks.palette = p
            tv.needsDisplay = true
            tv.appearance = NSAppearance(named: p.isDark ? .darkAqua : .aqua)
            scroll.appearance = tv.appearance             // overlay scroller contrasts with the background
            tv.drawsBackground = !parent.translucent
            // A textured paper lies over its base colour; the two average the palette's paper.
            let ground = p.grain ? PaperGrain.base(ink: p.text, paper: p.background) : p.background
            tv.backgroundColor = ground
            scroll.drawsBackground = !parent.translucent
            scroll.backgroundColor = ground
            scroll.scrollerKnobStyle = p.isDark ? .light : .dark
            tv.insertionPointColor = p.cursor
            tv.smoothsFonts = !p.isDark
            tv.grain = p.grain ? PaperGrain.texture(ink: p.text, paper: p.background) : nil
            tv.selectedTextAttributes = [.backgroundColor: p.selection]
        }

        /// `again`: the text is highlighted already.
        private func applyFont(to tv: LeafTextView, again: Bool) {
            let sameAids = highlighter.aids.intersection(SyntaxHighlighter.aids) == parent.aids.intersection(SyntaxHighlighter.aids)
            highlighter.theme = .init(font: parent.font, weight: parent.fontWeight, size: parent.fontSize, color: inks.ink)
            highlighter.aids = parent.aids
            if let lm = tv.layoutManager, let multiple = tv.defaultParagraphStyle?.lineHeightMultiple {
                let font = highlighter.theme.font, natural = lm.defaultLineHeight(for: font), height = natural * multiple
                tv.folds.row = (height, height - (natural - lm.defaultBaselineOffset(for: font)))
            }
            tv.typingAttributes = [
                .font: highlighter.theme.font,
                .foregroundColor: highlighter.theme.text,
                .paragraphStyle: tv.defaultParagraphStyle ?? NSParagraphStyle.default,
            ]
            if again, sameAids, let storage = tv.textStorage as? LeafTextStorage { highlighter.refont(storage) } else { rehighlight(tv) }
            tv.fitInsets()            // the numbers' width follows the font
        }

        func rehighlight(_ tv: NSTextView) {
            guard let storage = tv.textStorage as? LeafTextStorage else { return }
            pending = nil
            highlighter.syntax = Syntax(document)
            highlighter.paragraphStyle = tv.defaultParagraphStyle ?? .default
            highlighter.highlight(storage)
        }

        /// Put the caret at a mark, show exactly where it is, and open its card.
        func go(to mark: EditorMark, in tv: LeafTextView) {
            let r = mark.underlined ?? mark.range
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: r.location, length: 0))
            tv.centre(r)
            if r.length > 0 { tv.showFindIndicator(for: r) }
            show(mark, in: tv)
        }

        /// The mark's card, pointing at its first row of text.
        func show(_ mark: EditorMark, in tv: LeafTextView) {
            if case .review(let m) = mark {
                tv.activeReview = m.id
                if tv.reviewColumn != nil { return }                  // its card is there
            }
            let isReview = if case .review = mark { true } else { false }      // you may have clicked there to write
            open(at: tv.anchor(for: mark.underlined ?? mark.range), of: tv, takesKeys: !isReview) { close in
                switch mark {
                case .issue(let m): parent.issueCard(m.issue, line(of: m, in: tv), close)
                case .todo(let m): parent.todoCard(m.todo, close)
                case .review(let m): AnyView(ReviewCard(reviewing: parent.reviewing, id: m.id, close: close).padding(12).frame(width: 320)
                    .environment(\.signals, parent.palette.signals))
                }
            }
        }

        /// A card that points at `anchor`, closed by a click elsewhere or by what is in it. Unless it takes the keys, they
        /// go to the text until you click in the card.
        private func open(at anchor: NSRect, of tv: LeafTextView, _ behavior: NSPopover.Behavior = .transient, takesKeys: Bool = true,
                          _ content: (_ close: @escaping () -> Void) -> AnyView) {
            card?.close()
            let popover = NSPopover()
            popover.behavior = behavior
            let host = NSHostingController(rootView: content { [weak popover] in popover?.performClose(nil) })
            host.sizingOptions = .preferredContentSize
            popover.contentViewController = host
            popover.show(relativeTo: anchor, of: tv, preferredEdge: .maxY)
            card = popover
            tv.cardWhileTyping = takesKeys ? nil : popover
            guard !takesKeys else { return }
            // At once, and again when the card has chosen a control of its own to take the keys.
            func keepKeys() {
                tv.window?.makeKey()
                tv.window?.makeFirstResponder(tv)
            }
            keepKeys()
            DispatchQueue.main.async { keepKeys() }
        }

        /// The last row of the selection, scrolled into view: a card can't open at one that isn't.
        private func endOfSelection(in tv: LeafTextView) -> NSRect {
            let end = NSMaxRange(tv.selectedRange())
            tv.scrollRangeToVisible(NSRange(location: max(end - 1, 0), length: min(end, 1)))
            return tv.rowRects(tv.selectedRange()).last?.rect ?? .zero
        }

        /// Go to a comment or change, and show its card.
        func go(toReview id: String) {
            if let tv = textView, let mark = tv.reviewMarks.first(where: { $0.id == id }) { go(to: .review(mark), in: tv) }
        }

        /// A card to write a comment in, at the selection, which coauthors' edits carry along meanwhile.
        @MainActor func comment(in tv: LeafTextView) {
            guard parent.reviewing.canComment else {
                parent.reviewing.report?("Couldn’t add a comment.", "Leaf can comment only in a file that is being edited live with Overleaf, and this one isn’t right now.")
                return
            }
            open(at: endOfSelection(in: tv), of: tv, .semitransient) { close in         // an alert leaves it, and what you wrote, there
                AnyView(NewCommentCard { [weak tv, reviewing = parent.reviewing] text in
                    guard let tv, await reviewing.comment(text, on: tv.selectedRange()) else { return false }
                    close()
                    return true
                }.padding(12).frame(width: 320))
            }
        }

        /// The look the cards beside the text were made in; nil: there are none.
        private var cardsLook: String?

        /// Cards beside the text, or none there, in the theme's colours.
        func showReviewCards(in tv: LeafTextView) {
            let look = parent.reviewsBeside ? parent.palette.name : nil
            guard look != cardsLook else { return }
            cardsLook = look
            let palette = parent.palette, reviewing = parent.reviewing
            tv.reviewCards = look == nil ? nil : { [weak tv] id in
                AnyView(ReviewCard(reviewing: reviewing, id: id).modifier(CardBesideText(palette: palette) { tv?.activeReview = id })
                    .environment(\.signals, palette.signals))
            }
        }

        /// The last batch made (see `make`).
        private var made: UUID?

        /// Make `batch`'s edits, last first, as one change to undo; none if the text has changed
        /// under any of them.
        func make(_ batch: TodoEdits, in tv: LeafTextView) {
            // The edit updates the view again before the binding clears: make each batch once.
            guard batch.id != made else { return }
            made = batch.id
            card?.close()
            let text = tv.nsString
            let list = batch.edits.sorted { $0.range.location > $1.range.location }
            guard list.allSatisfy({ e in NSMaxRange(e.range) <= text.length && (e.old.map { text.substring(with: e.range) == $0 } ?? true) })
            else { return NSSound.beep() }
            tv.breakUndoCoalescing()
            tv.window?.undoManager?.beginUndoGrouping()
            for e in list { _ = tv.replace(e.range, with: e.new, actionName: batch.name) }
            tv.window?.undoManager?.endUndoGrouping()
            tv.window?.undoManager?.setActionName(batch.name)
            tv.breakUndoCoalescing()
        }

        /// The Promote to Macro card, under the selection.
        @MainActor func promote(in tv: LeafTextView) {
            guard let root = parent.root, let file = parent.document?.path(inside: root), let names = parent.names else {
                return NSSound.beep()
            }
            let selection = tv.selectedRange()
            let model = MacroPromotion(root: root, main: parent.mainFile?.path(inside: root),
                                       open: Promote.Source(file: file, text: tv.string), selection: selection, names: names.names)
            open(at: endOfSelection(in: tv), of: tv) { close in
                AnyView(PromoteCard(model: model, commit: { [weak tv] in
                    close()
                    guard let tv else { return }
                    tv.breakUndoCoalescing()
                    let placed = model.commit(current: tv.string, undo: tv.window?.undoManager) { edits in
                        edits.allSatisfy { tv.replace($0.0, with: $0.1, actionName: "Promote to Macro") }
                    }
                    if let placed { tv.setSelectedRange(placed) } else { NSSound.beep() }
                }, close: close))
            }
        }

        /// The mark's line as it is now, the lines around it, and a way to replace it (one undo step).
        private func line(of mark: IssueMark, in tv: LeafTextView) -> IssueLine? {
            guard mark.range.location <= tv.nsString.length else { return nil }
            let index = tv.lines(), number = index.line(at: mark.range.location)
            let first = max(1, number - IssueLine.reach), last = min(index.count, number + IssueLine.reach)
            let lines = (first...last).compactMap { n in index.range(ofLine: n).map { tv.nsString.substring(with: $0) } }
            return IssueLine(number: number, lines: lines, first: first) { [weak tv] fix in
                // The lines, if they still read as they did.
                let old = (fix.number - first)..<(fix.number - first + fix.count)
                guard let tv, lines.indices.contains(old.lowerBound), old.upperBound <= lines.count,
                      let start = tv.lines().range(ofLine: fix.number), let end = tv.lines().range(ofLine: fix.number + fix.count - 1),
                      case let range = NSUnionRange(start, end), tv.nsString.substring(with: range) == lines[old].joined(separator: "\n"),
                      tv.replace(range, with: fix.line, actionName: "Apply Fix") else { return NSSound.beep() }
                tv.issueMarks.removeAll { $0.issue.id == mark.issue.id }
                tv.setSelectedRange(NSRange(location: range.location + (fix.line as NSString).length, length: 0))
            }
        }

        func select(line: Int, in tv: LeafTextView) {
            let index = tv.lines()
            let start = index.starts[min(max(line, 1), index.count) - 1]
            let range = tv.nsString.lineRange(for: NSRange(location: start, length: 0))
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(range)
            tv.centre(range)
            tv.showFindIndicator(for: range)
        }
    }
}

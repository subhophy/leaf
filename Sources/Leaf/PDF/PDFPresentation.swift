import PDFKit

/// View ▸ Present PDF: the PDF full screen, one page at a time fitted to the screen, on black,
/// as in Preview's slideshow. → ↓ Space and Page Down go forward, ← ↑ ⇧Space and Page Up go back,
/// Home and End go to the first and last page, a click goes forward, and Esc ends it. The window
/// that was in front gets the keyboard back.
final class PDFPresentation: PDFView {
    /// One presentation at a time.
    private static var shown: PDFPresentation?
    private weak var previous: NSWindow?
    private var onEnd: ((Int) -> Void)?

    /// Present `document` from `pageIndex` on `screen`. `onEnd` gets the page it ended on.
    static func start(_ document: PDFDocument, at pageIndex: Int, on screen: NSScreen?,
                      onEnd: @escaping (Int) -> Void) {
        guard shown == nil, let screen = screen ?? NSScreen.main else { return }
        let v = PDFPresentation(frame: screen.frame)
        v.document = document
        v.displayMode = .singlePage
        v.displaysPageBreaks = false
        v.autoScales = true
        v.backgroundColor = .black
        if let page = document.page(at: pageIndex) { v.go(to: page) }
        v.previous = NSApp.keyWindow
        v.onEnd = onEnd
        shown = v
        v.enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false])
        v.window?.makeFirstResponder(v)
        NSCursor.setHiddenUntilMouseMoves(true)
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .rightArrow?, .downArrow?, .pageDown?: goToNextPage(nil)
        case .leftArrow?, .upArrow?, .pageUp?: goToPreviousPage(nil)
        case .home?: goToFirstPage(nil)
        case .end?: goToLastPage(nil)
        default:
            if e.keyCode == 53 { end() }                                     // Esc
            else if e.charactersIgnoringModifiers == " " {
                if e.modifierFlags.contains(.shift) { goToPreviousPage(nil) } else { goToNextPage(nil) }
            } else { super.keyDown(with: e) }
        }
    }

    override func mouseDown(with e: NSEvent) { goToNextPage(nil) }

    private func end() {
        let page = currentPage.flatMap { document?.index(for: $0) } ?? 0
        exitFullScreenMode(options: nil)
        previous?.makeKeyAndOrderFront(nil)
        onEnd?(page)
        Self.shown = nil
    }
}

import AppKit

/// PROBE ONLY (scratch branch, never for main): `-LeafResidueProbe <dir>`.
/// Scrolls the editor to fractional offsets, selects text and clears the selection, then compares
/// a screen capture of the window with one taken after a full redraw. Any difference is something
/// the partial redraw left behind. Captures come from scripts/residue-capture.sh, which watches
/// <dir> for cap-N.req files (the window number) and answers each with cap-N.png and cap-N.done.
@MainActor
final class ResidueProbe {
    static var running: ResidueProbe?
    static func startIfRequested() {
        guard let dir = UserDefaults.standard.string(forKey: "LeafResidueProbe") else { return }
        let p = ResidueProbe(dir: URL(fileURLWithPath: dir))
        running = p
        Task { await p.run() }
    }

    private let dir: URL
    private var n = 0
    private init(dir: URL) { self.dir = dir }

    private func pause(_ s: Double) async { try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }

    private func textView() -> LeafTextView? {
        func find(_ v: NSView?) -> LeafTextView? {
            guard let v else { return nil }
            if let t = v as? LeafTextView, !t.string.isEmpty { return t }
            for s in v.subviews { if let t = find(s) { return t } }
            return nil
        }
        for w in NSApp.windows where w.isVisible { if let t = find(w.contentView) { return t } }
        return nil
    }

    private func capture(_ window: NSWindow) async -> NSBitmapImageRep? {
        n += 1
        let base = dir.appendingPathComponent("cap-\(n)")
        try? "\(window.windowNumber)".write(to: base.appendingPathExtension("req"), atomically: true, encoding: .utf8)
        let done = base.appendingPathExtension("done")
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: done.path) { await pause(0.05) }
        guard let data = try? Data(contentsOf: base.appendingPathExtension("png")) else { return nil }
        return NSBitmapImageRep(data: data)
    }

    /// Rows (image pixels from the top) where more than 40 pixels differ, with their counts,
    /// inside `area` (window points, AppKit's bottom-left origin).
    private func diff(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, area: NSRect, window: NSWindow) -> [String: Any] {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh,
              let pa = a.bitmapData, let pb = b.bitmapData else { return ["error": "size"] }
        let scale = CGFloat(a.pixelsWide) / window.frame.width
        let spp = a.bitsPerPixel / 8, bpr = a.bytesPerRow
        let x0 = Int(area.minX * scale), x1 = min(a.pixelsWide, Int(area.maxX * scale))
        let y0 = max(0, Int((window.frame.height - area.maxY) * scale)), y1 = min(a.pixelsHigh, Int((window.frame.height - area.minY) * scale))
        var rows: [[Int]] = [], total = 0
        for y in y0..<y1 {
            var count = 0, sample: [Int] = []
            for x in x0..<x1 {
                let i = y * bpr + x * spp
                var d = 0
                for k in 0..<min(spp, 3) { d = max(d, abs(Int(pa[i + k]) - Int(pb[i + k]))) }
                if d > 6 { count += 1; if sample.isEmpty { sample = (0..<min(spp, 3)).flatMap { [Int(pa[i + $0]), Int(pb[i + $0])] } } }
            }
            total += count
            if count > 40 { rows.append([y, count] + sample) }
        }
        return ["changed_pixels": total, "line_rows": rows, "scale": scale]
    }

    private func run() async {
        var tv: LeafTextView?
        for _ in 0..<600 where tv == nil { tv = textView(); if tv == nil { await pause(0.05) } }
        guard let tv, let window = tv.window, let sv = tv.enclosingScrollView else { return finish(["error": "no editor"]) }
        await pause(3)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        let clip = sv.contentView
        var trials: [[String: Any]] = []
        let area = { () -> NSRect in
            var r = sv.convert(sv.bounds, to: nil)
            r.size.height -= sv.contentInsets.top + 4                // below the title bar
            return r.insetBy(dx: 2, dy: 2)
        }
        /// After `action`: the screen as AppKit's partial redraws left it, against a full redraw.
        func check(_ name: String, _ action: () async -> Void) async -> Bool {
            LeafTextView.drawLog = []; LeafTextView.invalidLog = []
            await action()
            await pause(0.6)
            let drawn = LeafTextView.drawLog ?? [], invalid = LeafTextView.invalidLog ?? []
            LeafTextView.drawLog = nil; LeafTextView.invalidLog = nil
            guard let a = await capture(window) else { return false }
            tv.needsDisplay = true
            tv.displayIfNeeded()
            await pause(0.6)
            guard let b = await capture(window) else { return false }
            var t = diff(a, b, area: area(), window: window)
            t["action"] = name; t["clip_y"] = clip.bounds.minY; t["capture"] = n - 1
            t["invalidated"] = invalid.prefix(8).map { "\($0.minY)-\($0.maxY)" }
            t["drawn"] = drawn.prefix(8).map { "\($0.minY)-\($0.maxY)" }
            trials.append(t)
            return true
        }
        /// A real mouse gesture through the window's event queue: press at `from`, drag through
        /// `path` (text-view points), release; `clicks` for double clicks.
        func mouse(_ from: NSPoint, _ path: [NSPoint], clicks: Int = 1) async {
            func post(_ type: NSEvent.EventType, _ p: NSPoint) {
                let w = tv.convert(p, to: nil)
                if let e = NSEvent.mouseEvent(with: type, location: w, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                              pressure: type == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            }
            // All queued before the press: the text view tracks the drag in its own event loop.
            post(.leftMouseDown, from)
            for p in path { post(.leftMouseDragged, p) }
            post(.leftMouseUp, path.last ?? from)
            await pause(0.4)
        }
        func key(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods.union([.numericPad, .function]),
                                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                            isARepeat: false, keyCode: code) { NSApp.sendEvent(e) }
            }
            await pause(0.05)
        }
        let down = (UInt16(125), String(UnicodeScalar(0xF701)!)), right = (UInt16(124), String(UnicodeScalar(0xF703)!))
        func fail() { finish(["error": "capture", "trials": trials]) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        /// What the highlighter does as a big file opens: attribute-only edits that add or remove
        /// the space after a blank line or above a heading (and its rule), moving the rows below.
        guard let storage = tv.textStorage, let font = tv.font else { return fail() }
        let base = tv.defaultParagraphStyle ?? .default
        func style(before: CGFloat = 0, after: CGFloat = 0) -> NSParagraphStyle {
            let p = base.mutableCopy() as! NSMutableParagraphStyle
            p.paragraphSpacingBefore = before; p.paragraphSpacing = after
            return p
        }
        func attr(_ r: NSRange, _ attrs: [NSAttributedString.Key: Any], remove: [NSAttributedString.Key] = []) {
            storage.beginEditing()
            remove.forEach { storage.removeAttribute($0, range: r) }
            storage.addAttributes(attrs, range: r)
            storage.endEditing()
        }
        for top in [-sv.contentInsets.top, 400.5, 1200, 2000.25, 3100] as [CGFloat] {
            clip.setBoundsOrigin(NSPoint(x: 0, y: top))
            sv.reflectScrolledClipView(clip)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            tv.needsDisplay = true
            await pause(0.5)
            let ns = tv.string as NSString
            let first = tv.characterIndexForInsertion(at: NSPoint(x: 0, y: clip.bounds.minY + sv.contentInsets.top + 10))
            let last = tv.characterIndexForInsertion(at: NSPoint(x: 0, y: clip.bounds.maxY - 60))
            var lines: [NSRange] = [], i = first
            while i < last { let l = ns.lineRange(for: NSRange(location: i, length: 0)); lines.append(l); i = NSMaxRange(l) }
            guard lines.count > 6 else { continue }
            for l in [lines[2], lines[lines.count / 2]] {
                let blank = ns.substring(with: l).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let was = storage.attribute(.paragraphStyle, at: l.location, effectiveRange: nil) as? NSParagraphStyle ?? base
                let hadRule = storage.attribute(.leafSection, at: l.location, effectiveRange: nil) != nil
                if blank {
                    guard await check("space_after_on", { attr(l, [.paragraphStyle: style(after: 0.4 * font.pointSize)]) }) else { return fail() }
                    guard await check("space_after_off", { attr(l, [.paragraphStyle: base]) }) else { return fail() }
                }
                guard await check("heading_on", { attr(l, [.paragraphStyle: style(before: font.pointSize), .leafSection: true]) }) else { return fail() }
                guard await check("heading_off", { attr(l, [.paragraphStyle: base], remove: [.leafSection]) }) else { return fail() }
                // and back to how it was
                attr(l, [.paragraphStyle: was], remove: hadRule ? [] : [.leafSection])
                if hadRule { attr(l, [.leafSection: true]) }
                tv.needsDisplay = true
                await pause(0.3)
            }
        }
        finish(["trials": trials.filter { ($0["changed_pixels"] as? Int ?? 0) > 0 } + [["total_trials": trials.count]], "translucent": !tv.drawsBackground, "scale": window.backingScaleFactor])
    }

    private func finish(_ result: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("result.json"))
        }
        try? "".write(to: dir.appendingPathComponent("finished"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}

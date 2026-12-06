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
        let split = sequence(first: tv as NSView, next: \.superview).first { $0 is NSSplitView } as? NSSplitView
        /// A real divider drag: press on the divider, move by `dx` in ten steps, release.
        func dragDivider(_ dx: CGFloat) async {
            guard let split, let first = split.arrangedSubviews.first else { return }
            var p = split.convert(NSPoint(x: first.frame.maxX + split.dividerThickness / 2, y: split.bounds.midY), to: nil)
            func post(_ type: NSEvent.EventType) {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                              pressure: type == .leftMouseUp ? 0 : 1) { NSApp.postEvent(e, atStart: false) }
            }
            post(.leftMouseDown)
            for _ in 0..<10 { p.x += dx / 10; post(.leftMouseDragged) }
            post(.leftMouseUp)
            await pause(0.5)
        }
        var seed: UInt64 = 12345
        func rand(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        let height = tv.frame.height
        let rounds = UserDefaults.standard.integer(forKey: "LeafProbeRounds") > 0 ? UserDefaults.standard.integer(forKey: "LeafProbeRounds") : 60
        for i in 0..<rounds {
            if i % 6 == 0 {
                let top = CGFloat(rand(Int(max(1, height - 2000)))) + [0, 0.5, 0.25, 0.75][rand(4)]
                clip.setBoundsOrigin(NSPoint(x: 0, y: top))
                sv.reflectScrolledClipView(clip)
                tv.needsDisplay = true
                await pause(0.4)
            }
            let y0 = clip.bounds.minY + sv.contentInsets.top
            let x0 = tv.textContainerOrigin.x
            let w = max(200, tv.textContainer?.size.width ?? 400)
            let y = y0 + 20 + CGFloat(rand(18)) * 27.5 + CGFloat(rand(20))
            let x = x0 + CGFloat(rand(Int(w - 40)))
            let ok: Bool
            switch rand(9) {
            case 0, 1:
                let n = 2 + rand(6)
                ok = await check("drag", { await mouse(NSPoint(x: x, y: y), (1...n).map { NSPoint(x: x0 + CGFloat(rand(Int(w))), y: y + CGFloat($0) * 23) }) })
            case 2: ok = await check("double_click", { await mouse(NSPoint(x: x, y: y), [], clicks: 2) })
            case 3: ok = await check("triple_click", { await mouse(NSPoint(x: x, y: y), [], clicks: 3) })
            case 4:
                ok = await check("shift_arrows", {
                    await mouse(NSPoint(x: x, y: y), [])
                    for _ in 0..<(1 + rand(5)) { await key(down.0, down.1, .shift) }
                })
            case 5: ok = await check("select_all", { tv.selectAll(nil) })
            case 6: ok = await check("click", { await mouse(NSPoint(x: x, y: y), []) })
            case 7: ok = await check("divider", { await dragDivider(CGFloat(rand(160)) - 80) })
            default:
                ok = await check("resize", {
                    var f = window.frame
                    f.size.width += [-37.5, 37.5, -20.5, 20.5][rand(4)]
                    window.setFrame(f, display: true)
                    await pause(0.3)
                })
            }
            if !ok { return fail() }
            if rand(3) == 0 { guard await check("click_away", { await mouse(NSPoint(x: x0 + 100, y: y0 + 200), []) }) else { return fail() } }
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

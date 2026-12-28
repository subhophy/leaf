import AppKit
import Darwin
import IOKit
import PDFKit
import QuartzCore
import SwiftUI

/// `open Leaf.app --args -LeafOpenProject <copy> -LeafTypesetOnOpen YES -LeafBench <out.json>`
///
/// A scripted performance run on the open project. It types into the open file, so point it at
/// a throw-away copy. It measures launch time, idle CPU and memory, frame pacing while each pane
/// scrolls, and the cost of each keystroke, writes the numbers as JSON and quits. It finds the
/// editor and PDF views by walking the window, so it needs no hooks in the views themselves.
@MainActor
final class Bench: NSObject {
    private static var running: Bench?

    static func startIfRequested() {
        guard let out = UserDefaults.standard.string(forKey: "LeafBench") else { return }
        let b = Bench(out: URL(fileURLWithPath: (out as NSString).expandingTildeInPath))
        running = b
        Task { await b.run() }
    }

    private let out: URL
    private var results: [String: Any] = [:]
    private init(out: URL) { self.out = out }

    // MARK: Run

    private func run() async {
        // Launch: from process start until the window shows the editor with its file.
        guard let tv = await poll(timeout: 30, { self.textView() }) else { return finish("no editor") }
        results["launch_to_editor_ms"] = Self.processAge() * 1000
        if let name = UserDefaults.standard.string(forKey: "LeafShare") { return await share(tv, as: name) }
        if let paths = UserDefaults.standard.string(forKey: "LeafDelete") { return await delete(paths.split(separator: ",").map(String.init)) }
        if UserDefaults.standard.bool(forKey: "LeafCleanup") { return await cleanUp() }
        if UserDefaults.standard.bool(forKey: "LeafReferences") { return await references() }
        if let run = UserDefaults.standard.string(forKey: "LeafPlaces") { return await places(leaving: run == "leave") }
        results["contrast"] = Self.contrastTable()
        let t0 = CACurrentMediaTime()
        guard let pdf = await poll(timeout: Self.typesetTimeout, { self.pdfView().flatMap { $0.document == nil ? nil : $0 } })
        else { return finish("no PDF (typesetting failed?)") }
        results["editor_to_pdf_s"] = CACurrentMediaTime() - t0
        try? await Task.sleep(for: .seconds(4))                  // let the first typeset settle
        let window = tv.window!
        Self.saveRestorePoint()
        let soak = UserDefaults.standard.double(forKey: "LeafSoak")
        if soak > 0 { return await self.soak(tv, seconds: soak) }
        if UserDefaults.standard.bool(forKey: "LeafWrapProbe") {
            results["wrap"] = await phase("wrap") { await self.wrap(tv, in: window) }
            return finish(nil)
        }

        results["idle"] = await phase("idle") { await self.idle(seconds: 10) }
        results["memory_mb_after_launch"] = Self.footprintMB()
        results["top_edges"] = await phase("top_edges") { await self.topEdges(tv, pdf) }

        // Scroll each pane, bouncing between its ends: at a steady reading pace (15 pt a frame) and
        // as fast as a fling (90 pt); and the same as a trackpad does it: scroll-wheel events to
        // the view, so they take AppKit's own path from there (responsive scrolling, PDFKit's
        // tiling) as your scrolls do.
        for (pace, step) in [("", 15), ("_fast", 90)] as [(String, Int)] {
            for (pane, view) in [("editor", tv), ("pdf", pdf)] as [(String, NSView)] {
                let sv = view.enclosingScrollView ?? pdf.documentView?.enclosingScrollView
                results["scroll_\(pane)\(pace)"] = await phase("scroll_\(pane)\(pace)") {
                    await self.scroll(sv, by: CGFloat(step), in: window, seconds: 5)
                }
                results["wheel_\(pane)\(pace)"] = await phase("wheel_\(pane)\(pace)") {
                    await self.wheel(sv ?? view, by: Int32(step), in: window, seconds: 5)
                }
            }
        }
        results["divider"] = await phase("divider") { await self.dragDivider(tv, in: window) }
        results["motion"] = await phase("motion") { await self.motion(tv, in: window) }
        results["views"] = await phase("views") { await self.views(tv, in: window) }
        results["arrows"] = await phase("arrows") { await self.arrows(tv, in: window) }
        results["typing"] = await phase("typing") { await self.type(into: tv, keystrokes: 300) }
        results["interactions"] = await phase("interactions") { await self.interactions(tv, in: window) }
        results["find"] = await phase("find") { await self.find(tv, in: window) }
        results["stability"] = await phase("stability") { await self.stability(tv) }
        results["idle_after"] = await phase("idle_after") { await self.idle(seconds: 5) }
        results["memory_mb_end"] = Self.footprintMB()
        if let dir = UserDefaults.standard.string(forKey: "LeafExtraProjects") {
            results["windows"] = await phase("windows") {
                await self.windows(tv, pdf, extras: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath))
            }
        }
        results["phases_unix_s"] = phases
        finish(nil)
    }

    /// Wall-clock start and end of each phase, so outside samplers (WindowServer CPU, GPU) can be
    /// lined up with them.
    private var phases: [String: [Double]] = [:]
    /// `-LeafBenchPhases typing,scroll_editor` runs only the phases named (all when absent).
    private let only = UserDefaults.standard.string(forKey: "LeafBenchPhases").map { Set($0.split(separator: ",").map(String.init)) }
    private let moves = UserDefaults.standard.string(forKey: "LeafBenchMoves").map { $0.split(separator: ",").map(String.init) }
    private func phase<T>(_ name: String, _ body: () async -> T) async -> T? {
        if let only, !only.contains(name) { return nil }
        let t0 = Date().timeIntervalSince1970
        let r = await body()
        phases[name] = [t0, Date().timeIntervalSince1970]
        return r
    }

    private func finish(_ error: String?) {
        Self.restoreSettings()
        if let error { results["error"] = error }
        results["display_hz"] = NSScreen.main?.maximumFramesPerSecond
        results["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        if let d = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out)
        }
        NSApp.terminate(nil)
    }

    // MARK: Your settings

    /// The settings a run changes as it zooms and switches themes and backgrounds.
    private static let touched = [EditorDefaults.theme, EditorDefaults.background, EditorDefaults.fontSize,
                                  EditorDefaults.layout, "sidebarShown", FocusMode.key,    // the wrap probe and `motion` switch them
                                  "NSSplitView Subview Frames LeafEditorPDFSplit"]          // the divider and motion phases move it
    private static var restorePoint: URL {
        // Named for the app, so a run cut short is put right by the same app only.
        FileManager.default.temporaryDirectory.appendingPathComponent("leaf-bench-restore-\(Bundle.main.bundleIdentifier ?? "leaf").plist")
    }

    /// Note the saved values of `touched` before the run changes any, in a file, so they come
    /// back even if the run is cut short: `restoreSettings` runs at the end and on every launch.
    private static func saveRestorePoint() {
        guard !FileManager.default.fileExists(atPath: restorePoint.path),     // keep the first, true one
              let id = Bundle.main.bundleIdentifier else { return }
        let saved = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
        var point: [String: Any] = ["absent": touched.filter { saved[$0] == nil }]
        for k in touched { if let v = saved[k] { point[k] = v } }
        if let d = try? PropertyListSerialization.data(fromPropertyList: point, format: .binary, options: 0) {
            try? d.write(to: restorePoint, options: .atomic)
        }
    }

    /// Put back the settings a run (this one or an interrupted earlier one) changed.
    static func restoreSettings() {
        guard let id = Bundle.main.bundleIdentifier, let d = try? Data(contentsOf: restorePoint),
              let point = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any]
        else { return }
        var domain = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
        for k in touched { domain[k] = point[k] }                 // nil for the absent ones: removed
        UserDefaults.standard.setPersistentDomain(domain, forName: id)
        try? FileManager.default.removeItem(at: restorePoint)
    }

    // MARK: Phases

    /// Where the top edges rest. The editor's first line should settle just below the title bar,
    /// and the PDF's first page just below the window's top edge (gap ≥ 0, in points) when scrolled right up, and stay there
    /// after a new typeset. A typeset while reading further down should leave the view in place
    /// (drift 0).
    private func topEdges(_ tv: NSTextView, _ pdf: PDFView) async -> [String: Any] {
        guard let w = pdf.window, let psv = pdf.documentView?.enclosingScrollView,
              let esv = tv.enclosingScrollView, let store = ProjectStore.current else { return ["error": "no views"] }
        var r: [String: Any] = [:]
        let barBottom = w.contentLayoutRect.maxY                       // window coordinates, y up
        r["bar_pt"] = w.frame.height - w.contentLayoutRect.height
        r["pdf_inset_pt"] = psv.contentInsets.top
        r["editor_inset_pt"] = esv.contentInsets.top
        r["pdf_flipped"] = psv.contentView.isFlipped
        r["pdf_magnification"] = psv.magnification
        func pageTopGap() -> Double {
            guard let page = pdf.document?.page(at: 0) else { return -999 }
            let box = page.bounds(for: pdf.displayBox)
            // The PDF side has no title bar: its pages settle just below the window's top edge.
            let windowTop = w.contentView.map { $0.convert($0.bounds, to: nil).maxY } ?? barBottom
            return Double(windowTop - pdf.convert(pdf.convert(NSPoint(x: box.midX, y: box.maxY), from: page), to: nil).y)
        }
        func lineTopGap() -> Double {
            Double(barBottom - tv.convert(NSPoint(x: 0, y: tv.textContainerOrigin.y), to: nil).y)
        }
        func settle(_ sv: NSScrollView, top: Bool) {                   // as the elastic edge leaves it
            let clip = sv.contentView
            var b = clip.bounds
            b.origin.y = (clip.isFlipped == top) ? -1e7 : 1e7
            if !top { b.origin.y = (clip.documentView?.frame.height ?? 0) / 2 }
            clip.scroll(to: clip.constrainBoundsRect(b).origin)
            sv.reflectScrolledClipView(clip)
        }
        func typeset() async {
            let rev = store.pdfRevision
            store.compile()
            _ = await poll(timeout: Self.typesetTimeout) { store.pdfRevision != rev ? true : nil }
            try? await Task.sleep(for: .seconds(1.5))
        }
        r["pdf_gap_at_load"] = pageTopGap()
        r["editor_gap_at_load"] = lineTopGap()
        settle(psv, top: false); settle(esv, top: false)
        try? await Task.sleep(for: .milliseconds(300))
        settle(psv, top: true); settle(esv, top: true)
        try? await Task.sleep(for: .milliseconds(300))
        r["pdf_gap_at_top"] = pageTopGap()
        r["editor_gap_at_top"] = lineTopGap()
        await typeset()
        r["pdf_gap_after_typeset_at_top"] = pageTopGap()

        // Reading further down: the point just below the bar should stay put through a typeset.
        settle(psv, top: false)
        try? await Task.sleep(for: .milliseconds(300))
        let inset = psv.contentInsets.top
        let spot = NSPoint(x: pdf.bounds.midX, y: pdf.isFlipped ? pdf.bounds.minY + inset + 20 : pdf.bounds.maxY - inset - 20)
        if let page = pdf.page(for: spot, nearest: true), let doc = pdf.document {
            let index = doc.index(for: page), p = pdf.convert(spot, to: page)
            await typeset()
            if let page2 = pdf.document?.page(at: index) {
                r["pdf_drift_after_typeset_pt"] = Double(pdf.convert(p, from: page2).y - spot.y)
            }
        }
        settle(psv, top: true); settle(esv, top: true)
        return r
    }

    /// Several windows (`-LeafExtraProjects <folder>`: each subfolder is a project, typeset when
    /// opened). With 1, 3 and 5 windows open: memory, the whole app's CPU while idle, and typing
    /// and scrolling in the front window. Then: opening an open project again only brings its
    /// window forward, typing in one window leaves the others alone, closing a window frees its
    /// project, and the title's menu is found.
    private func windows(_ tv: NSTextView, _ pdf: PDFView, extras dir: URL) async -> [String: Any] {
        guard let a = ProjectStore.current, let aRoot = a.root, let w = tv.window else { return ["error": "no project"] }
        let extras = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.path < $1.path }
        func visibleWindows() -> Int { NSApp.windows.filter { $0.isVisible && $0.accessibilityDocument() != nil }.count }
        // Announced in `<out>.state` ("idle-3", "typing-5", …), so a profiler can be lined up with them.
        func state(_ s: String) { try? s.write(to: out.appendingPathExtension("state"), atomically: true, encoding: .utf8) }
        func measure() async -> [String: Any] {
            w.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(3))
            let n = visibleWindows()
            var m: [String: Any] = ["windows": n, "memory_mb": Self.footprintMB()]
            state("idle-\(n)")
            m["idle"] = await idle(seconds: 8)
            state("typing-\(n)")
            m["typing"] = await type(into: tv, keystrokes: 400, freshParagraph: true)
            state("scrolling-\(n)")
            m["scroll_editor"] = await scroll(tv.enclosingScrollView, in: w, seconds: 4)
            m["scroll_pdf"] = await scroll(pdf.documentView?.enclosingScrollView, in: w, seconds: 4)
            return m
        }
        var r: [String: Any] = [:]
        var stages: [[String: Any]] = [await measure()]
        var opened: [URL] = []
        for target in [3, 5] where extras.count >= target - 1 {
            while opened.count < target - 1 {
                let u = extras[opened.count]
                Projects.open(u, from: a)
                guard let s = await poll(timeout: 30, { Projects.store(for: u).flatMap { $0.selection == nil ? nil : $0 } })
                else { r["error"] = "a window did not open"; r["stages"] = stages; return r }
                let rev = s.pdfRevision
                s.compile()                                                  // each window shows its PDF
                _ = await poll(timeout: 120) { s.pdfRevision != rev ? true : nil }
                opened.append(u)
            }
            stages.append(await measure())
        }
        r["stages"] = stages
        r["seconds_since_launch"] = (Self.processAge() * 10).rounded() / 10
        r["contrast_cache_entries"] = Contrast.cacheCount
        if let m1 = stages.first?["memory_mb"] as? Double, let mn = stages.last?["memory_mb"] as? Double, opened.count > 0 {
            r["memory_mb_per_extra_window"] = (mn - m1) / Double(opened.count)
        }

        if let first = opened.first {
            let before = visibleWindows()
            Projects.open(first, from: a)                  // already open: comes forward, no new window
            Projects.open(aRoot, from: nil)
            try? await Task.sleep(for: .seconds(1.5))
            r["reopen_added_windows"] = visibleWindows() - before
            r["reopen_brought_forward"] = NSApp.orderedWindows.first === w
            r["stores_open"] = Projects.stores.count
            let others = opened.compactMap { Projects.store(for: $0) }.map { "\($0.textRevision)|\($0.text.hashValue)" }
            _ = await type(into: tv, keystrokes: 40)
            try? await Task.sleep(for: .seconds(2.5))
            let after = opened.compactMap { Projects.store(for: $0) }.map { "\($0.textRevision)|\($0.text.hashValue)" }
            r["others_untouched"] = others == after
        }

        if let field = TitleMenu.titleField(in: w), let doc = w.accessibilityDocument().flatMap(URL.init(string:)) {
            let f = field.convert(field.bounds, to: nil)
            r["title_field_found"] = true
            r["title_field_in_title_bar"] = f.minY >= w.contentLayoutRect.maxY - 4
            r["title_menu"] = TitleMenu.menu(for: doc, project: a.root).items.map(\.title)
        } else {
            r["title_field_found"] = false
        }
        r["document_is_open_file"] = w.accessibilityDocument() == a.selection?.absoluteString

        var released = 0
        var closed: [() -> ProjectStore?] = []
        for u in opened {
            weak let s = Projects.store(for: u)
            s?.window?.performClose(nil)
            closed.append { s }
            try? await Task.sleep(for: .seconds(1.5))
            if s == nil { released += 1 }
        }
        state("closed")
        try? await Task.sleep(for: .seconds(10))
        r["closed_windows_released"] = "\(released)/\(opened.count)"
        r["closed_windows_released_after_10s"] = "\(closed.filter { $0() == nil }.count)/\(opened.count)"
        r["closed_windows_kept"] = closed.indices.filter { closed[$0]() != nil }.map { $0 + 1 }   // 1 = first closed
        r["windows_after_close"] = visibleWindows()
        r["stores_after_close"] = Projects.stores.count
        r["memory_mb_after_close"] = Self.footprintMB()
        return r
    }

    /// Contrast of the syntax colours for every scheme, theme and background, over a white,
    /// mid-grey and black desktop: for each, the lowest of the non-text colours and the text's,
    /// e.g. "nord-dark-clear": {"others": [w, g, b], "text": [w, g, b], "lowest": "comment"}.
    private static func contrastTable() -> [String: Any] {
        var table: [String: Any] = [:]
        func r(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        for colors in EditorColors.allCases {
            for (theme, scheme) in [(EditorThemeChoice.light, ColorScheme.light), (.dark, .dark)] {
                for bg in EditorBackground.allCases {
                    let look = Look(theme: theme, colors: colors, background: bg, scheme: scheme,
                                    reduceTransparency: false, increaseContrast: false)
                    let p = look.palette
                    let backs = [1.0, 0.5, 0.0].map { Contrast.backdropLuminance(look.paneColor, alpha: look.paneOpacity, desktop: $0) }
                    func contrasts(_ c: NSColor) -> [Double] { backs.map { Contrast.ratio(Contrast.luminance(c), $0) } }
                    let others: [(String, NSColor)] = [("command", p.command), ("environment", p.environment),
                        ("math", p.math), ("brace", p.brace), ("comment", p.comment)]
                    let worst = others.min { contrasts($0.1)[1] < contrasts($1.1)[1] }!
                    let low = (0..<3).map { i in others.map { contrasts($0.1)[i] }.min()! }
                    // APCA Lc over a mid-grey desktop, and the tuned colours themselves.
                    let s = Contrast.srgb(look.paneColor), a = look.paneOpacity
                    let grey = (r: a * s.r + (1 - a) * 0.5, g: a * s.g + (1 - a) * 0.5, b: a * s.b + (1 - a) * 0.5)
                    func lc(_ c: NSColor) -> Double { abs(Contrast.apca(text: Contrast.srgb(c), background: grey)) }
                    func hex(_ c: NSColor) -> String {
                        let v = Contrast.srgb(c)
                        return String(format: "#%02X%02X%02X", Int((v.r * 255).rounded()), Int((v.g * 255).rounded()), Int((v.b * 255).rounded()))
                    }
                    table["\(colors.rawValue)-\(theme.rawValue)-\(bg.rawValue)"] = [
                        "others": low.map(r), "text": contrasts(p.text).map(r), "lowest": worst.0,
                        "lc_grey": ["text": r(lc(p.text)), "others": r(others.map { lc($0.1) }.min()!)],
                        "hex": (others + [("text", p.text), ("heading", p.heading)]).map { "\($0.0) \(hex($0.1))" }]
                }
            }
        }
        return table
    }

    /// CPU use of this process while nothing happens.
    private func idle(seconds: Double) async -> [String: Double] {
        let c0 = Self.cpuSeconds(), t0 = CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(seconds))
        return ["cpu_percent": 100 * (Self.cpuSeconds() - c0) / (CACurrentMediaTime() - t0)]
    }

    private func scroll(_ sv: NSScrollView?, by pace: CGFloat = 15, in window: NSWindow, seconds: Double) async -> [String: Any] {
        guard let sv, let doc = sv.documentView else { return ["error": "no scroll view"] }
        let clip = sv.contentView
        var step = pace
        return await frames(in: window, seconds: seconds) {
            let maxY = max(0, doc.frame.height - clip.bounds.height)
            var y = clip.bounds.origin.y + step
            if y > maxY || y < 0 { step = -step; y = min(max(y, 0), maxY) }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            sv.reflectScrolledClipView(clip)
        }
    }

    /// Scroll-wheel events of `pace` points, one per frame, over the middle of the visible part of
    /// `view`, turning back at either end of the document.
    private func wheel(_ view: NSView, by pace: Int32, in window: NSWindow, seconds: Double) async -> [String: Any] {
        guard let sv = (view as? NSScrollView) ?? view.enclosingScrollView else { return ["error": "no scroll view"] }
        let mid = window.convertPoint(toScreen: view.convert(NSPoint(x: view.visibleRect.midX, y: view.visibleRect.midY), to: nil))
        let location = CGPoint(x: mid.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mid.y)   // CG: top-left origin
        var delta = -pace, lastY = CGFloat.nan, moved = 0
        var r = await frames(in: window, seconds: seconds) {
            let y = sv.contentView.bounds.minY
            if y == lastY { delta = -delta } else { moved += 1 }   // at an end: go back the other way
            lastY = y
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                   wheel1: delta, wheel2: 0, wheel3: 0) else { return }
            cg.location = location
            // Straight to the view under the pointer: an event made here has no window, and the
            // window took its screen point for a window point, so it never reached the editor.
            if let e = NSEvent(cgEvent: cg) { view.scrollWheel(with: e) }
        }
        r["moved_frames"] = moved                               // frames in which the view did scroll
        return r
    }

    /// Drag the divider between the panes as a pointer does: down on it, 3 pt to the right each
    /// frame for 40 frames, then up; then wait a second. Each frame notes the editor's width, its
    /// scroll offset and the text at its top. Once the pointer stops, nothing may move: the
    /// `after_release` deltas compare the last frame of the drag with every frame after it.
    private func dragDivider(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let split = sequence(first: tv as NSView, next: \.superview).first(where: { $0 is NSSplitView }) as? NSSplitView,
              let sv = tv.enclosingScrollView, let first = split.arrangedSubviews.first else { return ["error": "no split view"] }
        var p = split.convert(NSPoint(x: first.frame.maxX + split.dividerThickness / 2, y: split.bounds.midY), to: nil)
        func post(_ type: NSEvent.EventType) { Self.postMouse(type, at: p, in: window) }
        // Where the line at the top when the drag began is now, against the top of the visible
        // area, from the layout itself (the editor's own `place()` reports what it means to keep).
        let anchor = (tv as? LeafTextView)?.place()?.index ?? 0
        func anchorY() -> Double {
            guard let lm = tv.layoutManager, anchor < (tv.string as NSString).length else { return 0 }
            let line = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: anchor), effectiveRange: nil,
                                           withoutAdditionalLayout: true)
            return line.minY + tv.textContainerOrigin.y - (sv.contentView.bounds.minY + sv.contentInsets.top)
        }
        func state() -> [Double] {
            let place = (tv as? LeafTextView)?.place()
            return [tv.frame.width, sv.contentView.bounds.minY, Double(place?.index ?? -1), Double(place?.offset ?? 0), first.frame.width,
                    anchorY()]
        }
        var during: [[Double]] = [], after: [[Double]] = []
        let before = state()
        post(.leftMouseDown)
        // NSSplitView tracks the drag in its own event loop; a timer in the common modes runs in it.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var tick = 0
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { t in
                MainActor.assumeIsolated {
                    tick += 1
                    if tick <= 40 { p.x += 3; post(.leftMouseDragged); during.append(state()) }
                    else if tick == 41 { during.append(state()); post(.leftMouseUp) }
                    else if tick <= 101 { after.append(state()) }
                    else { t.invalidate(); done.resume() }
                }
            }
            RunLoop.main.add(t, forMode: .common)
        }
        guard let last = during.last else { return ["error": "no frames"] }
        let names = ["editor_width", "scroll_y", "top_char", "top_offset", "pane_width", "anchor_y"]
        var moved: [String: Double] = [:]
        for (i, n) in names.enumerated() { moved[n] = after.map { abs($0[i] - last[i]) }.max() ?? 0 }
        let firstChange = after.firstIndex { a in zip(a, last).contains { abs($0 - $1) > 0.01 } }
        let drift = during.map { abs($0[5] - before[5]) }.max() ?? 0
        return ["after_release": moved, "anchor_drift_during": drift, "anchor_moved": abs((after.last?[5] ?? before[5]) - before[5]), "first_change_frame": firstChange ?? -1, "before": before,
                "pane_width_start_end": [during.first?[4] ?? 0, last[4]], "last_during": last, "after": after.prefix(10).map { $0 }]
    }

    /// Soft wrapping across every change of the editor's width: each layout, the sidebar, the
    /// divider and the window edge. For every frame from the change until it settles it records
    /// the scroll view's width, the text view's, the text container's and the one the container
    /// should have. Once settled it checks the visible rows against a fresh layout of the same
    /// paragraphs at the container's width (`stale_rows` were broken for some other width), and
    /// measures how full the wrapped rows are: `underfilled` rows broke before a word that would
    /// still have fitted, `overflow` rows run past the container.
    private func wrap(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let store = ProjectStore.current, let sv = tv.enclosingScrollView,
              let lm = tv.layoutManager, let tc = tv.textContainer else { return ["error": "no editor"] }
        window.makeFirstResponder(tv)
        let ns = tv.string as NSString
        // Somewhere with prose, so that rows wrap.
        tv.scrollRangeToVisible(NSRange(location: ns.length / 3, length: 0))

        func rows(_ lm: NSLayoutManager, _ glyphs: NSRange) -> [Int] {
            var starts: [Int] = []
            lm.enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, g, _ in
                starts.append(lm.characterIndexForGlyph(at: g.location))
            }
            return starts
        }
        func visibleGlyphs() -> NSRange {
            let r = tv.visibleRect.offsetBy(dx: -tv.textContainerOrigin.x, dy: -tv.textContainerOrigin.y)
            return lm.glyphRange(forBoundingRect: r, in: tc)
        }
        /// Visible rows whose breaks differ from a fresh layout at the container's width.
        func staleRows() -> Int {
            let chars = ns.paragraphRange(for: lm.characterRange(forGlyphRange: visibleGlyphs(), actualGlyphRange: nil))
            guard chars.length > 0, let storage = tv.textStorage else { return 0 }
            let s = TeXTextStorage()                                     // the editor's line breaking
            s.setAttributedString(storage.attributedSubstring(from: chars))
            let flm = NSLayoutManager(), ftc = NSTextContainer(size: NSSize(width: tc.size.width, height: .greatestFiniteMagnitude))
            ftc.lineFragmentPadding = tc.lineFragmentPadding
            flm.addTextContainer(ftc)
            s.addLayoutManager(flm)
            flm.ensureLayout(for: ftc)
            let fresh = Set(rows(flm, NSRange(location: 0, length: flm.numberOfGlyphs)).map { $0 + chars.location })
            let live = rows(lm, lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil))
            return live.filter { !fresh.contains($0) }.count + max(0, fresh.count - live.count)
        }
        func width(_ chars: NSRange) -> CGFloat {
            chars.length == 0 ? 0 : lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: chars, actualCharacterRange: nil), in: tc).width
        }
        /// How well the visible wrapped rows use the width.
        func fill() -> [String: Any] {
            let usable = tc.size.width - 2 * tc.lineFragmentPadding
            var wrapped = 0, underfilled = 0, overflow = 0, fills: [Double] = []
            lm.enumerateLineFragments(forGlyphRange: visibleGlyphs()) { rect, used, _, g, _ in
                if used.maxX > rect.maxX - tc.lineFragmentPadding + 0.5 { overflow += 1 }
                let r = lm.characterRange(forGlyphRange: g, actualGlyphRange: nil)
                let end = NSMaxRange(r)
                guard end < ns.length, ns.character(at: end - 1) != 10 else { return }   // ends its line
                wrapped += 1
                var e = end
                while e > r.location, ns.character(at: e - 1) == 32 { e -= 1 }
                var w = end
                while w < ns.length, ![32, 10].contains(ns.character(at: w)) { w += 1 }
                let content = width(NSRange(location: r.location, length: e - r.location))
                let gap = width(NSRange(location: e, length: min(end - e, 1)))
                if content + gap + width(NSRange(location: end, length: w - end)) <= usable - 0.5 { underfilled += 1 }
                fills.append(Double(content / usable))
            }
            return ["wrapped_rows": wrapped, "underfilled": underfilled, "overflow": overflow,
                    "fill_mean": fills.isEmpty ? 0 : fills.reduce(0, +) / Double(fills.count),
                    "usable_width": usable]
        }
        /// What laying the text out again at this width costs, once settled: all of it, and up to
        /// the top of the view (what a reflow must do before it can keep your place).
        func textLayout() -> [String: Double] {
            let all = NSRange(location: 0, length: ns.length)
            let top = lm.characterIndexForGlyph(at: visibleGlyphs().location)
            func time(_ chars: NSRange) -> Double {
                lm.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
                let t = CACurrentMediaTime()
                lm.ensureLayout(forCharacterRange: chars)
                return (CACurrentMediaTime() - t) * 1000
            }
            let r = ["to_top": time(NSRange(location: 0, length: top + 1)), "all": time(all)]
            tv.needsDisplay = true
            return r
        }
        func sample() -> [Double] {
            [sv.contentView.bounds.width, tv.frame.width, tc.size.width,
             tv.frame.width - 2 * tv.textContainerInset.width]
        }
        /// Every frame for `seconds` after `change`: the frames where something lagged, and when
        /// it last did.
        func watch(seconds: Double = 1.2, change: @escaping (Int) -> Bool) async -> [String: Any] {
            var log: [[Double]] = [], intervals: [Double] = []
            let t0 = CACurrentMediaTime()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let ticker = Ticker()
                var n = 0, last: CFTimeInterval?, changing = true
                ticker.onFrame = { link in
                    if let last { intervals.append((link.timestamp - last) * 1000) }
                    last = link.timestamp
                    if changing { changing = change(n) }
                    n += 1
                    log.append([(CACurrentMediaTime() - t0) * 1000] + sample())
                    if !changing && CACurrentMediaTime() - t0 > seconds { ticker.stop(); done.resume() }
                }
                ticker.start(on: window.contentView!)
            }
            func bad(_ s: [Double]) -> Bool { abs(s[1] - s[2]) > 0.5 || abs(s[3] - s[4]) > 0.5 }
            let lagging = log.filter(bad)
            var r: [String: Any] = ["frames": log.count, "lagging_frames": lagging.count,
                                    "last_lag_ms": lagging.last?[0] ?? 0,
                                    "stale_rows": staleRows(),
                                    "frame_ms_max": intervals.max() ?? 0,
                                    "frame_ms_p95": Self.percentile(intervals, 0.95),
                                    "clip_min_max": [log.map { $0[1] }.min() ?? 0, log.map { $0[1] }.max() ?? 0],
                                    "end": ["clip", "view", "container", "expected"].enumerated()
                                        .reduce(into: [String: Double]()) { $0[$1.element] = log.last?[$1.offset + 1] ?? 0 }]
            r["first_lagging"] = lagging.prefix(6).map { $0.map { ($0 * 10).rounded() / 10 } }
            r["fill"] = fill()
            r["text_layout_ms"] = textLayout()
            return r
        }

        var r: [String: Any] = ["start": await watch(seconds: 0.2) { _ in false }]
        let original = store.look.layout
        for to in [PaneLayout.split, .editor, .split, .pdf, .split, .windows, .split] where to != store.look.layout {
            r["\(store.look.layout.rawValue)->\(to.rawValue)"] = await watch { _ in store.look.layout = to; return false }
            window.makeKeyAndOrderFront(nil)
        }
        for name in ["sidebar_toggle_1", "sidebar_toggle_2"] {
            r[name] = await watch(seconds: 1.5) { _ in
                // View ▸ Hide/Show Sidebar, as you would.
                if let item = Self.menuItem("Hide Sidebar", in: NSApp.mainMenu) ?? Self.menuItem("Show Sidebar", in: NSApp.mainMenu) {
                    item.menu?.performActionForItem(at: item.menu!.index(of: item))
                }
                return false
            }
        }
        // The divider, dragged 4 pt a frame for 40 frames, through NSSplitView's own tracking.
        if let split = sequence(first: tv as NSView, next: \.superview).first(where: { $0 is NSSplitView }) as? NSSplitView,
           let first = split.arrangedSubviews.first {
            var p = split.convert(NSPoint(x: first.frame.maxX + split.dividerThickness / 2, y: split.bounds.midY), to: nil)
            func post(_ type: NSEvent.EventType) { Self.postMouse(type, at: p, in: window) }
            r["divider"] = await watch { n in
                switch n {
                case 0: post(.leftMouseDown); return true
                case 1...40: p.x -= 4; post(.leftMouseDragged); return true
                default: post(.leftMouseUp); return false
                }
            }
        }
        // The window's edge, 6 pt a frame for 30 frames, then back.
        let frame = window.frame
        r["window_edge"] = await watch { n in
            guard n < 60 else { window.setFrame(frame, display: true); return false }
            var f = window.frame
            f.size.width += n < 30 ? -6 : 6
            window.setFrame(f, display: true)
            return true
        }
        store.look.layout = original
        return r
    }

    /// Each of the twelve changes of view once (an Euler circuit through the four views).
    private static let circuit: [PaneLayout] = [.split, .editor, .split, .pdf, .split, .windows, .editor, .pdf, .editor, .windows,
                                                .pdf, .windows, .split]

    /// How smoothly the panes move, three times over: every change of view, the sidebar hidden and
    /// shown, then the divider and the sidebar's edge dragged out and back, 4 pt a frame. Each is
    /// watched frame by frame to its end: `dropped` frames, the longest wait for one, and the main
    /// thread's work per frame (all of it, drawing included: the time its run loop is awake).
    /// And how evenly everything moves (`paths`, points across the window unless said): for each
    /// element that moves, where it starts and ends, how far it went the wrong way (`back`) and
    /// the largest change of its step from one frame to the next (`kink`; the panes' spring makes
    /// that at most 0.12 of the way). What moves together should start together, and at once: `starts_ms`
    /// and `ends_ms` count from the change. `-LeafBenchMoves pdf,split,divider` makes only these moves.
    private func motion(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let store = ProjectStore.current else { return ["error": "no project"] }
        let splits = sequence(first: tv as NSView, next: \.superview).compactMap { $0 as? NSSplitView }
        guard let panes = splits.first, let outer = splits.last, outer !== panes else { return ["error": "no split views"] }
        var r: [String: [[String: Any]]] = [:]
        let pdf: LeafPDFView? = Self.find(in: panes.arrangedSubviews.last) { _ in true }

        /// Where everything that moves is now; `page` is the PDF's page to follow.
        func places(_ page: PDFPage?) -> [String: Double] {
            var at: [String: Double] = [:]
            // As drawn: what glides in the title bar is moved by its layers (`slideContent`), and an animation
            // shows a layer elsewhere than where it is.
            func x(_ v: NSView, _ x: CGFloat) -> Double {
                let slid = sequence(first: v, next: \.superview).reduce(CGFloat(0)) { sum, v in
                    guard let layer = v.layer else { return sum }
                    let animated = layer.animationKeys() == nil ? nil : layer.presentation()
                    return sum + layer.sublayerTransform.m41 + (animated.map { $0.frame.minX - layer.frame.minX } ?? 0)
                }
                return Double(v.convert(NSPoint(x: x, y: 0), to: nil).x + slid)
            }
            /// Down from the window's top: on the title bar that never changes.
            func y(_ v: NSView, _ y: CGFloat) -> Double { Double(window.frame.height - v.convert(NSPoint(x: 0, y: y), to: nil).y) }
            if let side = outer.arrangedSubviews.first, side !== panes { at["sidebar edge"] = side.isHidden ? 0 : x(side, side.bounds.maxX) }
            let shown = panes.arrangedSubviews.map { !$0.isHidden }
            if shown[0] { at["text"] = x(tv, tv.textContainerOrigin.x) }
            if shown == [true, true] { at["divider"] = x(panes.arrangedSubviews[1], 0) }
            if shown[1], let pdf, let page {
                let f = pdf.convert(pdf.convert(page.bounds(for: pdf.displayBox), from: page), to: nil)
                at["page left"] = Double(f.minX); at["page right"] = Double(f.maxX); at["page top (y)"] = Double(f.maxY)
            }
            if let title = TitleMenu.titleField(in: window) { at["title"] = x(title, 0); at["title (y)"] = y(title, title.bounds.midY) }
            let button: TitlebarBacking.MarkView? = Self.find(in: window.contentView?.superview) { _ in true }
            if let button { at["sidebar button"] = x(button, button.bounds.midX); at["sidebar button (y)"] = y(button, button.bounds.midY) }
            let titlebar = window.standardWindowButton(.closeButton)?.superview
            at["bar height (y)"] = titlebar.map { Double($0.bounds.height) }
            for (i, v) in (titlebar?.subviews ?? []).filter({ !($0 is TitlebarLayer) && !$0.isHidden }).enumerated() {
                at["\(Swift.type(of: v)) \(i) (y)"] = y(v, v.bounds.midY)
            }
            for case let bar as TitlebarLayer in titlebar?.subviews ?? [] where !bar.isHidden {
                at["\(bar.placement) opacity (%)"] = Double(bar.layer?.presentation()?.opacity ?? 1) * 100
                // Its controls, counted from its end, by which they stand.
                for (i, cell) in bar.cells.reversed().enumerated() {
                    let name = "\(bar.placement) control -\(i + 1)"
                    at[name] = x(bar, cell.midX)
                    at[name + " (y)"] = y(bar, bar.isFlipped ? cell.midY : bar.bounds.height - cell.midY)
                }
            }
            return at
        }
        func path(_ name: String, _ track: [(ms: Double, x: Double)]) -> [String: Any]? {
            let all = track.map(\.x)
            guard let a = all.first, let b = all.last, let lo = all.min(), let hi = all.max(), hi - lo > (name.hasSuffix("(y)") ? 0.1 : 1) else { return nil }
            let steps = zip(all.dropFirst(), all).map(-), way = b >= a ? 1.0 : -1.0
            let kinks = zip(steps.dropFirst(), steps).map { abs($0 - $1) }
            func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }
            return ["from": round(a), "to": round(b), "back": round(steps.reduce(0) { $0 + max(0, -$1 * way) }),
                    "kink": round(kinks.max() ?? 0),
                    "starts_ms": round(track.first { abs($0.x - a) > 0.5 }?.ms ?? 0),
                    "ends_ms": round(track.last { abs($0.x - b) > 0.5 }?.ms ?? 0), "track": all.prefix(45).map(round)]
        }

        func watch(_ name: String, seconds: Double = 0.8, step: @escaping (Int) -> Bool) async {
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(600))                   // from a still window
            var tracks: [String: [(ms: Double, x: Double)]] = [:], n = 0, moving = true
            let page = pdf?.currentPage
            var m = await frames(in: window) { elapsed in
                for (k, x) in places(page) { tracks[k, default: []].append((elapsed * 1000, x)) }
                if moving { moving = step(n); n += 1; return true }
                return elapsed < seconds
            }
            m["paths"] = Dictionary(uniqueKeysWithValues: tracks.compactMap { name, track in path(name, track).map { (name, $0) } })
            m["widths"] = (outer.arrangedSubviews + panes.arrangedSubviews).map { $0.isHidden ? 0 : $0.frame.width.rounded() }
            r[name, default: []].append(m)
        }
        /// The first divider of `split`, dragged 4 pt a frame for `count` frames and back.
        func drag(_ name: String, _ split: NSSplitView, by step: CGFloat = 4, count: Int = 30) async {
            guard let first = split.arrangedSubviews.first else { return }
            var p = split.convert(NSPoint(x: first.frame.maxX + split.dividerThickness / 2, y: split.bounds.midY), to: nil)
            await watch(name) { n in
                if n == 0 { Self.postMouse(.leftMouseDown, at: p, in: window); return true }
                guard n <= 2 * count else { Self.postMouse(.leftMouseUp, at: p, in: window); return false }
                p.x += n <= count ? step : -step
                Self.postMouse(.leftMouseDragged, at: p, in: window)
                return true
            }
        }

        let original = store.look.layout
        store.look.layout = .split
        let all = Self.circuit.map(\.rawValue) + ["sidebar", "focus", "divider", "divider fast", "sidebar edge"]
        for move in Array(repeating: moves ?? all, count: 3).joined() {
            switch move {
            case "sidebar":
                for name in ["sidebar goes", "sidebar comes"] {
                    await watch(name) { n in                         // a click on its button
                        guard let button: TitlebarBacking.MarkView = Self.find(in: window.contentView?.superview, where: { _ in true })
                        else { return false }
                        let p = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                        Self.postMouse(n == 0 ? .leftMouseDown : .leftMouseUp, at: p, in: window)
                        return n == 0
                    }
                }
            case "focus":
                for on in [true, false] {
                    await watch("\(store.look.layout.rawValue) focus \(on ? "on" : "off")") { _ in
                        UserDefaults.standard.set(on, forKey: FocusMode.key)
                        return false
                    }
                }
            case "divider": await drag(move, panes)
            case "divider fast": await drag(move, panes, by: 25, count: 8)      // as a hand does: 1500 pt/s
            case "sidebar edge": await drag(move, outer)
            default:
                guard let l = PaneLayout(rawValue: move), l != store.look.layout else { continue }
                await watch("\(store.look.layout.rawValue)->\(move)") { _ in store.look.layout = l; return false }
            }
        }
        store.look.layout = original
        return r
    }

    /// A pointer event at `p` in `window`, queued as the window server queues them.
    private static func postMouse(_ type: NSEvent.EventType, at p: NSPoint, in window: NSWindow) {
        guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                         pressure: type == .leftMouseUp ? 0 : 1) else { return }
        NSApp.postEvent(e, atStart: false)
    }

    /// Every change of view, from each view to each other one, with the sidebar shown and then
    /// hidden, starting from the middle of the file with the caret in view, then once more with
    /// the caret out of view. Each frame for 1.2 s it notes where the line the editor keeps (the
    /// caret's, else the top one) now sits in the window (from the layout as it
    /// stands, without laying out more). Text that keeps its place stays put: `moved_max` is the
    /// largest distance from where it began, `end` where it ends, `late` how far it still moved
    /// after the panes stopped. Changes to PDF Only are skipped (no editor shows).
    private func views(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let store = ProjectStore.current, let leaf = tv as? LeafTextView, let sv = tv.enclosingScrollView,
              let lm = tv.layoutManager else { return ["error": "no editor"] }
        let ns = tv.string as NSString
        let original = store.look.layout
        // Somewhere in the middle, part way into a line.
        let mid = ns.lineRange(for: NSRange(location: ns.length / 2, length: 0)).location
        tv.scrollRangeToVisible(NSRange(location: mid, length: 0))
        try? await Task.sleep(for: .milliseconds(300))
        sv.contentView.scroll(to: NSPoint(x: 0, y: sv.contentView.bounds.minY + 9))
        sv.reflectScrolledClipView(sv.contentView)
        try? await Task.sleep(for: .milliseconds(300))

        /// The top of the line holding character `i`, in the window (points from the window's bottom).
        func windowY(_ i: Int) -> Double {
            let g = lm.glyphIndexForCharacter(at: min(i, ns.length - 1))
            let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil, withoutAdditionalLayout: true)
            return tv.convert(NSPoint(x: 0, y: line.minY + tv.textContainerOrigin.y), to: nil).y
        }
        var r: [String: Any] = [:]
        /// Where the text was when the editor last showed (for a change back from PDF Only).
        var shownAt: (anchor: Int, y: Double)?
        func change(to layout: PaneLayout, label: String) async {
            let from = store.look.layout
            guard from != layout else { return }
            try? await Task.sleep(for: .milliseconds(500))                    // from a still window
            if from != .pdf || shownAt == nil {
                let anchor = leaf.place()?.index ?? 0
                shownAt = (anchor, windowY(anchor))
            }
            let (anchor, y0) = shownAt!
            // For a screen recording: when, and where the editor's readable area is on screen
            // (points, from the top left of the main screen).
            let started = Date().timeIntervalSince1970
            let area = window.convertToScreen(sv.convert(sv.contentView.frame, to: nil))
            let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
            let rect = [area.minX, screenTop - area.maxY + sv.contentInsets.top, area.width, area.height - sv.contentInsets.top]
            var log: [[Double]] = []
            let t0 = CACurrentMediaTime()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let ticker = Ticker()
                ticker.onFrame = { _ in
                    let t = CACurrentMediaTime() - t0
                    log.append([t * 1000, windowY(anchor) - y0, tv.frame.width])
                    if t > 1.2 { ticker.stop(); done.resume() }
                }
                store.look.layout = layout
                ticker.start(on: window.contentView!)
            }
            window.makeKeyAndOrderFront(nil)
            guard layout != .pdf else { return }
            // The panes stop once the editor's width stops changing.
            let still = (log.lastIndex { abs($0[2] - (log.last?[2] ?? 0)) > 0.5 } ?? -1) + 1
            func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }
            let moves = log.map { $0[1] }
            r["\(label)\(from.rawValue)->\(layout.rawValue)"] = [
                "moved_max": round(moves.map(abs).max() ?? 0),
                "end": round(moves.last ?? 0),
                "late": round(moves[min(still, moves.count - 1)...].map { abs($0 - (moves.last ?? 0)) }.max() ?? 0),
                "frames": log.count, "unix_s": started, "editor_on_screen": rect,
                "track": log.filter { abs($0[1]) > 0.5 }.prefix(8).map { $0.map(round) }
            ] as [String: Any]
        }
        func setSidebar(_ shown: Bool) async {
            let title = shown ? "Show Sidebar" : "Hide Sidebar"
            if let item = Self.menuItem(title, in: NSApp.mainMenu) { item.menu?.performActionForItem(at: item.menu!.index(of: item)) }
            try? await Task.sleep(for: .milliseconds(800))
        }
        /// The caret in the middle of the visible area (its line is kept), or at the file's start,
        /// out of view (the top line is kept).
        func placeCaret(inView: Bool) {
            let b = sv.contentView.bounds, o = tv.textContainerOrigin
            let g = lm.glyphIndex(for: NSPoint(x: 0, y: b.midY - o.y), in: tv.textContainer!)
            tv.setSelectedRange(NSRange(location: inView ? lm.characterIndexForGlyph(at: g) : 0, length: 0))
        }
        for (label, sidebar, caretInView) in [("", true, true), ("nosidebar ", false, true), ("caret away ", true, false)] {
            await setSidebar(sidebar)
            await change(to: .split, label: label)
            placeCaret(inView: caretInView)
            shownAt = nil
            for l in Self.circuit { await change(to: l, label: label) }
        }
        await setSidebar(true)
        store.look.layout = original
        return r
    }

    /// Hold ↓ then ↑ (a key-repeat event each frame, through the window, as a held key sends
    /// them) from the top of the file, in the editor at its current width. The view should
    /// follow the caret by whole lines in one direction only: `backwards` counts frames where it
    /// moved against the caret, `jump_max` is the largest single move, against the line height.
    private func arrows(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let sv = tv.enclosingScrollView else { return ["error": "no scroll view"] }
        window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        var n = 0, lastY = sv.contentView.bounds.minY, moves: [Double] = []
        var backwards = 0
        let timing = await frames(in: window, seconds: .infinity, count: 240) {
            let down = n < 120
            n += 1
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!),
                                           charactersIgnoringModifiers: String(UnicodeScalar(down ? NSDownArrowFunctionKey : NSUpArrowFunctionKey)!),
                                           isARepeat: n > 1, keyCode: down ? 125 : 126) else { return }
            window.sendEvent(e)
            let y = sv.contentView.bounds.minY, dy = y - lastY
            lastY = y
            if dy != 0 { moves.append(abs(dy)) }
            if (down && dy < -0.5) || (!down && dy > 0.5) { backwards += 1 }
        }
        let line = tv.layoutManager.map { $0.defaultLineHeight(for: tv.font ?? .systemFont(ofSize: 14)) } ?? 0
        return ["timing": timing, "editor_width": tv.frame.width, "backwards": backwards, "scrolls": moves.count,
                "jump_max": moves.max() ?? 0, "line_height": line,
                "jumps_over_2_lines": moves.filter { $0 > 2 * line * 1.25 }.count]
    }

    /// Find, as you use it: ⌘F, a word typed into the find bar's field, then Return and ⌘G through
    /// its matches, from the file's top and from further down. Per step: the matches that stand
    /// clear of the bars above them and the window's bottom (never none once a word is typed),
    /// and where everything is (window points down from the window's top; at the top of the
    /// file `line_1` is never above `readable_top`). The step's name goes to `<out>.state` while
    /// it shows, for a screen capture. `-LeafFind <word>` is the word (default "the").
    private func find(_ tv: NSTextView, in window: NSWindow) async -> [[String: Any]] {
        guard let sv = tv.enclosingScrollView else { return [["error": "no scroll view"]] }
        let word = UserDefaults.standard.string(forKey: "LeafFind") ?? "the", ns = tv.string as NSString
        let findBoard = NSPasteboard(name: .find), yourFind = findBoard.string(forType: .string)
        defer { findBoard.clearContents(); if let yourFind { findBoard.setString(yourFind, forType: .string) } }
        findBoard.clearContents()
        var steps: [[String: Any]] = []

        func span(_ v: NSView, _ r: NSRect) -> [Double] {
            let f = v.convert(r, to: nil), top = window.frame.height
            return [top - f.maxY, top - f.minY].map { (Double($0) * 10).rounded() / 10 }
        }
        func note(_ name: String) async {
            try? await Task.sleep(for: .milliseconds(900))
            let bar = sv.isFindBarVisible ? sv.findBarView.map { span($0, $0.bounds) } : nil
            let clip = span(sv.contentView, sv.contentView.bounds)
            let top = max(window.frame.height - window.contentLayoutRect.maxY, clip[0], bar?[1] ?? 0)
            var shown: [[Double]] = [], at = 0
            while true {
                let r = ns.range(of: word, options: .caseInsensitive, range: NSRange(location: at, length: ns.length - at))
                guard r.location != NSNotFound else { break }
                at = NSMaxRange(r)
                let row = span(tv, (tv as? LeafTextView)?.rowRects(r).first?.rect ?? .zero)
                if row[0] >= top - 0.5, row[1] <= clip[1] + 0.5 { shown.append([Double(r.location)] + row) }
            }
            let sel = tv.selectedRange()
            steps.append(["step": name, "selection": [sel.location, sel.length], "readable_top": top,
                          "line_1": span(tv, (tv as? LeafTextView)?.row(of: 0) ?? .zero)[0],
                          "matches_in_view": shown.count, "first_in_view": shown.first ?? [],
                          "find_bar": bar ?? [], "clip": clip, "inset_top": sv.contentView.contentInsets.top,
                          "scroll_y": sv.contentView.bounds.minY, "focus": "\(window.firstResponder.map { Swift.type(of: $0) } as Any)"])
            try? name.write(to: out.appendingPathExtension("state"), atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .milliseconds(1500))
        }
        func act(_ a: NSTextFinder.Action) { tv.performTextFinderAction(TextFinderSender(tag: a.rawValue)) }
        func type(_ word: String) async {
            guard let field = window.firstResponder as? NSTextView, field !== tv else { return }
            field.selectAll(nil)
            for c in word {
                field.insertText(String(c), replacementRange: field.selectedRange())
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        for (label, y) in [("top", 0), ("middle", tv.frame.height / 2)] as [(String, CGFloat)] {
            window.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            sv.contentView.scroll(to: NSPoint(x: 0, y: y - sv.contentInsets.top))
            sv.reflectScrolledClipView(sv.contentView)
            await note("\(label) before")
            for a in [NSTextFinder.Action.showFindInterface, .showReplaceInterface] {
                act(a)
                await note("\(label) \(a == .showFindInterface ? "find" : "replace") bar")
                act(.hideFindInterface)
                await note("\(label) bar closed")
            }
            act(.showFindInterface)
            try? await Task.sleep(for: .milliseconds(500))
            await type(word)
            await note("\(label) typed")
            for k in 1...3 {
                window.firstResponder?.tryToPerform(#selector(NSResponder.insertNewline(_:)), with: nil)
                await note("\(label) return \(k)")
            }
            for k in 1...3 { act(.nextMatch); await note("\(label) next \(k)") }
            act(.previousMatch)
            await note("\(label) previous")
            act(.hideFindInterface)
            await note("\(label) closed")
        }
        return steps
    }

    /// How quickly the window answers what you do, beyond typing and scrolling: each action is
    /// done as its menu item or click does it, and the window followed frame by frame until it
    /// settles. Per action: `sync_ms` (the main thread held by the action itself), `frame_ms`
    /// (until the next frame showed), `done_ms` (until its result was there, for those that
    /// finish later), and `max_frame_ms` and `slow_frames` (frames over 25 ms) meanwhile.
    private func interactions(_ tv: NSTextView, in window: NSWindow) async -> [String: Any] {
        guard let store = ProjectStore.current, let leaf = tv as? LeafTextView else { return ["error": "no project"] }
        var r: [String: Any] = [:]
        func act(_ name: String, seconds: Double = 0.8, _ action: () -> Void, until done: (() -> Bool)? = nil) async {
            try? await Task.sleep(for: .milliseconds(400))                   // start from a still window
            let t0 = CACurrentMediaTime()
            action()
            let sync = CACurrentMediaTime() - t0
            var first: Double?, finished: Double?, last = CACurrentMediaTime(), longest = 0.0, slow = 0
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let ticker = Ticker()
                ticker.onFrame = { _ in
                    let now = CACurrentMediaTime()
                    if first == nil { first = now - t0 }
                    longest = max(longest, now - last)
                    if now - last > 0.025 { slow += 1 }
                    last = now
                    if finished == nil, let done, done() { finished = now - t0 }
                    if now - t0 >= seconds && (done == nil || finished != nil || now - t0 >= Self.typesetTimeout) {
                        ticker.stop(); cont.resume()
                    }
                }
                ticker.start(on: window.contentView!)
            }
            var m: [String: Double] = ["sync_ms": sync * 1000, "frame_ms": (first ?? -1) * 1000,
                                       "max_frame_ms": longest * 1000, "slow_frames": Double(slow)]
            if let finished { m["done_ms"] = finished * 1000 }
            r[name] = m
        }
        window.makeFirstResponder(tv)
        let ns = tv.string as NSString
        func command(_ s: Selector) { tv.doCommand(by: s) }

        // Moving through the file.
        await act("caret_to_end") { command(#selector(NSResponder.moveToEndOfDocument(_:))) }
        await act("caret_to_start") { command(#selector(NSResponder.moveToBeginningOfDocument(_:))) }
        await act("page_down") { command(#selector(NSResponder.pageDown(_:))) }
        await act("select_all") { command(#selector(NSResponder.selectAll(_:))) }
        await act("caret_to_start_again") { command(#selector(NSResponder.moveToBeginningOfDocument(_:))) }

        // The outline: its last item, then its first, as a click in the sidebar goes there.
        if let lastItem = store.outline.items.last, let firstItem = store.outline.items.first {
            await act("outline_last") { store.goTo(lastItem) }
            await act("outline_first") { store.goTo(firstItem) }
        }

        // Find: the find bar with a common word, then the next match a few times.
        let findBoard = NSPasteboard(name: .find), yourFind = findBoard.string(forType: .string)
        defer { findBoard.clearContents(); if let yourFind { findBoard.setString(yourFind, forType: .string) } }
        findBoard.clearContents()
        findBoard.setString("the", forType: .string)
        func find(_ a: NSTextFinder.Action) { let item = NSMenuItem(); item.tag = a.rawValue; tv.performTextFinderAction(item) }
        await act("find_bar", seconds: 1.2) { find(.showFindInterface) }
        for k in 1...3 { await act("find_next_\(k)") { find(.nextMatch) } }
        await act("find_close") { find(.hideFindInterface) }

        // Autocomplete: a command name typed at the end of a line deep in the file opens the list.
        let deep = NSMaxRange(ns.lineRange(for: NSRange(location: ns.length * 3 / 4, length: 0))) - 1
        tv.setSelectedRange(NSRange(location: max(0, deep), length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        tv.insertText(" \\se", replacementRange: tv.selectedRange())
        await act("autocomplete_open") { tv.insertText("c", replacementRange: tv.selectedRange()) }
        leaf.completer.close()
        tv.window?.undoManager?.removeAllActions()

        // The error card of the file's last issue, as a click on its mark opens it.
        if let issue = store.issues.last(where: { $0.isInProject && $0.line > 0 }) {
            await act("issue_card") { store.reveal(issue) }
            window.makeFirstResponder(tv)
        }

        // ⌘-click: from a line deep in the file to the PDF, then from the PDF's last page back.
        let before = store.pdfHighlight.map { "\($0)" }
        let line = leaf.lines().count * 3 / 4
        await act("jump_to_pdf", seconds: 0.5, { store.forwardSearch(line: line) },
                  until: { store.pdfHighlight.map { "\($0)" } != before })
        let pages = store.panePDF.pageCount
        if pages > 0 {
            let caret = tv.selectedRange()
            await act("jump_to_source", seconds: 0.5, { store.inverseSearch(pageIndex: pages - 1, x: 200, y: 300) },
                      until: { tv.selectedRange() != caret })
        }

        // Typesetting: the window must stay smooth while it runs and when the new PDF arrives.
        let rev = store.pdfRevision
        await act("typeset", seconds: 1, { store.compile() }, until: { store.pdfRevision != rev })
        return r
    }

    private func type(into tv: NSTextView, keystrokes: Int, freshParagraph: Bool = false) async -> [String: Any] {
        // Type at the end of the middle line: commands, braces and maths, as LaTeX is written.
        let ns = tv.string as NSString
        var lines = 0, loc = 0
        while lines < 30, loc < ns.length { loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0))); lines += 1 }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: max(0, loc - 1), length: 0))
        // A new paragraph each time, so that repeated runs measure the same work (the highlighter
        // repaints the edited paragraph, which would otherwise grow from run to run).
        if freshParagraph { tv.insertText("\n\n", replacementRange: tv.selectedRange()) }
        tv.scrollRangeToVisible(tv.selectedRange())
        let sample = Array(#" \alpha_{n} + \frac{1}{2}\hbar\omega % note"#)
        var i = 0
        return await frames(in: tv.window!, seconds: .infinity, count: keystrokes) {
            tv.insertText(String(sample[i % sample.count]), replacementRange: tv.selectedRange())
            i += 1
        }
    }

    /// Your place must survive what happens around typing: autosaves (and the folder watcher and
    /// redraw they set off) and zooming in and out. This drives the window as you would: it makes
    /// it the key window, puts the caret in the middle of the file and sends real key events
    /// (letters, the space bar, ⌘+ and ⌘−) through the normal event path. After every step it
    /// watches each frame for half a second and records where the caret and the top line went,
    /// and whether the visible part of the editor was ever empty. (Zooming changes the saved font
    /// size; see `saveRestorePoint`.)
    private func stability(_ tv: NSTextView) async -> [String: Any] {
        guard let sv = tv.enclosingScrollView, let lm = tv.layoutManager, let tc = tv.textContainer,
              let w = tv.window else { return ["error": "no editor"] }

        func line(of i: Int) -> Int {
            (tv.string as NSString).substring(to: min(i, (tv.string as NSString).length)).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        }
        func topIndex() -> Int {
            let y = max(0, sv.contentView.bounds.minY + sv.contentInsets.top - tv.textContainerOrigin.y)
            return lm.characterIndexForGlyph(at: lm.glyphIndex(for: NSPoint(x: 0, y: y), in: tc))
        }
        func visibleGlyphs() -> Int {
            var r = sv.contentView.bounds
            r.origin.y -= tv.textContainerOrigin.y
            return lm.glyphRange(forBoundingRect: r, in: tc).length
        }
        func send(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods,
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    NSApp.sendEvent(e)
                }
            }
        }

        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(tv)
        // The caret at the end of the middle line, that line in the middle of the view.
        let ns = tv.string as NSString
        var loc = 0
        for _ in 0..<(line(of: ns.length) / 2) { loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0))) }
        tv.setSelectedRange(NSRange(location: max(0, loc - 1), length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        try? await Task.sleep(for: .milliseconds(800))

        var steps: [[String: Any]] = []
        var problems = 0
        var expectedCaret = tv.selectedRange().location
        /// Watch every frame for `seconds` after a step: the caret must be where the typing put
        /// it, the top line must not move by more than `allowed` lines, and text must stay visible.
        func check(_ name: String, allowed: Int, seconds: Double = 0.5) async {
            let top0 = line(of: topIndex())
            var topMin = top0, topMax = top0, blank = 0, frames = 0
            let t0 = CACurrentMediaTime()
            while CACurrentMediaTime() - t0 < seconds {
                try? await Task.sleep(for: .milliseconds(16))
                let t = line(of: topIndex())
                topMin = min(topMin, t); topMax = max(topMax, t)
                if visibleGlyphs() == 0 { blank += 1 }
                frames += 1
            }
            let caret = tv.selectedRange().location
            let jump = max(abs(topMin - top0), abs(topMax - top0))
            let bad = caret != expectedCaret || jump > allowed || blank > 0
            if bad { problems += 1 }
            steps.append(["step": name, "top_line": top0, "top_line_range": [topMin, topMax], "caret": caret,
                          "caret_expected": expectedCaret, "blank_frames": blank, "frames": frames,
                          "font_size": ProjectStore.current?.look.fontSize ?? 0, "ok": !bad])
        }

        for round in 1...6 {
            send("x", 7); expectedCaret += 1
            send(" ", 49); expectedCaret += 1
            await check("type x and space \(round)", allowed: 1)
            try? await Task.sleep(for: .seconds(2.2))                      // the autosave fires meanwhile
            await check("after autosave \(round)", allowed: 0)
        }
        for (name, chars, code) in [("cmd+", "+", UInt16(24)), ("cmd-", "-", UInt16(27))] {
            send(chars, code, .command)
            await check(name, allowed: 1, seconds: 0.8)
            send(" ", 49); expectedCaret += 1
            await check("space after \(name)", allowed: 1)
            try? await Task.sleep(for: .seconds(2.2))
            await check("after autosave, \(name)", allowed: 0)
        }
        return ["problems": problems, "steps": steps]
    }

    // MARK: Shared folder

    /// `-LeafShare <name>` instead of the timed phases: several copies of Leaf, each with a name of
    /// its own, write into one open file at once (`scripts/share-test.sh` runs them and checks that
    /// nothing was lost). Under the line `% begin <name>` this copy types numbered lines a key at a
    /// time, with pauses such as a writer makes, for `-LeafShareSeconds`; then it lets the last saves
    /// and syncs settle. With `-LeafShareUndo YES` it ends by undoing all of it, and nobody else's.
    private func share(_ tv: NSTextView, as name: String) async {
        // The first sync finds both sides the same; typing before it would be a change on both.
        _ = await poll(timeout: 30) { ProjectStore.current?.sync.lastSynced }
        let end = Date().addingTimeInterval(max(10, UserDefaults.standard.double(forKey: "LeafShareSeconds")))
        var typed = 0, slowest = 0.0, answered = 0
        while Date() < end {
            // Asked about lines changed on both sides: keep the editor's, once the question has shown.
            if let store = ProjectStore.current, let c = store.overlap {
                try? await Task.sleep(for: .seconds(3))
                if store.resolve(c, keeping: store.currentContents(of: c), over: nil) { answered += 1 }
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            // Sync every few lines, as Sync Now does: left to itself it waits for a pause of 10 s.
            if typed % 4 == 3 { Task { await ProjectStore.current?.sync.sync() } }
            if typed % 6 == 5 { ProjectStore.current?.compile() }            // into the build folder they share
            // Only now: a typeset saves first, which may take in lines above.
            let begin = (tv.string as NSString).range(of: "% begin \(name)\n")
            guard begin.location != NSNotFound else { return finish("no line for \(name)") }
            tv.setSelectedRange(NSRange(location: NSMaxRange(begin), length: 0))
            typed += 1
            for key in "% \(name)-\(typed).\n" {
                let t0 = CACurrentMediaTime()
                tv.insertText(String(key), replacementRange: tv.selectedRange())     // at the caret, wherever it is by now
                slowest = max(slowest, CACurrentMediaTime() - t0)
                try? await Task.sleep(for: .milliseconds(Int.random(in: 20...90)))
            }
            try? await Task.sleep(for: .milliseconds(Int.random(in: 100...2500)))
        }
        try? await Task.sleep(for: .seconds(35))
        results["typed"] = typed
        results["answered"] = answered
        results["slowest_key_ms"] = slowest * 1000
        results["text"] = tv.string
        if UserDefaults.standard.bool(forKey: "LeafShareUndo") {
            while tv.window?.undoManager?.canUndo == true { tv.window?.undoManager?.undo() }
            try? await Task.sleep(for: .seconds(5))
            results["undone"] = tv.string
        }
        results["conflicts"] = ProjectStore.current?.sync.conflicts.count ?? 0
        results["typeset_errors"] = ProjectStore.current?.issues.filter { $0.severity == .error }.count ?? 0
        results["pdf"] = ProjectStore.current?.pdfURL != nil
        finish(nil)
    }

    // MARK: Deleting

    /// `-LeafDelete <path,path,…>` instead of the timed phases: once the first sync is over, delete these
    /// files and folders as the sidebar does after its warning, and sync again (`scripts/delete-test.sh`
    /// checks what is left on both sides). A path `<old>:<new>` is moved or renamed. With no paths, only the syncs.
    private func delete(_ paths: [String]) async {
        guard let store = ProjectStore.current, let root = store.root else { return finish("no project") }
        try? await Task.sleep(for: .seconds(4))
        let moves = paths.map { $0.split(separator: ":").map(String.init) }.filter { $0.count == 2 }.map { FileMove(from: $0[0], to: $0[1]) }
        do {
            try store.sync.move(moves, in: root)
            _ = try store.sync.delete(paths.filter { !$0.contains(":") }, in: root)
        } catch { return finish(error.localizedDescription) }
        await store.sync.sync()
        try? await Task.sleep(for: .seconds(2))
        results["conflicts"] = store.sync.conflicts.map(\.path)
        finish(nil)
    }

    // MARK: Code Cleanup

    /// `-LeafCleanup YES` instead of the timed phases: delete what Code Cleanup ticks by itself, and undo
    /// it once `<out>.undo` is there (`scripts/cleanup-test.sh` compares the files each time).
    private func cleanUp() async {
        guard let store = ProjectStore.current, let root = store.root, let main = store.mainFile.flatMap(store.relativePath) else { return finish("no project") }
        let cleanup = store.cleanup, start = CACurrentMediaTime()
        cleanup.look(in: root, main: main, engine: store.engine)
        guard await poll(timeout: 120, { () -> Bool? in if case .looking = cleanup.phase { nil } else { true } }) != nil else { return finish("still looking") }
        if case .failed(let why) = cleanup.phase { return finish(why) }
        results["found_s"] = CACurrentMediaTime() - start
        results["found"] = cleanup.found.items.map { "\($0.isSuggested ? "ticked" : "unticked") \($0.isExact ? "same" : "look") \($0.kind) \($0.name)" }
        results["clashes"] = cleanup.found.clashes.map(\.name)
        var deleted = false
        cleanup.cleanUp(in: root, engine: store.engine) { items, sources in
            deleted = store.remove(items, from: sources)
            return deleted
        }
        guard await poll(timeout: 120, { cleanup.isChecking ? nil : true }) != nil, deleted else { return finish(cleanup.refusal ?? "nothing deleted") }
        store.saveNow()
        FileManager.default.createFile(atPath: out.path + ".deleted", contents: nil)
        guard await poll(timeout: 60, { FileManager.default.fileExists(atPath: self.out.path + ".undo") ? true : nil }) != nil else { return finish("no word to undo") }
        store.window?.undoManager?.undo()
        try? await Task.sleep(for: .seconds(1))
        store.saveNow()
        results["steps_left"] = store.window?.undoManager?.canUndo == true
        finish(nil)
    }

    // MARK: Places

    /// `-LeafPlaces leave|look` instead of the timed phases: scroll `part.tex` and `main.tex`, and page and zoom the
    /// PDF (and `-LeafPlacesShow <file>`, opened last), or leave all as it opened; either way say what shows
    /// (`scripts/places-test.sh` compares). Reopened by `-LeafWindowsFile`, as places aren't kept in scripted runs.
    private func places(leaving: Bool) async {
        guard let store = ProjectStore.current, let root = store.root else { return finish("no project") }
        func open(_ file: String) async {
            store.select(root.appendingPathComponent(file))
            try? await Task.sleep(for: .seconds(1))
        }
        func page(_ pdf: PDFControls, _ index: Int) async {
            guard let v = pdf.view, v.document != nil else { return }
            v.show(pageIndex: index)
            v.zoom(in: true)
            try? await Task.sleep(for: .seconds(1))
            if let clip = v.scrollView?.contentView { clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (clip.isFlipped ? 60 : -60))) }
            try? await Task.sleep(for: .seconds(1))
        }
        try? await Task.sleep(for: .seconds(2))
        if leaving {
            if store.pdfURL == nil { store.compile() }
            guard await poll(timeout: Self.typesetTimeout, { store.isCompiling || store.pdfURL == nil ? nil : true }) != nil else { return finish("no PDF") }
            for (file, top, caret) in [("part.tex", 121, 125), ("main.tex", 300, 40)] {
                await open(file)
                guard let tv = textView() as? LeafTextView, let lm = tv.layoutManager, let scroll = tv.enclosingScrollView,
                      let line = tv.lines().range(ofLine: top) else { return finish("no line \(top) in \(file)") }
                tv.setSelectedRange(NSRange(location: tv.lines().starts[caret - 1] + 3, length: 0))
                lm.ensureLayout(forCharacterRange: line)
                let row = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: line.location), effectiveRange: nil)
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: 0, y: row.minY + tv.textContainerOrigin.y + 7 - clip.contentInsets.top))
                scroll.reflectScrolledClipView(clip)
                try? await Task.sleep(for: .seconds(1))
                if file == "part.tex" { results["part"] = Self.shows(tv) }
            }
            await page(store.shownPDF, 2)
            if let file = UserDefaults.standard.string(forKey: "LeafPlacesShow") { await open(file); await page(store.filePDF, 1) }
        }
        results["open"] = store.selection.flatMap(store.relativePath)
        results["shown"] = store.shownFile.flatMap(store.relativePath)
        results["pdf"] = Self.shows(store.shownPDF.view)
        results["file"] = Self.shows(store.filePDF.view)
        results["main"] = Self.shows(textView())
        if !leaving, store.shownFile == nil {
            await open("part.tex")
            results["part"] = Self.shows(textView())
            await open("main.tex")
            results["main_again"] = Self.shows(textView())
        }
        finish(nil)
    }

    /// The line at the top of the text and how much of it is hidden, and the line the caret is on.
    private static func shows(_ view: NSTextView?) -> [String: Any]? {
        guard let tv = view as? LeafTextView, !tv.isHiddenOrHasHiddenAncestor, let lm = tv.layoutManager, let tc = tv.textContainer,
              let scroll = tv.enclosingScrollView else { return nil }
        tv.display()                                       // (behind other windows it may not have been drawn)
        // Looking a row up can lay out text above it and move the view: again until it stays (as `LeafTextView.place`).
        var top = CGFloat.nan, glyph = 0
        while top != scroll.readable.minY {
            top = scroll.readable.minY
            glyph = lm.glyphIndex(for: NSPoint(x: 0, y: top - tv.textContainerOrigin.y), in: tc)
        }
        func line(_ i: Int) -> String { tv.nsString.substring(with: tv.nsString.lineRange(for: NSRange(location: i, length: 0))) }
        return ["top": line(lm.characterIndexForGlyph(at: glyph)), "caret": line(tv.selectedRange().location),
                "hidden": top - tv.textContainerOrigin.y - lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY]
    }

    /// The page point at the view's top left corner, and the zoom for the view's width.
    private static func shows(_ view: LeafPDFView?) -> [String: Any]? {
        guard let view, view.window != nil, !view.isHiddenOrHasHiddenAncestor, let doc = view.document else { return nil }
        let corner = NSPoint(x: view.bounds.minX + 1, y: view.isFlipped ? view.bounds.minY + 1 : view.bounds.maxY - 1)
        guard let page = view.page(for: corner, nearest: true) else { return nil }
        return ["page": doc.index(for: page), "y": view.convert(corner, to: page).y, "zoom": view.scaleFactor / view.bounds.width * 1000]
    }

    // MARK: Bibliography

    /// `-LeafReferences YES` instead of the timed phases: make the fixes that Check Bibliography ticks by itself,
    /// undo and redo them from the `.bib` file, write the bibliography out, and undo both (`scripts/references-test.sh` compares the
    /// files after each step). A step starts when `<out>.<step>` is there, and leaves `<out>.<step>.done`.
    private func references() async {
        guard let store = ProjectStore.current else { return finish("no project") }
        func step(_ name: String, _ run: () async -> Bool) async -> Bool {
            guard await poll(timeout: 60, { FileManager.default.fileExists(atPath: self.out.path + "." + name) ? true : nil }) != nil,
                  await poll(timeout: 120, { store.isCompiling ? nil : true }) != nil else { return false }
            // You would choose each step in the menu. What happens without an event in between is one step to undo.
            if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(e, atStart: false) }
            try? await Task.sleep(for: .milliseconds(200))
            guard await run() else { return false }
            try? await Task.sleep(for: .seconds(1))
            store.saveNow()
            return FileManager.default.createFile(atPath: out.path + "." + name + ".done", contents: nil)
        }
        func undo() -> Bool { store.window?.undoManager?.undo(); return true }
        guard await poll(timeout: 120, { store.issues.contains { $0.reference != nil } && !store.isCompiling ? true : nil }) != nil else { return finish("nothing found") }
        let ticked = store.issues.filter { $0.reference.map { $0.rank < .untidy && !$0.isGuess } == true && !$0.fixes.isEmpty }
        results["found"] = (store.issues.filter { $0.reference != nil } + store.untidyReferences).map { "\($0.file):\($0.line) \($0.message)" }
        let mended = await step("mend") {
            guard let left = await store.mend(ticked) else { return false }
            results["left"] = left.map(\.message)
            return true
        }
        guard mended else { return finish("the fixes weren't made") }
        // From another file than the one that was open, as you would look at what was fixed.
        let taken = await step("unmend") {
            guard let root = store.root, let file = ticked.first?.file else { return false }
            store.select(root.appendingPathComponent(file))
            try? await Task.sleep(for: .milliseconds(500))
            return undo()
        }
        guard taken, await step("remend", { store.window?.undoManager?.redo(); return true }) else { return finish("the fixes weren't taken back and made again") }
        let written = await step("write") {
            store.writeOutBibliography()
            guard await poll(timeout: 120, { NSApp.modalWindow }) != nil else { return false }
            results["asked"] = NSApp.modalWindow?.contentView.map(Self.texts)
            (NSApp.modalWindow?.defaultButtonCell?.controlView as? NSButton)?.performClick(nil)
            return await poll(timeout: 30, { store.isWritingBibliography ? nil : true }) != nil
        }
        guard written, await poll(timeout: 120, { store.isCompiling ? nil : true }) != nil else { return finish("the bibliography wasn't written out") }
        let errors = store.issues.filter { $0.severity == .error }.map(\.message)
        results["errors_written_out"] = errors
        guard await step("unwrite", undo), await step("unremend", undo) else { return finish("an undo didn't end") }
        guard errors.isEmpty else { return finish("errors once written out") }
        finish(nil)
    }

    private static func texts(in view: NSView) -> [String] {
        ((view as? NSTextField)?.stringValue).map { [$0] } ?? view.subviews.flatMap(texts)
    }

    // MARK: Soak

    /// `-LeafSoak <seconds>` instead of the timed phases: repeat everything a writing session
    /// does (typing, autosaves, zooming, theme and background changes, typesetting, switching
    /// files) and sample memory after each round, to show whether it stays flat. Pauses of 30 s
    /// before and 60 s after, announced in `<out>.state`, leave time for `heap` and `leaks`.
    /// (It changes the saved theme, background and font size; see `saveRestorePoint`.)
    private func soak(_ tv: NSTextView, seconds: Double) async {
        guard let store = ProjectStore.current, let root = store.root, let main = store.selection else {
            return finish("no project")
        }
        let other = Snapshot.listFiles(root).map { root.appendingPathComponent($0) }
            .first { $0 != main && ProjectStore.isTextFile($0) }
        func state(_ s: String) { try? s.write(to: out.appendingPathExtension("state"), atomically: true, encoding: .utf8) }

        var round = 0, typed = 0, caretJumps = 0, scrollJumps = 0
        func oneRound() async {
            round += 1
            guard let tv = textView(), let sv = tv.enclosingScrollView else { return }
            // When the folder is linked, a sync runs while you type, as after a pause or on reconnect.
            if store.sync.state != .notConfigured { Task { await store.sync.sync() } }
            _ = await type(into: tv, keystrokes: 120)
            typed += 120
            let caret = tv.selectedRange().location, y = sv.contentView.bounds.minY
            try? await Task.sleep(for: .seconds(2.5))                       // autosave, watcher, redraw
            if tv.selectedRange().location != caret { caretJumps += 1 }
            if abs(sv.contentView.bounds.minY - y) > 30 { scrollJumps += 1 }
            for title in ["Bigger Text", "Smaller Text", "Toggle Light/Dark Editor"] {
                if let item = Self.menuItem(title, in: NSApp.mainMenu) {
                    item.menu?.performActionForItem(at: item.menu!.index(of: item))
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
            let bg = EditorBackground.allCases[round % EditorBackground.allCases.count]
            UserDefaults.standard.set(bg.rawValue, forKey: EditorDefaults.background)
            try? await Task.sleep(for: .milliseconds(400))
            if round % 3 == 0 { store.compile() }
            if let other { store.select(other); try? await Task.sleep(for: .milliseconds(300)) }
            store.select(main)
            try? await Task.sleep(for: .milliseconds(500))
        }

        for _ in 0..<3 { await oneRound() }                                 // warm caches first
        state("pre"); try? await Task.sleep(for: .seconds(30))
        state("soak")
        typed = 0; caretJumps = 0; scrollJumps = 0
        let length0 = (textView()?.string as NSString?)?.length ?? 0
        var samples: [[Double]] = []
        let t0 = CACurrentMediaTime()
        while CACurrentMediaTime() - t0 < seconds {
            await oneRound()
            samples.append([CACurrentMediaTime() - t0, Self.footprintMB()])
        }
        // Least-squares slope of memory over time, in MB per minute.
        let ts: [Double] = samples.map { $0[0] }, ms: [Double] = samples.map { $0[1] }
        let n = Double(max(1, samples.count))
        let mx: Double = ts.reduce(0, +) / n, my: Double = ms.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for (t, m) in zip(ts, ms) { sxy += (t - mx) * (m - my); sxx += (t - mx) * (t - mx) }
        var soak: [String: Any] = [:]
        soak["rounds"] = samples.count
        soak["seconds"] = CACurrentMediaTime() - t0
        soak["memory_mb_first"] = ms.first ?? 0
        soak["memory_mb_last"] = ms.last ?? 0
        soak["memory_mb_min"] = ms.min() ?? 0
        soak["memory_mb_max"] = ms.max() ?? 0
        soak["slope_mb_per_min"] = sxx > 0 ? 60 * sxy / sxx : 0
        soak["samples"] = zip(ts, ms).map { [($0 * 10).rounded() / 10, ($1 * 10).rounded() / 10] }
        // Every keystroke must still be there: nothing typed may be lost to a sync or a reload.
        soak["typed"] = typed
        soak["grew"] = ((textView()?.string as NSString?)?.length ?? 0) - length0
        soak["caret_jumps"] = caretJumps
        soak["scroll_jumps"] = scrollJumps
        soak["conflicts"] = store.sync.conflicts.count
        results["soak"] = soak
        Self.restoreSettings()
        state("post"); try? await Task.sleep(for: .seconds(60))
        state("done")
        finish(nil)
    }

    private static func menuItem(_ title: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title { return item }
            if let found = menuItem(title, in: item.submenu) { return found }
        }
        return nil
    }

    /// Runs `step` once per display frame, for `seconds` or `count` frames, and notes how the frames
    /// came: the waits between them, those `dropped`, and the main thread's work for each (all of
    /// it, layout and drawing included: the time its run loop was awake).
    private func frames(in window: NSWindow, seconds: Double, count: Int = .max,
                        step: @escaping () -> Void) async -> [String: Any] {
        var n = 0
        return await frames(in: window) { elapsed in
            guard n < count, elapsed < seconds else { return false }
            step()
            n += 1
            return true
        }
    }

    /// The same for as long as `step`, given the time since the first frame, returns true.
    private func frames(in window: NSWindow, step: @escaping (Double) -> Bool) async -> [String: Any] {
        let c0 = Self.cpuSeconds(), t0 = CACurrentMediaTime()
        var waits: [Double] = [], work: [Double] = [], gpu: [Double] = [], frame = 1000.0 / 60
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let ticker = Ticker(), awake = AwakeTime()
            var last: CFTimeInterval?
            ticker.onFrame = { link in
                let now = CACurrentMediaTime(), busy = awake.take()
                frame = link.duration * 1000
                if let last { waits.append((now - last) * 1000); work.append(busy * 1000) }
                last = now
                if let g = Self.gpuBusy() { gpu.append(g) }
                if !step(now - t0) { ticker.stop(); awake.stop(); done.resume() }
            }
            ticker.start(on: window.contentView!)
        }
        let elapsed = CACurrentMediaTime() - t0
        func round(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        return [
            "frames": waits.count, "fps": round(Double(waits.count) / elapsed), "frame_ms": round(frame),
            "dropped": waits.reduce(0) { $0 + max(0, Int(($1 / frame).rounded()) - 1) },
            "wait_ms_p95": round(Self.percentile(waits, 0.95)), "wait_ms_max": round(waits.max() ?? 0),
            "work_ms_p50": round(Self.percentile(work, 0.5)), "work_ms_p95": round(Self.percentile(work, 0.95)),
            "work_ms_max": round(work.max() ?? 0), "work_ms": work.prefix(60).map(round),
            "cpu_percent": round(100 * (Self.cpuSeconds() - c0) / elapsed),
            "gpu_percent": round(gpu.isEmpty ? -1 : gpu.reduce(0, +) / Double(gpu.count)),
        ]
    }

    // MARK: Finding the views

    /// How long a typeset may take: latexmk runs TeX several times, and a 1,000-page document
    /// takes about 40 s a run.
    private static let typesetTimeout: Double = 900

    private func poll<T>(timeout: Double, _ find: @escaping () -> T?) async -> T? {
        let t0 = CACurrentMediaTime()
        while CACurrentMediaTime() - t0 < timeout {
            if let v = find() { return v }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func textView() -> NSTextView? {
        for w in NSApp.windows where w.isVisible {
            if let tv: NSTextView = Self.find(in: w.contentView, where: { $0.isEditable && !$0.string.isEmpty }) {
                return tv
            }
        }
        return nil
    }

    private func pdfView() -> PDFView? {
        for w in NSApp.windows where w.isVisible {
            if let v: PDFView = Self.find(in: w.contentView, where: { _ in true }) { return v }
        }
        return nil
    }

    private static func find<V: NSView>(in view: NSView?, where ok: (V) -> Bool) -> V? {
        guard let view else { return nil }
        if let v = view as? V, ok(v) { return v }
        for s in view.subviews { if let v: V = find(in: s, where: ok) { return v } }
        return nil
    }

    // MARK: Measurements

    private static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    /// User + system CPU time of this process, in seconds.
    private static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// How busy the GPU is, in percent, for every app (the driver's own figure); nil if it doesn't say.
    private static func gpuBusy() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return (stats?["Device Utilization %"] as? NSNumber)?.doubleValue
    }

    /// Memory as Activity Monitor shows it (physical footprint), in MB.
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Seconds since this process started.
    private static func processAge() -> Double {
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &kp, &size, nil, 0) == 0 else { return -1 }
        let start = kp.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        return Date().timeIntervalSince1970 - started
    }
}

/// How long the main thread's run loop is awake: everything the app does on it, Core Animation's
/// commit (layout and drawing) included, which runs as the loop goes back to sleep.
@MainActor private final class AwakeTime {
    private var woke: CFTimeInterval? = CACurrentMediaTime()
    private var total: CFTimeInterval = 0
    private var observers: [CFRunLoopObserver] = []

    init() {
        observe(.afterWaiting, order: .min) { [weak self] in self?.woke = CACurrentMediaTime() }
        observe(.beforeWaiting, order: .max) { [weak self] in
            guard let self, let woke = self.woke else { return }
            self.total += CACurrentMediaTime() - woke
            self.woke = nil
        }
    }

    private func observe(_ activity: CFRunLoopActivity, order: CFIndex, _ block: @escaping @MainActor () -> Void) {
        guard let o = CFRunLoopObserverCreateWithHandler(nil, activity.rawValue, true, order, { _, _ in
            MainActor.assumeIsolated { block() }
        }) else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observers.append(o)
    }

    /// The time awake since the last call.
    func take() -> CFTimeInterval {
        let now = CACurrentMediaTime(), t = total + (woke.map { now - $0 } ?? 0)
        total = 0
        if woke != nil { woke = now }
        return t
    }

    func stop() {
        observers.forEach { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observers = []
    }
}

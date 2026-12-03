import AppKit
import Darwin
import PDFKit
import QuartzCore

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
        guard let pdf = await poll(timeout: 120, { self.pdfView().flatMap { $0.document == nil ? nil : $0 } })
        else { return finish("no PDF (typesetting failed?)") }
        try? await Task.sleep(for: .seconds(4))                  // let the first typeset settle
        let window = tv.window!

        results["idle"] = await phase("idle") { await self.idle(seconds: 10) }
        results["memory_mb_after_launch"] = Self.footprintMB()

        // Scroll each pane at a steady 15 pt per frame, bouncing between its ends.
        results["scroll_editor"] = await phase("scroll_editor") {
            await self.scroll(tv.enclosingScrollView, in: window, seconds: 6)
        }
        results["scroll_pdf"] = await phase("scroll_pdf") {
            await self.scroll(pdf.documentView?.enclosingScrollView, in: window, seconds: 6)
        }
        results["typing"] = await phase("typing") { await self.type(into: tv, keystrokes: 300) }
        results["idle_after"] = await phase("idle_after") { await self.idle(seconds: 5) }
        results["memory_mb_end"] = Self.footprintMB()
        results["phases_unix_s"] = phases
        finish(nil)
    }

    /// Wall-clock start and end of each phase, so outside samplers (WindowServer CPU, GPU) can be
    /// lined up with them.
    private var phases: [String: [Double]] = [:]
    private func phase<T>(_ name: String, _ body: () async -> T) async -> T {
        let t0 = Date().timeIntervalSince1970
        let r = await body()
        phases[name] = [t0, Date().timeIntervalSince1970]
        return r
    }

    private func finish(_ error: String?) {
        if let error { results["error"] = error }
        results["display_hz"] = NSScreen.main?.maximumFramesPerSecond
        results["os"] = ProcessInfo.processInfo.operatingSystemVersionString
        if let d = try? JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: out)
        }
        NSApp.terminate(nil)
    }

    // MARK: Phases

    /// CPU use of this process while nothing happens.
    private func idle(seconds: Double) async -> [String: Double] {
        let c0 = Self.cpuSeconds(), t0 = CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(seconds))
        return ["cpu_percent": 100 * (Self.cpuSeconds() - c0) / (CACurrentMediaTime() - t0)]
    }

    private func scroll(_ sv: NSScrollView?, in window: NSWindow, seconds: Double) async -> [String: Any] {
        guard let sv, let doc = sv.documentView else { return ["error": "no scroll view"] }
        let clip = sv.contentView
        var step: CGFloat = 15
        return await frames(in: window, seconds: seconds) {
            let maxY = max(0, doc.frame.height - clip.bounds.height)
            var y = clip.bounds.origin.y + step
            if y > maxY || y < 0 { step = -step; y = min(max(y, 0), maxY) }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            sv.reflectScrolledClipView(clip)
        }
    }

    private func type(into tv: NSTextView, keystrokes: Int) async -> [String: Any] {
        // Type at the end of the middle line: commands, braces and maths, as LaTeX is written.
        let ns = tv.string as NSString
        var lines = 0, loc = 0
        while lines < 30, loc < ns.length { loc = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0))); lines += 1 }
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: max(0, loc - 1), length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        let sample = Array(#" \alpha_{n} + \frac{1}{2}\hbar\omega % note"#)
        var i = 0
        return await frames(in: tv.window!, seconds: .infinity, count: keystrokes) {
            tv.insertText(String(sample[i % sample.count]), replacementRange: tv.selectedRange())
            i += 1
        }
    }

    /// Runs `step` once per display frame, for `seconds` or `count` frames. Each frame records the
    /// interval since the previous one and the main-thread time to apply the step and redraw
    /// (layout, highlighting and drawing, done synchronously so the cost is attributed to it).
    private func frames(in window: NSWindow, seconds: Double, count: Int = .max,
                        step: @escaping () -> Void) async -> [String: Any] {
        let c0 = Self.cpuSeconds(), t0 = CACurrentMediaTime()
        var intervals: [Double] = [], work: [Double] = []
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let ticker = Ticker()
            var last: CFTimeInterval?
            ticker.onFrame = { link in
                if let last { intervals.append((link.timestamp - last) * 1000) }
                last = link.timestamp
                let w0 = CACurrentMediaTime()
                step()
                window.displayIfNeeded()
                work.append((CACurrentMediaTime() - w0) * 1000)
                if work.count >= count || CACurrentMediaTime() - t0 >= seconds {
                    ticker.stop()
                    done.resume()
                }
            }
            ticker.start(on: window.contentView!)
        }
        let elapsed = CACurrentMediaTime() - t0
        let frame = Self.percentile(intervals, 0.5)              // the display's frame time
        let dropped = frame > 0 ? intervals.reduce(0) { $0 + max(0, Int(($1 / frame).rounded()) - 1) } : 0
        return [
            "frames": work.count,
            "fps": Double(work.count) / elapsed,
            "frame_ms_p50": frame,
            "frame_ms_p95": Self.percentile(intervals, 0.95),
            "frame_ms_max": intervals.max() ?? 0,
            "dropped_frames": dropped,
            "work_ms_p50": Self.percentile(work, 0.5),
            "work_ms_p95": Self.percentile(work, 0.95),
            "work_ms_max": work.max() ?? 0,
            "cpu_percent": 100 * (Self.cpuSeconds() - c0) / elapsed,
        ]
    }

    // MARK: Finding the views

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

/// A display link on a view (macOS 14), calling back once per frame on the main thread.
@MainActor
private final class Ticker: NSObject {
    var onFrame: ((CADisplayLink) -> Void)?
    private var link: CADisplayLink?

    func start(on view: NSView) {
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() { link?.invalidate(); link = nil; onFrame = nil }

    @objc private func tick(_ link: CADisplayLink) { onFrame?(link) }
}

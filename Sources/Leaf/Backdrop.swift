import AppKit
import Combine
import ScreenCaptureKit

/// What the panes show through on Light and Clear: the screen behind Leaf's window (Leaf's own
/// windows left out), blurred as the pane blurs it, summed up by its dark and light parts. The
/// colours are checked against these (see `EditorBackground.desktops`), so the Colors menu
/// offers only schemes that stay legible over what is really there.
///
/// Measuring needs the Screen Recording permission, asked for once, the first time a
/// see-through background is chosen. Only a small, blurred image of the area behind the window
/// is taken, reduced at once to two colours; nothing is kept or sent anywhere. Without the
/// permission `sample` is nil, and Light and Clear must then hold over any desktop.
///
/// The measurement is taken again when Leaf becomes active, a window has moved or been
/// resized, the screens or the Space change, and every 20 seconds while a see-through
/// background is chosen.
final class Backdrop: ObservableObject {
    static let shared = Backdrop()

    struct Sample: Equatable {
        /// sRGB of the darkest and the lightest twentieth of the blurred area.
        var dark, light: [Double]
        var darkest: Contrast.RGB { (dark[0], dark[1], dark[2]) }
        var lightest: Contrast.RGB { (light[0], light[1], light[2]) }
    }

    @Published private(set) var sample: Sample?
    /// How the last attempt went, for the bench: "measured", or why not.
    private(set) var status = "not tried"
    /// For the bench: measurements taken, and how long the last one took (ms, capture included).
    private(set) var count = 0, lastMs = 0.0
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var busy = false
    private var last = Date.distantPast
    private static let asked = "backdropAskedScreenRecording"

    private init() {
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [NSApplication.didBecomeActiveNotification,
                                          NSApplication.didChangeScreenParametersNotification,
                                          NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification,
                                          NSWindow.didBecomeMainNotification,
                                          UserDefaults.didChangeNotification]
        observers = names.map { nc.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.refresh() } }
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
        // Windows open after this object is made; measure as soon as the first one is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    /// A see-through background with room to measure: Light or Clear.
    private var wanted: Bool {
        let bg = EditorBackground(rawValue: UserDefaults.standard.string(forKey: EditorDefaults.background) ?? "") ?? .light
        return bg == .light || bg == .clear
    }

    func refresh() {
        guard wanted else { status = "not see-through"; return }
        guard !busy, Date().timeIntervalSince(last) > 1 else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "no Screen Recording permission"
            if !UserDefaults.standard.bool(forKey: Self.asked) {
                UserDefaults.standard.set(true, forKey: Self.asked)
                _ = CGRequestScreenCaptureAccess()      // the system prompt; takes effect after a relaunch
            }
            if sample != nil { sample = nil }
            return
        }
        // Leaf's own windows are left out of the capture, so its transparency doesn't matter.
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
              let screen = window.screen,
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { status = "no window"; return }
        // The window in the display's own points, origin top left.
        let f = window.frame, s = screen.frame
        let rect = CGRect(x: f.minX - s.minX, y: s.maxY - f.maxY, width: f.width, height: f.height)
        busy = true
        last = Date()
        Task { @MainActor [weak self] in
            let t0 = Date()
            let (new, status) = await Self.measure(display: id, rect: rect)
            guard let self else { return }
            self.busy = false
            self.status = status
            self.count += 1
            self.lastMs = Date().timeIntervalSince(t0) * 1000
            if self.sample != new { self.sample = new }
        }
    }

    /// Waits (up to `timeout` seconds) for a measurement, starting one if none is under way.
    @MainActor func measured(timeout: Double) async -> Sample? {
        last = .distantPast
        refresh()
        let end = Date().addingTimeInterval(timeout)
        while (busy || sample == nil) && Date() < end && status != "no Screen Recording permission" && status != "not see-through" {
            try? await Task.sleep(for: .milliseconds(100))
            if !busy && sample == nil { last = .distantPast; refresh() }
        }
        return sample
    }

    private static func measure(display id: CGDirectDisplayID, rect: CGRect) async -> (Sample?, String) {
        guard rect.width > 1, rect.height > 1 else { return (nil, "empty window") }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { return (nil, "no shareable content: \(error.localizedDescription)") }
        guard let display = content.displays.first(where: { $0.displayID == id }) else { return (nil, "display not found") }
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let w = 96, h = max(1, Int((96 * rect.height / rect.width).rounded()))
        config.sourceRect = rect
        config.width = w
        config.height = h
        config.showsCursor = false
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) }
        catch { return (nil, "capture failed: \(error.localizedDescription)") }
        // The pane's blur at Light, 44 pt, the smaller of the two: more of the detail survives.
        let s = summarise(image, w: w, h: h, blurCells: max(1, Int((44 / rect.width * Double(w)).rounded())))
        return (s, s == nil ? "could not read the capture" : "measured")
    }

    static func summarise(_ image: CGImage, w: Int, h: Int, blurCells r: Int) -> Sample? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: 4 * w * h)
        var rgb = [[Double]](repeating: [0, 0, 0], count: w * h)
        for i in 0..<(w * h) { rgb[i] = (0..<3).map { Double(px[4 * i + $0]) / 255 } }
        // Two passes of a separable box blur approximate the window server's Gaussian.
        for _ in 0..<2 { rgb = blur(rgb, w: w, h: h, r: r) }
        let sorted = rgb.sorted { Contrast.luminance($0[0], $0[1], $0[2]) < Contrast.luminance($1[0], $1[1], $1[2]) }
        // In steps of 1/50, so small flickers behind the window don't count as a new backdrop.
        func q(_ v: [Double]) -> [Double] { v.map { ($0 * 50).rounded() / 50 } }
        return Sample(dark: q(sorted[sorted.count / 20]), light: q(sorted[sorted.count * 19 / 20]))
    }

    private static func blur(_ a: [[Double]], w: Int, h: Int, r: Int) -> [[Double]] {
        func pass(_ a: [[Double]], _ n: Int, _ m: Int, _ at: (Int, Int) -> Int) -> [[Double]] {
            var out = a
            for j in 0..<m {
                for i in 0..<n {
                    var s = [0.0, 0, 0], k = 0.0
                    for d in max(0, i - r)...min(n - 1, i + r) {
                        let v = a[at(d, j)]
                        s[0] += v[0]; s[1] += v[1]; s[2] += v[2]; k += 1
                    }
                    out[at(i, j)] = s.map { $0 / k }
                }
            }
            return out
        }
        let rows = pass(a, w, h) { x, y in y * w + x }
        return pass(rows, h, w) { y, x in y * w + x }
    }
}

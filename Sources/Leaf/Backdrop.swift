import AppKit
import Combine
import ImageIO

/// What the panes show through on Light and Clear: the desktop picture, blurred as the window
/// server blurs it behind Leaf, summed up by its dark and light parts. The colours are checked
/// against these (see `EditorBackground.desktops`), so the Colors menu offers only schemes that
/// stay legible over this wallpaper.
///
/// The picture is read again whenever Leaf becomes active (it may have changed meanwhile), the
/// screens change or the Space does. `sample` is nil when it can't be read, and then a wallpaper
/// matching the theme is assumed: dynamic wallpapers (several images, shown by time or by light
/// and dark appearance) do match it, and pictures in Desktop, Documents or Downloads are left
/// unread so that macOS never asks for access to those folders. Other apps' windows behind
/// Leaf can't be seen.
final class Backdrop: ObservableObject {
    static let shared = Backdrop()

    struct Sample: Equatable {
        /// sRGB of the darkest and the lightest tenth of the blurred picture: a window covers a
        /// good part of the screen, so a few small dark or bright spots don't decide.
        var dark, light: [Double]
        var darkest: Contrast.RGB { (dark[0], dark[1], dark[2]) }
        var lightest: Contrast.RGB { (light[0], light[1], light[2]) }
    }

    @Published private(set) var sample: Sample?
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "Backdrop", qos: .utility)

    private init() {
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter
        observers = [
            nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() },
            ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() },
        ]
        refresh()
    }

    func refresh() {
        guard let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            sample = nil
            return
        }
        let size = screen.frame.size
        queue.async { [weak self] in
            let s = Self.read(url, screen: size)
            DispatchQueue.main.async { if self?.sample != s { self?.sample = s } }
        }
    }

    /// The picture scaled to fill the screen (as macOS shows it by default), blurred by the
    /// smaller of the two see-through radii (Light, 44 pt) and sorted by luminance.
    static func read(_ url: URL, screen: CGSize) -> Sample? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let guarded = ["Desktop", "Documents", "Downloads"].map { home + "/" + $0 + "/" }
        let path = url.standardizedFileURL.path
        guard !guarded.contains(where: { path.hasPrefix($0) }),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) == 1,
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 256] as CFDictionary),
              screen.width > 0, screen.height > 0 else { return nil }
        let w = 96, h = max(1, Int((Double(w) * screen.height / screen.width).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let iw = Double(image.width), ih = Double(image.height)
        let scale = max(Double(w) / iw, Double(h) / ih)
        let rect = CGRect(x: (Double(w) - iw * scale) / 2, y: (Double(h) - ih * scale) / 2, width: iw * scale, height: ih * scale)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: 4 * w * h)
        var rgb = [[Double]](repeating: [0, 0, 0], count: w * h)
        for i in 0..<(w * h) { rgb[i] = (0..<3).map { Double(px[4 * i + $0]) / 255 } }
        // Two passes of a separable box blur approximate the window server's Gaussian.
        let r = max(1, Int((44 / screen.width * Double(w)).rounded()))
        for _ in 0..<2 { rgb = blur(rgb, w: w, h: h, r: r) }
        let sorted = rgb.sorted { Contrast.luminance($0[0], $0[1], $0[2]) < Contrast.luminance($1[0], $1[1], $1[2]) }
        return Sample(dark: sorted[sorted.count / 10], light: sorted[sorted.count * 9 / 10])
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

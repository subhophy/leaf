import AppKit

/// Scratch probe (not for main): `-LeafPocketProbe <file>` dumps every window's view tree
/// (class, frame in window coordinates, hidden, alpha, layer mask) a few seconds after launch
/// and again every few seconds, so the views drawn under the title bar can be identified.
@MainActor
enum PocketProbe {
    static func startIfRequested() {
        guard let path = UserDefaults.standard.string(forKey: "LeafPocketProbe") else { return }
        let url = URL(fileURLWithPath: path)
        Task {
            for round in 0..<60 {
                try? await Task.sleep(for: .seconds(5))
                var out = "round \(round)\n"
                for w in NSApp.windows where w.isVisible {
                    out += "WINDOW \(w.title) frame=\(w.frame) layout=\(w.contentLayoutRect)\n"
                    if let root = w.contentView?.superview { dump(root, w, 0, &out) }
                }
                try? out.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    private static func dump(_ v: NSView, _ w: NSWindow, _ depth: Int, _ out: inout String) {
        let f = v.convert(v.bounds, to: nil)
        let layer = v.layer
        out += String(repeating: "  ", count: depth)
            + "\(type(of: v)) frame=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width))x\(Int(f.height))"
            + (v.isHidden ? " HIDDEN" : "")
            + (v.alphaValue < 1 ? " alpha=\(v.alphaValue)" : "")
            + (layer?.mask != nil ? " MASK" : "")
            + ((layer?.opacity ?? 1) < 1 ? " opacity=\(layer!.opacity)" : "")
            + "\n"
        for s in v.subviews { dump(s, w, depth + 1, &out) }
    }
}

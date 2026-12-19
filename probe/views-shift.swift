// Pixel check of a Leaf bench "views" run: how far the editor's text moves on screen in a
// screen recording, around each view change. Usage:
//   swift shift.swift <recording.mov> <video-start-unix-seconds> <bench.json>
// For each change: the vertical shift (points) of the text at the top of the editor, per frame,
// against the last frame before the change, found by the best match (mean absolute difference)
// of the gutter and the start of the lines.
import AVFoundation
import AppKit

let args = CommandLine.arguments
let url = URL(fileURLWithPath: args[1]), start = Double(args[2])!
let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[3]))) as! [String: Any]
let views = json["views"] as! [String: Any]

// Every frame, grey, with its time.
let asset = AVURLAsset(url: url)
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out); reader.startReading()
// Only the part of the screen the checks look at (all changes' areas, with room to shift).
let screenW = NSScreen.screens.first!.frame.width
let scale = Double(track.naturalSize.width) / screenW
let rects = views.values.compactMap { ($0 as? [String: Any])?["editor_on_screen"] as? [Double] }
let cx0 = Int(rects.map { $0[0] }.min()! * scale), cx1 = Int(rects.map { $0[0] + min(260, $0[2]) }.max()! * scale)
let cy0 = max(0, Int(rects.map { $0[1] }.min()! * scale)), cy1 = Int((rects.map { $0[1] }.max()! + 30 + 160 + 70) * scale)
let times = views.values.compactMap { ($0 as? [String: Any])?["unix_s"] as? Double }.map { $0 - start }
var frames: [(t: Double, w: Int, h: Int, px: [UInt8])] = []
while let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), row = CVPixelBufferGetBytesPerRow(pb)
    let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    let x1 = min(cx1, w), y1 = min(cy1, h), cw = x1 - cx0, ch = y1 - cy0
    let ft = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    // Only frames around a change.
    guard times.contains(where: { ft > $0 - 2.0 && ft < $0 + 1.5 }) else { CVPixelBufferUnlockBaseAddress(pb, .readOnly); continue }
    var g = [UInt8](repeating: 0, count: cw * ch)
    for y in 0..<ch { for x in 0..<cw { let p = base + (y + cy0) * row + 4 * (x + cx0); g[y * cw + x] = UInt8((Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4) } }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    frames.append((ft, cw, ch, g))
}
print("first frame s", frames.first?.t ?? -1, "frames kept", frames.count, "crop", frames.first?.w ?? 0, "x", frames.first?.h ?? 0, "scale", scale)

func shift(_ a: [UInt8], _ b: [UInt8], w: Int, x0: Int, x1: Int, y0: Int, y1: Int, range: Int) -> (Int, Double) {
    var best = (0, Double.infinity)
    for d in -range...range {
        var sum = 0, n = 0
        for y in stride(from: y0, to: y1, by: 1) {
            let yb = y + d
            for x in stride(from: x0, to: x1, by: 2) { sum += abs(Int(a[y * w + x]) - Int(b[yb * w + x])); n += 1 }
        }
        let m = Double(sum) / Double(n)
        if m < best.1 { best = (d, m) }
    }
    return best
}

for key in views.keys.sorted() {
    guard let v = views[key] as? [String: Any], let t = v["unix_s"] as? Double, let r = v["editor_on_screen"] as? [Double] else { continue }
    let tc = t - start
    guard let bi = frames.lastIndex(where: { $0.t < tc - 0.35 }) else { print(key, "before the recording"); continue }
    let base = frames[bi], w = base.w
    let range = Int(60 * scale)
    let x0 = Int(r[0] * scale) - cx0, x1 = min(w, Int((r[0] + min(260, r[2])) * scale) - cx0)
    let y0 = max(range, Int((r[1] + 30) * scale) - cy0), y1 = min(base.h - range, Int((r[1] + 30 + 160) * scale) - cy0)
    var seq: [String] = [], maxShift = 0.0, last = 0.0
    for f in frames[(bi + 1)...] where f.t <= tc + 1.4 {
        let (d, err) = shift(base.px, f.px, w: w, x0: x0, x1: x1, y0: y0, y1: y1, range: range)
        let pts = Double(d) / scale
        maxShift = max(maxShift, abs(pts)); last = pts
        seq.append(String(format: "%.0f:%.1f(%.0f)", (f.t - tc) * 1000, pts, err))
    }
    print(key, "max", maxShift, "end", last, "|", seq.joined(separator: " "))
}

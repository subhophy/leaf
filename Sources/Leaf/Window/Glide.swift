import AppKit

/// Places across the window that glide after where they should be. They are there while that moves
/// along with the window, a pane or a divider; but when it jumps, they follow on the panes' own
/// spring (`PaneSlide`), from where and as fast as they are, so a new jump mid-way bends their
/// path rather than breaking it. Time on it goes by when each frame shows, not by when it was made
/// (which varies with what else the frame did), and at most a frame's worth a frame, so a busy
/// frame slows the glide rather than skipping it. None under Reduce Motion. While the sidebar comes or
/// goes, which the system moves its own way, they go as far along as it is, so all arrive together.
@MainActor final class Glide {
    /// Asks for the next frame of a glide: whoever places by it then calls `follow` again.
    private let onFrame: @MainActor () -> Void
    private var goals: [CGFloat] = [], springs: [Spring] = [], time: CFTimeInterval?
    /// Going along with the sidebar: from where, to where, and how far along that was then.
    private var paced: (from: [CGFloat], to: [CGFloat], at: CGFloat)?
    /// How far along the sidebar was last, and since when: one that stops short of its end is no longer followed.
    private var lastPace: (pace: CGFloat, since: CFTimeInterval)?
    private var ticker: Ticker?
    /// When the frame being made will show, as the ticker says; nil until its first.
    private var frameTime: CFTimeInterval?
    init(onFrame: @escaping @MainActor () -> Void) { self.onFrame = onFrame }

    /// Where the places are now on their way to `goals`: there, or gliding (which starts only if
    /// `glides`, for a goal that moves by more than `jump` at once), with the frames of `view`'s screen;
    /// at the sidebar's `pace` while that comes or goes (`LeafSplitView.pace`). `rides`: the goals move with an edge
    /// that is dragged, however fast, and the places with them, in the same step; what glides then keeps its distance.
    func follow(_ goals: [CGFloat], on view: NSView, glides: Bool = true, jump: CGFloat = 12, pace: CGFloat? = nil,
                rides: Bool = false) -> [CGFloat] {
        defer { self.goals = goals }
        if rides {
            guard ticker != nil else { return goals }
            for i in springs.indices { springs[i].x += goals[i] - self.goals[i] }
        }
        if ticker == nil {
            guard glides, zip(goals, self.goals).contains(where: { abs($0 - $1) > jump }),
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return goals }
            springs = self.goals.map { Spring(x: $0) }
            // The frame being made, the first, already moves: the click has waited long enough for it.
            if pace == nil { springs = zip(springs, goals).map { $0.step(to: $1, Self.frame(on: view)) } }
            let t = Ticker()
            t.onFrame = { [weak self] link in
                if self?.time == nil { self?.time = link.targetTimestamp - link.duration }
                self?.frameTime = link.targetTimestamp
                self?.onFrame()
            }
            t.start(on: view)
            ticker = t
        }
        // A change of view on the way counts the sidebar's way anew: these go on from where they are.
        let restarts = (pace ?? 1) < (lastPace?.pace ?? 0)
        if let now = frameTime, lastPace?.pace != pace { lastPace = pace.map { ($0, now) } }
        let stopped = (lastPace?.pace ?? 0) > 0 && (frameTime ?? 0) - (lastPace?.since ?? .infinity) > 0.05
        if let pace, pace < 1 || paced != nil, !stopped {
            if paced?.to != goals || restarts { paced = (springs.map(\.x), goals, min(pace, 0.99)) }
            guard let paced, pace < 1 else { stop(); return goals }
            let along = max((pace - paced.at) / (1 - paced.at), 0)
            springs = zip(paced.from, goals).map { Spring(x: $0 + ($1 - $0) * along) }
            time = frameTime
            return springs.map(\.x)
        }
        paced = nil
        let dt = frameTime.map { now in CGFloat(min(now - (time ?? now), 1.0 / 30)) } ?? 0
        time = frameTime
        springs = zip(springs, goals).map { $0.step(to: $1, dt) }
        if zip(springs, goals).allSatisfy({ $0.rests(at: $1) }) { stop(); return goals }
        return springs.map(\.x)
    }

    /// How long a frame of `view`'s screen lasts.
    static func frame(on view: NSView) -> CFTimeInterval { 1 / Double(max(view.window?.screen?.maximumFramesPerSecond ?? 60, 1)) }

    /// Has the place `i` there at once: what stands there is new, and comes from nowhere.
    func jump(_ i: Int, to goal: CGFloat) {
        guard goals.indices.contains(i) else { return }
        goals[i] = goal
        if ticker != nil { springs[i] = Spring(x: goal) }
        paced = nil
    }

    func stop() {
        ticker?.stop()
        ticker = nil
        time = nil
        frameTime = nil
        paced = nil
        lastPace = nil
    }

    /// A critically damped spring at `x`, moving at `speed`, solved exactly over each step. Its distance from the goal
    /// is (off + push · t) e^-ωt, which passes the goal only if the two have different signs: when a new goal lies
    /// nearer than its speed carries it. It is slowed then to what just doesn't, so nothing ever swings back.
    private struct Spring {
        var x: CGFloat, speed: CGFloat = 0
        func step(to goal: CGFloat, _ dt: CGFloat) -> Spring {
            let w = PaneSlide.omega, k = exp(-w * dt), off = x - goal
            let push = off * (speed + w * off) > 0 ? speed + w * off : 0
            return Spring(x: goal + (off + push * dt) * k, speed: (push - w * (off + push * dt)) * k)
        }
        func rests(at goal: CGFloat) -> Bool { abs(x - goal) < 0.25 && abs(speed) < 4 }
    }
}

extension NSView {
    /// Draws what is in this view `dx` from its place, by its layer alone (clicks still go to its
    /// place, unless it moves them, as `TitlebarHost.Host` does). By the layer's sublayers: AppKit
    /// sets the layer's own transform back whenever it lays the title bar out, which dropped what
    /// glides there to its place mid-way; it leaves the sublayers' alone.
    /// Drawn at `scale` too, about the point `x` along its middle.
    func slideContent(_ dx: CGFloat, scale k: CGFloat = 1, about x: CGFloat = 0) {
        guard dx != 0 || k != 1 || layer != nil else { return }
        wantsLayer = true
        guard let layer else { return }
        // (A sublayer transform is about the layer's anchor.)
        let b = layer.bounds, a = CGPoint(x: b.minX + layer.anchorPoint.x * b.width, y: b.minY + layer.anchorPoint.y * b.height)
        let to = CATransform3DMakeAffineTransform(CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: dx + (1 - k) * (x - a.x),
                                                                    ty: (1 - k) * (b.midY - a.y)))
        guard !CATransform3DEqualToTransform(layer.sublayerTransform, to) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = to
        CATransaction.commit()
        if dx == 0, k == 1 { (self as? any TitlebarLayer)?.pointerMoved() }     // put down: what the pointer is over now
    }
}

import Foundation

/// The editor's Undo, by `TextOp`: each step takes back what you did, wherever others' changes have moved
/// it since. AppKit's own Undo remembers places in the text as it was, which a coauthor's typing makes wrong.
/// The window's `UndoManager` keeps the order, the names in the Edit menu, and steps of other kinds.
@MainActor
final class EditHistory {
    private final class Step {
        /// Takes the step back, in the text as the step left it.
        var back: TextOp
        /// What others changed since then and before the next step.
        var since = TextOp()
        init(_ back: TextOp) { self.back = back }
    }
    /// The manager owns the steps, and drops them.
    private struct Kept { weak var step: Step? }

    private var past: [Kept] = [], future: [Kept] = []
    /// The step that typing on goes into: where the text it brought is, and when it last grew.
    private var typing: (step: Step, range: Range<Int>, last: Date)?
    /// What taking a step back changes, while that is under way.
    private var playing: TextOp?

    private let manager: () -> UndoManager?
    /// Makes a change in the editor, which reports it to `made`.
    private let play: (TextOp) -> Void

    init(_ manager: @escaping () -> UndoManager?, play: @escaping (TextOp) -> Void) {
        self.manager = manager
        self.play = play
    }

    /// You replaced `old` units at `place` by `new`.
    func made(_ change: TextOp, at place: Int, old: Int, new: String) {
        if playing != nil { return playing!.append(change) }
        guard let manager = manager(), manager.isUndoRegistrationEnabled else { typing = nil; return }
        let end = place + new.utf16.count, now = Date()
        // Typing on, or taking back the last characters typed, without a pause or a new line.
        if let t = typing, place + old == t.range.upperBound, now.timeIntervalSince(t.last) < 1, !new.contains("\n") {
            settle(t.step, in: past)
            var back = change.undoing
            back.append(t.step.back)
            t.step.back = back
            typing = (t.step, min(place, t.range.lowerBound)..<end, now)
            return
        }
        let step = Step(change.undoing)
        typing = (step, place..<end, now)
        add(step, to: &past, manager)
        manager.setActionName("Typing")                       // until the caller names it
    }

    /// Someone else changed the text. Only the last steps are told: however many there are, this takes no time.
    func moved(by change: TextOp) {
        Self.last(&past)?.since.append(change)
        Self.last(&future)?.since.append(change)
        if let t = typing { typing!.range = change.moved(t.range.lowerBound)..<change.moved(t.range.upperBound) }
    }

    private static func last(_ list: inout [Kept]) -> Step? {
        while let last = list.last, last.step == nil { list.removeLast() }
        return list.last?.step
    }

    /// Fit the last step of `list` round what others changed since, and leave that to the step before it.
    private func settle(_ step: Step, in list: [Kept]) {
        guard !step.since.isEmpty else { return }
        let before: TextOp
        (step.back, before) = TextOp.transform(step.back, step.since)
        step.since = TextOp()
        list.last { $0.step != nil && $0.step !== step }?.step?.since.append(before)
    }

    /// What you type next is a step of its own.
    func close() { typing = nil }

    private func add(_ step: Step, to list: inout [Kept], _ manager: UndoManager) {
        list.append(Kept(step: step))
        manager.registerUndo(withTarget: self) { history in MainActor.assumeIsolated { history.take(back: step) } }
    }

    private func take(back step: Step) {
        guard let manager = manager() else { return }
        typing = nil
        settle(step, in: manager.isUndoing ? past : future)
        playing = TextOp()
        play(step.back.undoing(manager.isUndoing))
        let other = Step(playing!.undoing)
        playing = nil
        past.removeAll { $0.step === step || $0.step == nil }
        future.removeAll { $0.step === step || $0.step == nil }
        if manager.isUndoing { add(other, to: &future, manager) } else { add(other, to: &past, manager) }
    }
}

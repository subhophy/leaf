import Foundation

/// The editor's Undo, by `TextOp`: each step takes back what you did, wherever others' changes have moved
/// it since. AppKit's own Undo remembers places in the text as it was, which a coauthor's typing makes wrong.
/// The window's `UndoManager` keeps the order, the names in the Edit menu, and steps of other kinds.
@MainActor
final class EditHistory {
    private final class Step {
        /// Takes the step back; kept fitting the text as it is once the steps after it are taken back.
        var back: TextOp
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

    /// Someone else changed the text.
    func moved(by change: TextOp) {
        func pass(_ list: inout [Kept]) {
            list.removeAll { $0.step == nil }
            var change = change
            for kept in list.reversed() where !change.isEmpty {
                if let step = kept.step { (step.back, change) = TextOp.transform(step.back, change) }
            }
        }
        pass(&past)
        pass(&future)
        if let t = typing { typing!.range = change.moved(t.range.lowerBound)..<change.moved(t.range.upperBound) }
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
        playing = TextOp()
        play(step.back)
        let other = Step(playing!.undoing)
        playing = nil
        past.removeAll { $0.step === step || $0.step == nil }
        future.removeAll { $0.step === step || $0.step == nil }
        if manager.isUndoing { add(other, to: &future, manager) } else { add(other, to: &past, manager) }
    }
}

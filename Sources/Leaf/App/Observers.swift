import AppKit

/// Notification observers that last as long as their owner: they are removed when the set is
/// reset (`removeAll`) or dropped, so no owner has to keep and remove its own tokens.
final class Observers {
    private var tokens: [NSObjectProtocol] = []

    /// Runs `block` on the main thread for each `name` posted by `object` (any object if nil):
    /// through the main queue by default, or at once when `queue` is nil, for notifications that
    /// are posted on the main thread and must be handled before it goes on.
    func observe(_ name: Notification.Name, object: Any? = nil, queue: OperationQueue? = .main,
                 _ block: @escaping @MainActor (Notification) -> Void) {
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: queue) { n in
            MainActor.assumeIsolated { block(n) }
        })
    }

    func removeAll() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    deinit { removeAll() }
}

/// A display link on a view (macOS 14), calling back once per frame on the main thread.
@MainActor
final class Ticker: NSObject {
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

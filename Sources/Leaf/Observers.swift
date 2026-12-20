import Foundation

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

    var isEmpty: Bool { tokens.isEmpty }

    func removeAll() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    deinit { removeAll() }
}

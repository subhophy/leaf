import Foundation

/// Notification observers that last as long as their owner: they are removed when the set is
/// reset (`removeAll`) or dropped, so no owner has to keep and remove its own tokens.
final class Observers {
    private var tokens: [NSObjectProtocol] = []

    /// Runs `block` for each `name` posted by `object` (any object if nil), on `queue`: the main
    /// queue by default, or at once on the posting thread when nil.
    func observe(_ name: Notification.Name, object: Any? = nil, queue: OperationQueue? = .main,
                 _ block: @escaping @Sendable (Notification) -> Void) {
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: queue, using: block))
    }

    func removeAll() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
    }

    deinit { removeAll() }
}

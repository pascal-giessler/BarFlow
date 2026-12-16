import Foundation

/// Owns the tokens for one service's main-queue notifications.
@MainActor
final class NotificationObservations {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func observe(_ name: Notification.Name, in center: NotificationCenter = .default,
                 perform: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { perform() }
        }
        tokens.append((center, token))
    }

    isolated deinit { for (center, token) in tokens { center.removeObserver(token) } }
}

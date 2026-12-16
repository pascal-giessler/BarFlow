import ItemIdentity
import ItemImages

typealias ItemWatchEnvironment = WatchEnvironment

@MainActor
protocol ItemWatching: AnyObject {
    var onItemChanged: (ItemKey) -> Void { get set }
    func update(keys: Set<ItemKey>, environment: ItemWatchEnvironment)
    func suppress() async
}

/// Serialize environment and selection updates before starting a new sampling baseline.
@MainActor
final class WatchedItems: ItemWatching {
    private struct State: Equatable, Sendable {
        var keys: Set<ItemKey> = []
        var environment = WatchEnvironment()
    }

    private let watcher: ChangeWatcher<ContinuousClock>
    private var state = State()
    private let input: AsyncStream<State>.Continuation
    private let updates: Task<Void, Never>
    private var output: Task<Void, Never>?
    var onItemChanged: (ItemKey) -> Void = { _ in }

    init(capture: any ItemCapturing) {
        let watcher = ChangeWatcher(capture: capture)
        self.watcher = watcher
        let (stream, input) = AsyncStream<State>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.input = input
        updates = Task {
            for await state in stream {
                await watcher.updateEnvironment(state.environment)
                await watcher.setWatched(state.keys)
            }
        }
        output = Task { [weak self, events = watcher.events] in
            for await event in events {
                guard let self else { return }
                if case .changed(let key) = event, state.keys.contains(key), !state.environment.menuBarHidden {
                    coordinatorLog.info("Watched Menu bar item changed: \(key.description)")
                    onItemChanged(key)
                }
            }
        }
    }

    func update(keys: Set<ItemKey>, environment: WatchEnvironment) {
        let next = State(keys: keys, environment: environment)
        guard next != state else { return }
        state = next
        input.yield(next)
    }

    func suppress() async { await watcher.suppress(for: .seconds(2)) }

    isolated deinit {
        input.finish()
        updates.cancel()
        output?.cancel()
    }
}

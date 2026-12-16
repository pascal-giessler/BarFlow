import Foundation
import ItemIdentity

public enum ChangeEvent: Sendable, Equatable {
    case changed(ItemKey)
    case blinking(ItemKey)
    case stoppedBlinking(ItemKey)
}

/// One sampling clock for all opted-in Menu bar items. In blink detection mode ordinary changes
/// wait for the six-second classification window so a blinking item produces a single onset event.
public actor ChangeWatcher<C: Clock> where C.Duration == Duration {
    /// One consumer. Retain the newest 256 events if it falls behind.
    public nonisolated let events: AsyncStream<ChangeEvent>
    private let output: AsyncStream<ChangeEvent>.Continuation
    private let capture: any ItemCapturing
    private let clock: C
    private let origin: C.Instant
    private let power: @Sendable () -> WatchPowerState
    private let threshold: Int
    private var mode: WatchMode = .changes
    private var environment = WatchEnvironment()
    private var histories: [ItemKey: ChangeHistory] = [:]
    private var suppressedUntil: C.Instant?
    private var timer: Task<Void, Never>?
    private var sampling = false
    private var generation: UInt64 = 0

    public init(capture: any ItemCapturing, clock: C = ContinuousClock(),
                powerState: @escaping @Sendable () -> WatchPowerState = WatchPowerState.current,
                hammingThreshold: Int = 8) {
        precondition((0...64).contains(hammingThreshold))
        self.capture = capture
        self.clock = clock
        origin = clock.now
        power = powerState
        threshold = hammingThreshold
        (events, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        timer?.cancel()
        output.finish()
    }

    public func setWatched(_ keys: Set<ItemKey>) {
        let previous = Set(histories.keys)
        guard previous != keys else { return }
        for key in previous.subtracting(keys) {
            reset(key)
            histories.removeValue(forKey: key)
        }
        for key in keys.subtracting(previous) { histories[key] = ChangeHistory() }
        reschedule()
    }

    public func setMode(_ mode: WatchMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        resetAll()
        reschedule()
    }

    public func updateEnvironment(_ next: WatchEnvironment) {
        let resetNeeded = next.requiresNewBaseline(comparedTo: environment)
        environment = next
        if resetNeeded {
            resetAll()
            reschedule()
        }
    }

    public func suppress(for duration: Duration = .seconds(2)) {
        guard duration > .zero else { return }
        let deadline = clock.now.advanced(by: duration)
        suppressedUntil = max(suppressedUntil ?? deadline, deadline)
        resetAll()
        reschedule()
    }

    private func reset(_ key: ItemKey) {
        if histories[key]?.blinking == true { output.yield(.stoppedBlinking(key)) }
        histories[key] = ChangeHistory()
    }

    private func resetAll() {
        for key in histories.keys { reset(key) }
    }

    private func reschedule() {
        generation &+= 1
        timer?.cancel()
        timer = nil
        if !sampling { schedule(at: clock.now) }
    }

    private func schedule(at deadline: C.Instant, interval: Duration? = nil) {
        guard !histories.isEmpty, !environment.paused else { return }
        let wake = max(deadline, suppressedUntil ?? deadline)
        let tolerance = (interval ?? mode.interval(on: power())) / 10
        timer = Task { [weak self, clock, generation] in
            do {
                try await clock.sleep(until: wake, tolerance: tolerance)
                try Task.checkCancellation()
                await self?.sample(generation: generation)
            } catch { return }
        }
    }

    private func sample(generation expected: UInt64) async {
        guard generation == expected else { return }
        timer = nil
        sampling = true
        let start = clock.now
        let keys = Array(histories.keys)
        for key in keys {
            let image = await capture.capture(for: key)
            guard expected == generation else { break }
            guard let image, let hashes = ImageHashes(image) else {
                reset(key)
                continue
            }
            let signals = histories[key]?.record(hashes, at: origin.duration(to: clock.now),
                                                 mode: mode, threshold: threshold) ?? []
            for signal in signals {
                switch signal {
                case .changed: output.yield(.changed(key))
                case .blinking: output.yield(.blinking(key))
                case .stoppedBlinking: output.yield(.stoppedBlinking(key))
                }
            }
        }
        sampling = false
        let interval = mode.interval(on: power())
        let next = start.advanced(by: interval)
        let now = clock.now
        // A slow capture round can miss its deadline. Start the next round once;
        // never queue a separate sample for each missed tick.
        schedule(at: expected == generation ? max(next, now) : now, interval: interval)
    }
}

/// Schedule against monotonic time. The returned closure cancels that deadline.
@MainActor
protocol PeekClock {
    var now: ContinuousClock.Instant { get }
    func schedule(at deadline: ContinuousClock.Instant, fire: @escaping @MainActor () -> Void) -> () -> Void
}

struct ContinuousPeekClock: PeekClock {
    var now: ContinuousClock.Instant { .now }

    func schedule(at deadline: ContinuousClock.Instant, fire: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task {
            try await ContinuousClock().sleep(until: deadline)
            try Task.checkCancellation()
            fire()
        }
        return { task.cancel() }
    }
}

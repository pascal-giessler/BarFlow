import Foundation

public struct SchedulerPowerState: Equatable, Sendable {
    public var onBattery = false
    public var lowPowerMode = false
    public var thermalState: ProcessInfo.ThermalState = .nominal
    public var displayAsleep = false
    public var screenLocked = false

    public init() {}

    var isPaused: Bool { displayAsleep || screenLocked }

    /// Take the strongest constraint once, even when several power signals overlap.
    var intervalMultiplier: Double {
        switch thermalState {
        case .critical: return 8
        case .serious: return 4
        default: return lowPowerMode ? 4 : (onBattery || thermalState == .fair ? 2 : 1)
        }
    }
}

/// A visible permission ask needs prompt feedback while the user is in System Settings.
public enum JobCadence: Sendable { case powerAdjusted, visiblePermissionAsk }

@MainActor
public protocol PeriodicScheduling: AnyObject {
    func schedule(every seconds: TimeInterval, cadence: JobCadence, _ job: @escaping @MainActor () -> Void) -> UUID
    func cancel(_ id: UUID)
}

@MainActor
protocol SchedulerTimer: AnyObject {
    func arm(after seconds: TimeInterval, leeway: TimeInterval, fire: @escaping @MainActor () -> Void)
    func disarm()
}

@MainActor
private final class DispatchSchedulerTimer: SchedulerTimer {
    private let source: any DispatchSourceTimer = DispatchSource.makeTimerSource(queue: .main)

    init() {
        disarm()
        source.activate()
    }

    func arm(after seconds: TimeInterval, leeway: TimeInterval, fire: @escaping @MainActor () -> Void) {
        // Pass a plain block, never the @MainActor closure itself: converting an isolated
        // closure to a dispatch block crashed in _Block_copy on macOS 26 (SIGBUS on Allow).
        // The source fires on the main queue, so assuming main-actor isolation holds.
        source.setEventHandler { MainActor.assumeIsolated { fire() } }
        source.schedule(deadline: .now() + seconds, leeway: .nanoseconds(Int((leeway * 1e9).rounded(.up))))
    }

    func disarm() { source.schedule(deadline: .distantFuture) }
    isolated deinit { source.cancel() }
}

/// Share one instance across periodic jobs. Deadlines use monotonic time and missed periods never accumulate.
@MainActor
public final class CoalescedScheduler: PeriodicScheduling {
    private struct Job {
        var anchor: TimeInterval
        let interval: TimeInterval
        let perform: @MainActor () -> Void
        let cadence: JobCadence

        func period(_ power: SchedulerPowerState) -> TimeInterval {
            cadence == .visiblePermissionAsk ? interval : interval * power.intervalMultiplier
        }

        func deadline(_ power: SchedulerPowerState) -> TimeInterval { anchor + period(power) }
    }

    private let timer: any SchedulerTimer
    private let now: () -> TimeInterval
    private var power: SchedulerPowerState
    private var jobs: [UUID: Job] = [:]
    private var powerMonitor: SchedulerPowerMonitor?

    public convenience init() {
        let monitor = SchedulerPowerMonitor()
        self.init(timer: DispatchSchedulerTimer(), now: { ProcessInfo.processInfo.systemUptime }, power: monitor.state)
        powerMonitor = monitor
        monitor.changed = { [weak self] in self?.setPowerState($0) }
    }

    /// The real dispatch timer with a fixed power state, for tests that must not depend on
    /// whether this Mac's display is asleep or its screen locked.
    convenience init(realTimerWith power: SchedulerPowerState) {
        self.init(timer: DispatchSchedulerTimer(), now: { ProcessInfo.processInfo.systemUptime }, power: power)
    }

    init(timer: any SchedulerTimer, now: @escaping () -> TimeInterval, power: SchedulerPowerState) {
        self.timer = timer
        self.now = now
        self.power = power
    }

    public func schedule(every seconds: TimeInterval, cadence: JobCadence = .powerAdjusted,
                         _ job: @escaping @MainActor () -> Void) -> UUID {
        precondition(seconds.isFinite && seconds > 0)
        let id = UUID()
        jobs[id] = Job(anchor: now(), interval: seconds, perform: job, cadence: cadence)
        arm()
        return id
    }

    public func cancel(_ id: UUID) {
        jobs.removeValue(forKey: id)
        arm()
    }

    func setPowerState(_ state: SchedulerPowerState) {
        guard power != state else { return }
        if power.isPaused && !state.isPaused {
            let time = now()
            for id in jobs.keys { jobs[id]?.anchor = time }
        }
        power = state
        arm()
    }

    private func arm() {
        guard !power.isPaused, !jobs.isEmpty else {
            timer.disarm()
            return
        }
        let time = now()
        var firstDeadline = TimeInterval.infinity
        var latestWake = TimeInterval.infinity
        for job in jobs.values {
            let period = job.period(power)
            let deadline = job.anchor + period
            firstDeadline = min(firstDeadline, deadline)
            latestWake = min(latestWake, deadline + period * 0.1)
        }
        // A long-period job must also respect the tolerance of a nearby short-period job.
        let delay = max(0, firstDeadline - time)
        timer.arm(after: delay, leeway: latestWake - firstDeadline) { [weak self] in self?.fire() }
    }

    private func fire() {
        let time = now()
        for id in Array(jobs.keys) {
            // A preceding callback may cancel jobs, add one, or change power state.
            guard !power.isPaused, let job = jobs[id], job.deadline(power) <= time else { continue }
            jobs[id]?.anchor = time
            job.perform()
        }
        arm()
    }
}

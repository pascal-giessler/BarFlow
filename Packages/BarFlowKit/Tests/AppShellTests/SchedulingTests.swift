import AppKit
import Testing
@testable import AppShell

@MainActor
private final class FakeTimer: SchedulerTimer {
    var now: TimeInterval = 0
    var deadline: TimeInterval?
    var leeway: TimeInterval = 0
    var fire: (@MainActor () -> Void)?

    func arm(after seconds: TimeInterval, leeway: TimeInterval, fire: @escaping @MainActor () -> Void) {
        deadline = now + seconds
        self.leeway = leeway
        self.fire = fire
    }

    func disarm() {
        deadline = nil
        fire = nil
    }

    func advance(to time: TimeInterval) {
        now = time
        if let deadline, deadline <= time { fire?() }
    }

    func scheduler(power: SchedulerPowerState = .init()) -> CoalescedScheduler {
        CoalescedScheduler(timer: self, now: { self.now }, power: power)
    }
}

@MainActor
private final class FakeProbe: PermissionProbing {
    var value = PermissionGrants(accessibility: false, screenRecording: false)
    var reads = 0
    func grants() -> PermissionGrants {
        reads += 1
        return value
    }
}

@Suite @MainActor struct SchedulingTests {
    @Test func oneWakeServicesDueJobsAndPreservesFutureDeadlines() {
        let timer = FakeTimer()
        let scheduler = timer.scheduler()
        var calls: [Int] = []
        let fast = scheduler.schedule(every: 2) { calls.append(2) }
        let slow = scheduler.schedule(every: 4) { calls.append(4) }
        #expect(timer.deadline == 2 && timer.leeway >= 0.2)
        timer.advance(to: 2)
        #expect(calls == [2] && timer.deadline == 4)
        timer.advance(to: 4)
        #expect(calls.sorted() == [2, 2, 4])
        scheduler.cancel(fast)
        #expect(timer.deadline == 8)
        timer.advance(to: 80)
        #expect(calls.count == 4 && timer.deadline == 84)
        scheduler.cancel(slow)
        #expect(timer.deadline == nil)
    }

    @Test func longJobCannotDelayANearbyPermissionPoll() {
        let timer = FakeTimer()
        let scheduler = timer.scheduler()
        _ = scheduler.schedule(every: 100) {}
        timer.advance(to: 99.25)
        _ = scheduler.schedule(every: 1, cadence: .visiblePermissionAsk) {}
        #expect(timer.deadline == 100)
        #expect(abs(timer.leeway - 0.35) < 0.000001)
    }

    @Test func batteryLowPowerAndThermalChangesRescheduleFromLastRun() {
        let timer = FakeTimer()
        let scheduler = timer.scheduler()
        let id = scheduler.schedule(every: 10) {}
        var power = SchedulerPowerState()
        timer.advance(to: 5)
        power.onBattery = true
        scheduler.setPowerState(power)
        #expect(timer.deadline == 20 && timer.leeway >= 2)
        power.lowPowerMode = true
        scheduler.setPowerState(power)
        #expect(timer.deadline == 40)
        power.thermalState = .critical
        scheduler.setPowerState(power)
        #expect(timer.deadline == 80)
        power.lowPowerMode = false
        power.onBattery = false
        power.thermalState = .serious
        scheduler.setPowerState(power)
        #expect(timer.deadline == 40)
        power.thermalState = .fair
        scheduler.setPowerState(power)
        #expect(timer.deadline == 20)
        scheduler.setPowerState(.init())
        #expect(timer.deadline == 10)
        scheduler.cancel(id)
    }

    @Test func sleepAndLockPauseIndependentlyAndWakeWithoutCatchUp() {
        let timer = FakeTimer()
        let scheduler = timer.scheduler()
        var calls = 0
        _ = scheduler.schedule(every: 3) { calls += 1 }
        var state = SchedulerPowerState()
        state.displayAsleep = true
        scheduler.setPowerState(state)
        #expect(timer.deadline == nil)
        state.screenLocked = true
        scheduler.setPowerState(state)
        state.displayAsleep = false
        scheduler.setPowerState(state)
        #expect(timer.deadline == nil)
        timer.advance(to: 900)
        #expect(calls == 0)
        state.screenLocked = false
        scheduler.setPowerState(state)
        #expect(timer.deadline == 903)
        timer.advance(to: 903)
        #expect(calls == 1)
    }

    @Test func launchAndChangesAreLoggedEvenWithTheAskClosed() {
        let timer = FakeTimer(), probe = FakeProbe(), center = NotificationCenter()
        let monitor = PermissionMonitor(scheduler: timer.scheduler(), probe: probe, activationCenter: center)
        let info = LaunchInfo(version: "1.2", build: "3", path: "/My Apps/BarFlow.app", team: "TEST")
        var lines: [String] = []
        monitor.startDiagnostics(engine: "Engine26", info: info) { lines.append($0) }
        probe.value = PermissionGrants(accessibility: true, screenRecording: false)
        timer.advance(to: 5)
        monitor.beginWatching()
        probe.value = PermissionGrants(accessibility: true, screenRecording: true)
        timer.advance(to: 6)
        monitor.endWatching()
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        probe.value = PermissionGrants(accessibility: false, screenRecording: false)
        timer.advance(to: 10)
        #expect(lines == [
            "Launch version=1.2 build=3 path=/My Apps/BarFlow.app team=TEST engine=Engine26",
            "Permissions at launch Accessibility=false Screen Recording=false",
            "Permissions changed Accessibility=true Screen Recording=false",
            "Permissions changed Accessibility=true Screen Recording=true",
            "Permissions changed Accessibility=false Screen Recording=false",
        ])
    }

    @Test func permissionAskPollsOnlyWhileVisibleAndReportsTransitionsOnActivation() {
        let timer = FakeTimer()
        let probe = FakeProbe()
        let center = NotificationCenter()
        var power = SchedulerPowerState()
        power.lowPowerMode = true
        var changes: [PermissionGrants] = []
        let monitor = PermissionMonitor(scheduler: timer.scheduler(power: power), probe: probe, activationCenter: center) {
            changes.append($0)
        }
        let neither = probe.value
        let accessibility = PermissionGrants(accessibility: true, screenRecording: false)
        let both = PermissionGrants(accessibility: true, screenRecording: true)
        #expect(monitor.grants == neither && probe.reads == 1 && timer.deadline == nil)
        monitor.beginWatching()
        monitor.beginWatching()
        #expect(probe.reads == 2 && timer.deadline == 1)
        probe.value = accessibility
        timer.advance(to: 1)
        timer.advance(to: 2)
        #expect(probe.reads == 4 && changes == [accessibility])
        monitor.endWatching()
        monitor.endWatching()
        timer.advance(to: 100)
        #expect(probe.reads == 4 && timer.deadline == nil)
        probe.value = both
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(changes == [accessibility, both] && timer.deadline == nil)
        probe.value = neither
        monitor.beginWatching()
        #expect(monitor.grants == neither && changes == [accessibility, both, neither])
        #expect(timer.deadline == 101)
        monitor.endWatching()
    }
}

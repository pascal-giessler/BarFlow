import Foundation
import Testing
@testable import AppShell

/// The fake-timer tests never armed the real dispatch timer; this one does. It crashed on
/// the first permission watch (Allow on the first-launch card) before the handler fix.
@MainActor
@Suite struct RealSchedulerTimerTests {
    @Test func realTimerFiresAScheduledJob() async throws {
        // Awake and unlocked regardless of this Mac's state: the real scheduler pauses otherwise.
        let scheduler = CoalescedScheduler(realTimerWith: SchedulerPowerState())
        var fired = 0
        let id = scheduler.schedule(every: 0.05, cadence: .visiblePermissionAsk) { fired += 1 }
        defer { scheduler.cancel(id) }
        let deadline = Date.now.addingTimeInterval(2)
        while fired < 2 && Date.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(fired >= 2)
    }
}

import CoreGraphics
import Foundation
import ItemIdentity
import Synchronization
import Testing
@testable import ItemImages

private final class FakeCapture: ItemCapturing {
    let pixels: Mutex<CGImage?>
    let keys = Mutex<[ItemKey]>([])

    init(_ initial: CGImage) { pixels = Mutex(initial) }

    func capture(for key: ItemKey) async -> CGImage? {
        keys.withLock { $0.append(key) }
        return pixels.withLock { $0 }
    }
}

@Suite struct ChangeWatcherTests {
    let key = ItemKey.app("test.watched")

    @Test func oneAlarmPollsOnlyWatchedItemsAndTracksPower() async throws {
        let clock = ManualClock()
        let power = Mutex(WatchPowerState.externalPower)
        let capture = FakeCapture(try picture(15))
        let watcher = ChangeWatcher(capture: capture, clock: clock, powerState: { power.withLock { $0 } })
        let second = ItemKey.app("test.second")
        await watcher.setWatched([key, second])
        clock.fire(try await clock.nextAlarm())
        for interval in [Duration.seconds(1), .seconds(2), .seconds(5)] {
            let alarm = try await clock.nextAlarm()
            #expect(clock.now.duration(to: alarm.deadline) == interval)
            #expect(alarm.tolerance == interval / 10)
            #expect(capture.keys.withLock { Set($0) } == [key, second])
            #expect(capture.keys.withLock { $0.count } == 2)
            capture.keys.withLock { $0.removeAll() }
            power.withLock { $0 = interval == .seconds(1) ? .battery : .constrained }
            clock.fire(alarm)
        }
        _ = try await clock.nextAlarm()
        await watcher.setWatched([second])
        capture.keys.withLock { $0.removeAll() }
        clock.fire(try await clock.nextAlarm())
        _ = try await clock.nextAlarm()
        #expect(capture.keys.withLock { $0 } == [second])
        await watcher.setWatched([])
    }

    @Test func blinkEventsAndReturnToStable() async throws {
        let clock = ManualClock()
        let light = try picture(0x0F0F_0F0F_0F0F_0F0F)
        let dark = try picture(0xF0F0_F0F0_F0F0_F0F0)
        let capture = FakeCapture(light)
        let events: AsyncStream<ChangeEvent>
        do {
            let watcher = ChangeWatcher(capture: capture, clock: clock, powerState: { .externalPower })
            events = watcher.events
            await watcher.setMode(.blinkDetection)
            await watcher.setWatched([key])
            var alarm = try await clock.nextAlarm()
            for pixels in [light, dark, light, dark] + Array(repeating: dark, count: 26) {
                capture.pixels.withLock { $0 = pixels }
                clock.fire(alarm)
                alarm = try await clock.nextAlarm()
                #expect(clock.now.duration(to: alarm.deadline) == .milliseconds(250))
                #expect(alarm.tolerance == .milliseconds(25))
            }
            await watcher.setWatched([])
        }
        var received: [ChangeEvent] = []
        for await event in events { received.append(event) }
        #expect(received == [.blinking(key), .stoppedBlinking(key)])
    }

    @Test func resetsOnAppearanceWallpaperDisplayAndAfterMovesOrUnavailablePixels() async throws {
        let clock = ManualClock()
        let light = try picture(0x0F0F_0F0F_0F0F_0F0F)
        let dark = try picture(0xF0F0_F0F0_F0F0_F0F0)
        let capture = FakeCapture(light)
        let events: AsyncStream<ChangeEvent>
        do {
            let watcher = ChangeWatcher(capture: capture, clock: clock, powerState: { .externalPower })
            events = watcher.events
            await watcher.setWatched([key])
            clock.fire(try await clock.nextAlarm())
            var pending = try await clock.nextAlarm()
            var environment = WatchEnvironment()
            for change in 0..<3 {
                switch change {
                case 0: environment.appearance.isDark = true
                case 1: environment.appearance.wallpaperRevision += 1
                default: environment.appearance.displayRevision += 1
                }
                capture.pixels.withLock { $0 = change == 1 ? light : dark }
                await watcher.updateEnvironment(environment)
                clock.fire(try await clock.nextAlarm())
                pending = try await clock.nextAlarm()
            }

            // After an unavailable sample, the first available capture is a new baseline.
            capture.pixels.withLock { $0 = nil }
            clock.fire(pending)
            pending = try await clock.nextAlarm()
            capture.pixels.withLock { $0 = light }
            clock.fire(pending)
            _ = try await clock.nextAlarm()

            await watcher.suppress()
            let resume = try await clock.nextAlarm()
            #expect(clock.now.duration(to: resume.deadline) == .seconds(2))
            capture.pixels.withLock { $0 = dark }
            clock.fire(resume)
            pending = try await clock.nextAlarm()
            capture.pixels.withLock { $0 = light }
            clock.fire(pending)
            _ = try await clock.nextAlarm()
            await watcher.setWatched([])
        }
        var received: [ChangeEvent] = []
        for await event in events { received.append(event) }
        #expect(received == [.changed(key)])
    }

    @Test func eachPauseReasonCancelsSamplingAndResumeTakesANewBaseline() async throws {
        for reason in [\WatchEnvironment.displayAsleep, \.locked, \.fullScreenSpace, \.menuBarHidden] {
            let clock = ManualClock()
            let capture = FakeCapture(try picture(1))
            let watcher = ChangeWatcher(capture: capture, clock: clock, powerState: { .externalPower })
            await watcher.setWatched([key])
            let old = try await clock.nextAlarm()
            var environment = WatchEnvironment()
            environment[keyPath: reason] = true
            await watcher.updateEnvironment(environment)
            clock.fire(old)
            environment[keyPath: reason] = false
            await watcher.updateEnvironment(environment)
            clock.fire(try await clock.nextAlarm())
            _ = try await clock.nextAlarm()
            #expect(capture.keys.withLock { $0 } == [key])
            await watcher.setWatched([])
        }
    }
}

private struct SuspendedCapture: ItemCapturing {
    let read: @Sendable () async -> CGImage?
    func capture(for key: ItemKey) async -> CGImage? { await read() }
}

extension ChangeWatcherTests {
    @Test func suppressingDuringCaptureDiscardsThosePixelsAndRebasesAfterTwoSeconds() async throws {
        let clock = ManualClock()
        let initial = try picture(0x0F0F_0F0F_0F0F_0F0F)
        let moved = try picture(0xF0F0_F0F0_F0F0_F0F0)
        let count = Mutex(0)
        let (entered, started) = AsyncStream<Void>.makeStream()
        let (gate, resume) = AsyncStream<Void>.makeStream()
        let source = SuspendedCapture {
            let index = count.withLock {
                $0 += 1
                return $0
            }
            if index == 2 {
                started.finish()
                for await _ in gate { break }
            }
            return index.isMultiple(of: 2) ? moved : initial
        }
        let events: AsyncStream<ChangeEvent>
        do {
            let watcher = ChangeWatcher(capture: source, clock: clock, powerState: { .externalPower })
            events = watcher.events
            await watcher.setWatched([key])
            clock.fire(try await clock.nextAlarm())
            clock.fire(try await clock.nextAlarm())
            for await _ in entered { break }
            await watcher.suppress()
            await watcher.suppress(for: .milliseconds(500))
            resume.finish()
            let afterMove = try await clock.nextAlarm()
            #expect(clock.now.duration(to: afterMove.deadline) == .seconds(2))
            #expect(count.withLock { $0 } == 2)
            clock.fire(afterMove)
            clock.fire(try await clock.nextAlarm())
            _ = try await clock.nextAlarm()
            await watcher.setWatched([])
        }
        var received: [ChangeEvent] = []
        for await event in events { received.append(event) }
        #expect(received == [.changed(key)])
    }
}

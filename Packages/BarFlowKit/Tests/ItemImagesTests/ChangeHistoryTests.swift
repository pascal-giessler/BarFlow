import Foundation
import Testing
@testable import ItemImages

@Suite struct ChangeHistoryTests {
    private let a: UInt64 = 0x0F0F_0F0F_0F0F_0F0F
    private let b: UInt64 = 0xF0F0_F0F0_F0F0_F0F0
    private let c: UInt64 = 0xAAAA_AAAA_AAAA_AAAA
    private let d: UInt64 = 0x5555_5555_5555_5555

    @Test func fuzzyAndExactHashes() throws {
        let first = try #require(ImageHashes(picture(a)))
        let copy = try #require(ImageHashes(picture(a)))
        let dim = try #require(ImageHashes(picture(a, brightness: 0.8)))
        let inverse = try #require(ImageHashes(picture(b)))
        #expect(first.exact == copy.exact)
        #expect(first.exact != dim.exact)
        #expect(first.distance(to: dim) == 0)
        #expect(first.distance(to: inverse) == 64)
    }

    @Test func hammingThresholdIsExclusiveAndSmallDriftsAccumulate() throws {
        let initial = try #require(ImageHashes(picture(a)))
        let one = try #require(ImageHashes(picture(a ^ 1)))
        let two = try #require(ImageHashes(picture(a ^ 3)))
        var history = ChangeHistory()
        #expect(history.record(initial, at: .zero, mode: .changes, threshold: 1).isEmpty)
        #expect(history.record(one, at: .seconds(1), mode: .changes, threshold: 1).isEmpty)
        #expect(history.record(two, at: .seconds(2), mode: .changes, threshold: 1) == [.changed])
        #expect(history.record(two, at: .seconds(3), mode: .changes, threshold: 1).isEmpty)
    }

    private func signals(_ masks: [UInt64], step: Duration = .milliseconds(250)) throws -> [[PictureChange]] {
        var history = ChangeHistory()
        return try masks.enumerated().map { index, mask in
            let hashes = try #require(ImageHashes(picture(mask)))
            return history.record(hashes, at: step * index, mode: .blinkDetection, threshold: 8)
        }
    }

    @Test func blinkRequiresThreeChangesAndTwoReturns() throws {
        #expect(try signals([a, b, a, b, a]) == [[], [], [], [.blinking], []])
        #expect(try signals([a, b, c, a, b]) == [[], [], [], [], [.blinking]])
        #expect(try signals([a, a, b, b, a, a]).allSatisfy(\.isEmpty))
        #expect(try signals([a, b, c, d, a, b]).allSatisfy(\.isEmpty))
    }

    @Test func endsBlinkOnceAndReportsOrdinaryChangesAfterSixSeconds() throws {
        let stopped = try signals([a, b, a, b] + Array(repeating: b, count: 8), step: .seconds(1))
        #expect(stopped.flatMap { $0 } == [.blinking, .stoppedBlinking])
        let ordinary = try signals([a] + Array(repeating: b, count: 9), step: .seconds(1))
        #expect(ordinary[7].isEmpty)
        #expect(ordinary[8] == [.changed])
        #expect(ordinary.flatMap { $0 } == [.changed])
        let slow = try signals([a, b, a, b], step: .seconds(4))
        #expect(!slow.flatMap { $0 }.contains(.blinking))
    }

    @Test func scheduleBacksOffInBothModes() {
        #expect(WatchMode.changes.interval(on: .externalPower) == .seconds(1))
        #expect(WatchMode.blinkDetection.interval(on: .externalPower) == .milliseconds(250))
        for mode in [WatchMode.changes, .blinkDetection] {
            #expect(mode.interval(on: .battery) == .seconds(2))
            #expect(mode.interval(on: .constrained) == .seconds(5))
        }
    }
}

extension ChangeHistoryTests {
    @Test func baselineDependsOnAppearanceAndWhetherSamplingIsPaused() {
        let active = WatchEnvironment()
        #expect(!active.requiresNewBaseline(comparedTo: active))
        var environment = active
        environment.appearance.isDark = true
        #expect(environment.requiresNewBaseline(comparedTo: active))
        environment = active
        environment.appearance.wallpaperRevision = 1
        #expect(environment.requiresNewBaseline(comparedTo: active))
        environment = active
        environment.appearance.displayRevision = 1
        #expect(environment.requiresNewBaseline(comparedTo: active))
        environment = active
        environment.locked = true
        #expect(environment.requiresNewBaseline(comparedTo: active))
        var stillPaused = environment
        stillPaused.displayAsleep = true
        #expect(!stillPaused.requiresNewBaseline(comparedTo: environment))
        #expect(active.requiresNewBaseline(comparedTo: stillPaused))
    }
}

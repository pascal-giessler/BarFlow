import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import ItemImages

func picture(_ mask: UInt64, width: Int = 8, height: Int = 8, brightness: CGFloat = 1) throws -> CGImage {
    let context = try #require(ItemPixels.rgba(width: width, height: height))
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(gray: brightness, alpha: 1)
    for bit in 0..<64 where mask & (1 << bit) != 0 {
        context.fill(CGRect(x: (bit % 8) * width / 8, y: (bit / 8) * height / 8,
                            width: width / 8, height: height / 8))
    }
    return try #require(context.makeImage())
}

func item(_ key: ItemKey = .app("test.item"), zone: Zone = .visible, isRunning: Bool = true) -> MenuBarItem {
    MenuBarItem(key: key, appName: "Example", title: nil, frame: CGRect(x: 50, y: 0, width: 20, height: 24),
                zone: zone, isRunning: isRunning)
}

/// Each sleep registers an alarm. The test explicitly fires it and can inspect the next deadline
/// to know that the entire preceding sampling round has finished.
final class ManualClock: Clock, Sendable {
    typealias Instant = ContinuousClock.Instant
    let minimumResolution = Duration.nanoseconds(1)

    struct Alarm: Sendable {
        let deadline: Instant
        let tolerance: Duration?
        let signal: AsyncStream<Void>.Continuation
    }
    private let time = Mutex(ContinuousClock.now)
    private let alarms = Mutex<[Alarm]>([])
    var now: Instant { time.withLock { $0 } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let (stream, signal) = AsyncStream<Void>.makeStream()
        alarms.withLock { $0.append(Alarm(deadline: deadline, tolerance: tolerance, signal: signal)) }
        for await _ in stream { break }
        try Task.checkCancellation()
    }

    func nextAlarm() async throws -> Alarm {
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < limit {
            if let alarm = alarms.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { return alarm }
            await Task.yield()
        }
        throw ClockError.missingAlarm
    }

    func fire(_ alarm: Alarm) {
        time.withLock { $0 = max($0, alarm.deadline) }
        alarm.signal.finish()
    }

    private enum ClockError: Error { case missingAlarm }
}

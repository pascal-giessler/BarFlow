import Foundation

enum PictureChange: Equatable {
    case changed, blinking, stoppedBlinking
}

private struct BlinkHistory {
    struct Sample {
        let time: Duration
        let image: ImageHashes
        let changed: Bool
    }

    static let window = Duration.seconds(6)
    var samples: [Sample] = []
    var pendingChanges: [Duration] = []
    var blinking = false

    mutating func record(_ sample: Sample) -> [PictureChange] {
        let cutoff = sample.time - Self.window
        // Keep one predecessor to identify the transition entering the six-second window.
        if let first = samples.firstIndex(where: { $0.time >= cutoff }) {
            samples.removeFirst(max(0, first - 1))
        } else if let last = samples.last {
            samples = [last]
        }
        samples.append(sample)

        var events: [PictureChange] = []
        while let first = pendingChanges.first, first < cutoff {
            events.append(.changed)
            pendingChanges.removeFirst()
        }

        if let onset = blinkOnset() {
            if !blinking {
                events.append(contentsOf: pendingChanges.prefix { $0 < onset }.map { _ in .changed })
                events.append(.blinking)
            }
            blinking = true
            pendingChanges.removeAll(keepingCapacity: true)
            return events
        }

        if blinking { events.append(.stoppedBlinking) }
        blinking = false
        if sample.changed { pendingChanges.append(sample.time) }
        return events
    }

    private func blinkOnset() -> Duration? {
        // Find the longest suffix that uses at most three exact images.
        var seen = Set<ImageHashes.Exact>()
        var start = samples.endIndex
        for index in samples.indices.reversed() {
            seen.insert(samples[index].image.exact)
            if seen.count > 3 { break }
            start = index
        }

        seen = [samples[start].image.exact]
        var changes = 0
        var returns = 0
        var onset: Duration?
        for sample in samples[(start + 1)...] {
            if sample.changed {
                if onset == nil { onset = sample.time }
                changes += 1
                if seen.contains(sample.image.exact) { returns += 1 }
            }
            seen.insert(sample.image.exact)
        }
        return changes >= 3 && returns >= 2 ? onset : nil
    }
}

struct ChangeHistory {
    private var reference: ImageHashes?
    private var blink = BlinkHistory()
    var blinking: Bool { blink.blinking }

    mutating func record(_ image: ImageHashes, at time: Duration, mode: WatchMode, threshold: Int) -> [PictureChange] {
        let changed = reference.map { $0.distance(to: image) > threshold } ?? false
        if reference == nil || changed { reference = image }
        if mode == .changes { return changed ? [.changed] : [] }
        return blink.record(.init(time: time, image: image, changed: changed))
    }
}

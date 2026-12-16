import Foundation
import SwiftUI
import Testing
@testable import Shelf

@Suite struct IslandMotionTests {
    private let body = CGRect(x: 16, y: 33, width: 476, height: 88)

    private func sample(_ motion: IslandMotion, _ t: CGFloat, opening: Bool = true) -> IslandMotion.Frame {
        motion.frame(at: t, opening: opening, body: body, anchor: body.midX, notch: 180)
    }

    @Test(arguments: IslandMotion.allCases)
    func endpointsAndReverseUseTheSamePath(_ motion: IslandMotion) {
        let start = sample(motion, 0)
        let end = sample(motion, 1)
        #expect(end.bounds == body)
        #expect(end.ringOpacity == 0 && end.opacity == 1)
        #expect(start != end)
        switch motion {
        case .liquid:
            #expect(start.dropProgress == 0 && end.dropProgress == 1)
        case .morph:
            #expect(start.bounds.midX == body.midX)
            #expect(start.bounds.maxY <= body.minY && start.bounds.width < 180)
            #expect(start.radius == start.bounds.height / 2)
        case .spring, .ripple:
            #expect(start.bounds.isEmpty && start.bounds.midX == body.midX)
        case .unfold:
            #expect(start.bounds.width == body.width && start.bounds.height == 0)
        case .fade:
            #expect(start.bounds == body && start.opacity == 0)
        }
        for step in 0...16 {
            let t = CGFloat(step) / 16
            #expect(sample(motion, t) == sample(motion, 1 - t, opening: false))
        }
    }

    @Test(arguments: IslandMotion.allCases)
    func motionStartsOnFirstFrameAndRetiresAfterExit(_ motion: IslandMotion) {
        #expect(IslandMotion(reduceMotion: true, selected: motion) == .fade)
        #expect(IslandMotion(reduceMotion: false, selected: motion) == motion)
        #expect(sample(motion, 0.016 / motion.openingSeconds) != sample(motion, 0))
        #expect(motion.itemDelay < 0.150)
        #expect(motion.closingDuration >= .seconds(motion.closingDelay + motion.closingSeconds))
        #expect(motion.closingDuration <= .milliseconds(260))
        #expect(motion.closingDuration > .milliseconds(85))
    }

    /// A choice the user can't tell apart is no choice: every motion moves its tiles differently,
    /// not only the backdrop.
    /// The Settings preview ran at half the live speed, so the live Shelf never looked like it.
    @Test func previewAndLiveShelfOpenAtTheSamePace() {
        #expect(IslandMotion.openingPace > 1)
        #expect(IslandPreview.pace == IslandMotion.openingPace)
        #expect(EnvironmentValues().islandMotionPace == IslandMotion.openingPace)
    }

    @Test func everyMotionHasItsOwnTileChoreography() {
        func signature(_ motion: IslandMotion) -> [String] {
            (0..<6).map { index in
                let start = motion.tileStart(index: index, count: 6)
                return "\(start)|\(motion.tileDelay(index: index, count: 6))"
            }
        }
        let signatures = IslandMotion.allCases.map(signature)
        #expect(Set(signatures).count == IslandMotion.allCases.count)
        // Fade only fades; every other motion visibly moves or scales its tiles.
        #expect(IslandMotion.fade.tileStart(index: 0, count: 6) == .init())
        for motion in IslandMotion.allCases where motion != .fade {
            #expect(motion.tileStart(index: 0, count: 6) != .init())
        }
        // Cascades run in order; Ripple spreads from the middle outwards.
        #expect(IslandMotion.unfold.tileDelay(index: 5, count: 6) > IslandMotion.unfold.tileDelay(index: 0, count: 6))
        #expect(IslandMotion.ripple.tileDelay(index: 0, count: 6) > IslandMotion.ripple.tileDelay(index: 3, count: 6))
        // A long Shelf must still be ready quickly.
        for motion in IslandMotion.allCases {
            #expect(motion.tileDelay(index: 40, count: 60) < 0.6)
        }
    }

    @Test func springOvershootsAndRippleDissipates() {
        let peak = sample(.spring, 0.58)
        #expect(peak.bounds.width > body.width && peak.bounds.width < body.width + 32)
        #expect(peak.bounds.height > body.height)
        let ripple = sample(.ripple, 0.5)
        #expect(ripple.ringOpacity > 0 && ripple.ringRadius > 0)
        #expect(ripple.ringRadius < sample(.ripple, 0.75).ringRadius)
        #expect(ripple.ringOpacity > sample(.ripple, 0.75).ringOpacity)
    }
}

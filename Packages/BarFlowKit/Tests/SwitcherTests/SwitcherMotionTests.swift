import SwiftUI
import Testing
@testable import Switcher

@Suite struct SwitcherMotionTests {
    @Test func reduceMotionKeepsBothSurfacesStill() {
        let motion = SwitcherMotion(reduceMotion: true)
        #expect(motion.selectionStretch == 0)
        #expect(motion.surfaceStretch(width: 600) == 0)
    }

    @Test func travelStretchesOnlyTowardTheDestinationAndFitsThePanel() {
        let motion = SwitcherMotion(reduceMotion: false)
        #expect(motion.fixedEdge(from: 0, to: 1) == .leading)
        #expect(motion.fixedEdge(from: 5, to: 0) == .trailing)
        for width: CGFloat in [168, 460, 1800] {
            let stretch = motion.surfaceStretch(width: width)
            #expect(stretch > 0 && stretch < motion.selectionStretch)
            #expect(stretch * width <= 9)
        }
    }
}

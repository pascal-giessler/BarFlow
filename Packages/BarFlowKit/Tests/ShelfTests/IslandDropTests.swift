import ItemIdentity
import SwiftUI
import Testing
@testable import Shelf

@Suite struct IslandDropTests {
    private let canvas = CGRect(x: 10, y: 5, width: 508, height: 141)
    private func drop(_ progress: CGFloat, notch: CGFloat? = 180, width: CGFloat = 476) -> IslandDrop {
        IslandDrop(progress: progress, size: CGSize(width: width, height: 88),
                   barHeight: 33, notchWidth: notch, anchorX: canvas.width / 2)
    }

    @Test func closedInkFitsInsideCameraHousing() {
        let path = drop(0).path(in: canvas)
        #expect(path.boundingRect == CGRect(x: 183, y: 5, width: 162, height: 25))
        #expect(!path.contains(CGPoint(x: canvas.midX, y: 38)))
        #expect(drop(-0.02).path(in: canvas).boundingRect == path.boundingRect)
    }

    @Test func openIslandHasRoundedCornersAndAnUnbrokenConnection() {
        let path = drop(1).path(in: canvas)
        #expect(path.boundingRect == CGRect(x: 26, y: 5, width: 476, height: 121))
        #expect(path.contains(CGPoint(x: 40, y: 65)))
        #expect(!path.contains(CGPoint(x: 27, y: 125)))
        #expect(!path.contains(CGPoint(x: 40, y: 35)))
        for y in 6...125 {
            #expect(path.contains(CGPoint(x: canvas.midX, y: CGFloat(y))))
        }
    }

    @Test func externalDisplayClearsMenuBarAfterDroppingFromTheEdge() {
        #expect(drop(0, notch: nil).path(in: canvas).isEmpty)
        let growing = drop(0.25, notch: nil).path(in: canvas)
        #expect(growing.boundingRect.minY < canvas.minY + 1)
        #expect(growing.contains(CGPoint(x: canvas.midX, y: 10)))
        let settled = drop(1, notch: nil).path(in: canvas)
        #expect(settled.boundingRect == CGRect(x: 26, y: 38, width: 476, height: 88))
        #expect(!settled.contains(CGPoint(x: canvas.midX, y: 35)))
    }

    @Test(arguments: [CGFloat(60), 206, 476])
    func neckNarrowsMonotonicallyEvenForAPeek(width: CGFloat) {
        for notch: CGFloat? in [180, nil] {
            var previous = drop(0, notch: notch, width: width).neckWidth
            for step in 1...100 {
                let sample = drop(CGFloat(step) / 100, notch: notch, width: width)
                #expect(sample.neckWidth > 0 && sample.neckWidth < previous)
                let bounds = sample.path(in: canvas).boundingRect
                #expect(canvas.contains(bounds))
                previous = sample.neckWidth
            }
            #expect(previous <= width / 2)
        }
    }

    @Test func offCentreCameraConnectionStaysFixedAsTheBodyCentres() {
        let drop = IslandDrop(progress: 1, size: CGSize(width: 476, height: 88),
                              barHeight: 33, notchWidth: 80, anchorX: 335)
        let path = drop.path(in: canvas)
        #expect(path.contains(CGPoint(x: 345, y: 20)))
        #expect(!path.contains(CGPoint(x: canvas.midX, y: 20)))
        #expect(path.boundingRect.midX == canvas.midX)
        #expect(path.contains(CGPoint(x: canvas.midX, y: 45)))
    }

    @Test func overshootStaysWithinShadowRoom() {
        let settled = drop(1).path(in: canvas).boundingRect
        let overshoot = drop(1.05).path(in: canvas).boundingRect
        #expect(overshoot.width == settled.width)
        #expect(overshoot.maxY == settled.maxY + 3)
        #expect(drop(1.05).neckWidth == drop(1).neckWidth)
    }

    @Test func reduceMotionSelectsShortFade() {
        #expect(IslandMotion(reduceMotion: true) == .fade)
        #expect(IslandMotion(reduceMotion: false) == .liquid)
        #expect(IslandMotion.fade.closingDuration < IslandMotion.liquid.closingDuration)
    }

    @MainActor @Test func activeSearchIncludesKeyboardNavigationButNotInitialFocus() {
        let interaction = IslandInteraction()
        #expect(!interaction.isSearching)
        interaction.selection = .app("Mail")
        #expect(interaction.isSearching)
        interaction.query = "mail"
        #expect(interaction.isSearching && interaction.selection == nil)
        #expect(interaction.escape())
        #expect(!interaction.isSearching)
    }

    @MainActor @Test func retiringEditorKeepsItsRowsWhileReopeningStartsClean() {
        let current = IslandInteraction()
        let key = ItemKey.app("Mail")
        current.receive(newItems: [key])
        current.beginEditing()
        let next = current.nextPresentation()
        next.receive(newItems: [key])
        #expect(current.isEditing && current.highlights == [key])
        #expect(!next.isEditing && next.highlights.isEmpty)
        next.query = "mail"
        #expect(next.nextPresentation().query.isEmpty)
        #expect(next.query == "mail")
    }
}

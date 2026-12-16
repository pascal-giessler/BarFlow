import CoreGraphics
import ItemEngine
import Testing
@testable import Shelf

@Suite struct ShelfLayoutTests {
    @Test func wrappingPreservesOrderAndFitsAnExactBoundary() {
        let rows = ShelfRows(widths: [44, 32, 58, 18, 19], availableWidth: 84, spacing: 8)
        #expect(rows.ranges == [0..<2, 2..<4, 4..<5])
        #expect(rows.width == 84)
    }

    @Test func emptyAndOversizedRows() {
        let empty = ShelfRows(widths: [], availableWidth: 100, spacing: 8)
        #expect(empty.ranges.isEmpty)
        #expect(empty.width == 0)
        let rows = ShelfRows(widths: [30, 200, 14], availableWidth: 50, spacing: 8)
        #expect(rows.ranges == [0..<1, 1..<2, 2..<3])
        #expect(rows.width == 50)
        let narrow = ShelfRows(widths: [44], availableWidth: 0, spacing: 8)
        #expect(narrow.ranges == [0..<1])
        #expect(narrow.width == 0)
    }

    @Test func secondaryDisplayUsesGlobalNotchAndPrimaryTop() {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: -1600, y: -300, width: 1600, height: 900),
                                       notch: -920 ... -740, menuBarHeight: 33, fixedItemsMinX: -130)
        let frame = ShelfLayout.panelFrame(on: geometry, primaryTop: 1000, size: CGSize(width: 240, height: 90))
        #expect(frame == CGRect(x: -950, y: 1177, width: 240, height: 90))
    }

    @Test func noNotchUsesMidpointOfSelectedDisplay() {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 200, y: 1000, width: 1200, height: 800),
                                       notch: nil, menuBarHeight: 24, fixedItemsMinX: 1200)
        let frame = ShelfLayout.panelFrame(on: geometry, primaryTop: 1000, size: CGSize(width: 160, height: 48))
        #expect(frame == CGRect(x: 720, y: -72, width: 160, height: 48))
    }

    @Test func panelStaysWithinAvailableDisplay() {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 320, height: 260),
                                       notch: 285 ... 301, menuBarHeight: 24, fixedItemsMinX: 315)
        let frame = ShelfLayout.panelFrame(on: geometry, primaryTop: 260, size: CGSize(width: 210, height: 800))
        #expect(frame == CGRect(x: 110, y: 0, width: 210, height: 236))
        #expect(ShelfLayout.contentLimit(on: geometry) == CGSize(width: 304, height: 220))
    }
}

extension ShelfLayoutTests {
    @Test func searchAndTilesShareTheOpeningWidthWithoutClippingNarrowDisplays() {
        let limit = CGSize(width: 460, height: 240)
        let empty = ShelfLayout(count: 0, limit: limit)
        #expect(empty.searchWidth == 256)
        #expect(empty.browsePanelSize == CGSize(width: 272, height: 88))
        let full = ShelfLayout(count: 10, limit: limit)
        #expect(full.rows.ranges == [0..<9, 9..<10])
        #expect(full.searchWidth == full.rows.width)
        #expect(full.availableRowsHeight(searching: false) == 200)
        #expect(full.availableRowsHeight(searching: true) == 176)
        #expect(full.browsePanelSize == CGSize(width: 476, height: 128))
        let narrow = ShelfLayout(count: 30, limit: CGSize(width: 192, height: 144))
        #expect(narrow.searchWidth == 192)
        #expect(narrow.browsePanelSize == CGSize(width: 208, height: 160))
    }

    @Test func permissionTitleDoesNotClaimItemsAreHiddenWhenTheCountIsZero() {
        #expect(ShelfPermission.title(count: 0) == "Set up your Shelf")
        #expect(ShelfPermission.title(count: 1) == "1 item is behind the notch")
        #expect(ShelfPermission.title(count: 7) == "7 items are behind the notch")
    }
}

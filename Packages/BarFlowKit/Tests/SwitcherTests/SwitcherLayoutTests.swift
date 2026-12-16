import BartopStore
// Without this import CGFloat's own == isn't visible here, and #expect resolved a different
// overload that called two equal widths unequal (Xcode 26.1 to 26.6).
import CoreGraphics
import ItemIdentity
import Testing
@testable import Switcher

@Suite struct SwitcherLayoutTests {
    @Test func fitsWholeCardsUntilTheViewportNeedsToScroll() {
        #expect(SwitcherLayout(count: 1, maximumWidth: 800).width == 184)
        #expect(SwitcherLayout(count: 3, maximumWidth: 800).width == 504)
        let scrolling = SwitcherLayout(count: 12, maximumWidth: 600)
        #expect(scrolling.width == 600)
        #expect(scrolling.cardWidth == 152)
        let narrow = SwitcherLayout(count: 2, maximumWidth: 160)
        #expect(narrow.cardWidth + 2 * SwitcherLayout.inset == narrow.width)
    }

    @Test func shelfSummaryCountsAllItemsEvenWhenPreviewsAreLimited() {
        #expect(Bartop(name: "Main").shelfSummary == "Empty Shelf")
        #expect(Bartop(name: "Main", shelf: [.app("Notes")]).shelfSummary == "1 Shelf item")
        let keys = (1...12).map { ItemKey.app("App\($0)") }
        let full = Bartop(name: "Main", menuBar: [.app("Bar")], shelf: keys)
        #expect(full.shelfSummary == "12 Shelf items")
        #expect(full.previewKeys == keys.prefix(4))
        let exact = Bartop(name: "Main", shelf: Array(keys.prefix(6)))
        #expect(exact.previewKeys == keys.prefix(6))
    }
}

import CoreGraphics
import ItemEngine
import ItemIdentity
import ItemImages
import Testing
@testable import Shelf

/// The build Mac: notch at x 771–956, near divider at x 1115 in the live log of 2026-12-16.
private let notched = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                      notch: 771 ... 956, menuBarHeight: 33, fixedItemsMinX: 1500)

private func item(_ name: String, _ zone: Zone) -> MenuBarItem {
    MenuBarItem(key: .app(name), appName: name, title: nil,
                frame: CGRect(x: -400, y: 4.5, width: 34, height: 24), zone: zone)
}

@MainActor private final class AnchorWindow: ShelfWindow {
    var events: [String] = []
    var anchor: MenuAnchor?
    func render(_ view: IslandView, on geometry: MenuBarGeometry) {}
    func setPinned(_ pinned: Bool) {}
    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void) { events.append("show") }
    func hide() { events.append("hide") }
    func hideImmediately() { events.append("hideImmediately") }
    var ready: (@MainActor () -> Void)?
    func showAnchor(_ anchor: MenuAnchor, imageProvider: any ItemImageProvider,
                    ready: @escaping @MainActor () -> Void) {
        self.anchor = anchor
        self.ready = ready
        events.append("anchor")
    }
    func hideAnchor() {
        anchor = nil
        events.append("unanchor")
    }
}

/// Opening an off-screen item moves it into the gap beside the notch for as long as its menu is open.
/// The Shelf covers that gap, so the menu seems to drop from the Island instead.
@Suite @MainActor struct MenuAnchorTests {
    private let window = AnchorWindow()
    private let parked = item("Parked", .offScreen)
    private let inPlace = item("InPlace", .notchZone)

    private func controller(near: CGFloat? = 1115, pinned: Bool = false) -> ShelfController {
        var catalog = ItemCatalog(items: [parked, inPlace], geometry: notched)
        catalog.nearDividerMinX = near
        let shelf = ShelfController(window: window, catalog: catalog, shelfKeys: nil,
                                    imageProvider: AppIconProvider(), settings: .init(isPinned: pinned),
                                    onOpen: { [window] in window.events.append("open \($0.appName)") },
                                    onAllowAccessibility: {})
        shelf.show(on: notched)
        window.events = []
        return shelf
    }

    @Test func openingAParkedItemCoversTheGapBesideTheNotchUntilTheOpenEnds() throws {
        let shelf = controller()
        shelf.open(parked)
        let anchor = try #require(window.anchor)
        let left = 956 - MenuAnchor.notchOverlap
        #expect(anchor.frame == CGRect(x: left, y: 0, width: 1115 - left, height: 33))
        #expect(anchor.iconCenterX == 1098)
        // The engine moves the item only once the cover stands. The Shelf folds away meanwhile.
        #expect(window.events == ["anchor", "hide"])
        window.ready?()
        #expect(window.events == ["anchor", "hide", "open Parked"])
        #expect(!shelf.isVisible)
        shelf.itemOpenDidEnd(inPlace.key)
        #expect(window.anchor != nil)
        shelf.itemOpenDidEnd(parked.key)
        #expect(window.anchor == nil)
    }

    @Test func anItemThatOpensInPlaceNeedsNoCover() {
        let shelf = controller()
        shelf.open(inPlace)
        #expect(window.anchor == nil)
        #expect(window.events == ["hideImmediately", "open InPlace"])
    }

    @Test(arguments: [nil, 958] as [CGFloat?])
    func withoutAGapToCoverTheOpenStaysAsBefore(near: CGFloat?) {
        let shelf = controller(near: near)
        shelf.open(parked)
        #expect(window.anchor == nil)
        #expect(window.events == ["hideImmediately", "open Parked"])
    }

    @Test func aFailedOpenRetractsTheCoverAtOnce() {
        let shelf = controller()
        shelf.open(parked)
        shelf.itemMenuDidClose()
        #expect(window.anchor == nil)
    }

    @Test func aPinnedShelfReturnsOnceTheOpenedItemIsParkedAgain() {
        let shelf = controller(pinned: true)
        shelf.open(parked)
        #expect(!shelf.isVisible)
        shelf.itemOpenDidEnd(parked.key)
        #expect(shelf.isVisible)
        #expect(window.anchor == nil)
    }

    @Test func showingTheShelfAgainRetractsTheCover() {
        let shelf = controller()
        shelf.open(parked)
        shelf.show(on: notched)
        #expect(window.anchor == nil)
        #expect(shelf.isVisible)
    }
}

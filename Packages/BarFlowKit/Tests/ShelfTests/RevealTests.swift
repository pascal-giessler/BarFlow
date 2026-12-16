import CoreGraphics
import ItemEngine
import ItemIdentity
import ItemImages
import Testing
@testable import Shelf

@MainActor private final class ManualPeekClock: PeekClock {
    var now = ContinuousClock.Instant.now
    private var alarm: (deadline: ContinuousClock.Instant, fire: @MainActor () -> Void)?

    func schedule(at deadline: ContinuousClock.Instant, fire: @escaping @MainActor () -> Void) -> () -> Void {
        alarm = (deadline, fire)
        return { self.alarm = nil }
    }

    func advance(_ duration: Duration) {
        now += duration
        if let alarm, alarm.deadline <= now {
            self.alarm = nil
            alarm.fire()
        }
    }
}

@MainActor private final class PeekWindow: ShelfWindow {
    var view: IslandView?
    var shows = 0
    var pinned = false
    func render(_ view: IslandView, on geometry: MenuBarGeometry) { self.view = view }
    func setPinned(_ pinned: Bool) { self.pinned = pinned }
    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void) { shows += 1 }
    func hide() { view = nil }
}

@MainActor private struct NoImages: ItemImageProvider {
    func image(for item: MenuBarItem) async -> ItemImage? { nil }
}

@Suite @MainActor struct PeekTests {
    private let window = PeekWindow()
    private let time = ManualPeekClock()
    private let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                          notch: 680...760, menuBarHeight: 32, fixedItemsMinX: 1350)
    private let mail = MenuBarItem(key: .app("Mail"), appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
    private let chat = MenuBarItem(key: .app("Chat"), appName: "Chat", title: nil, frame: .zero, zone: .notchZone)

    private func controller(open: @escaping (MenuBarItem) -> Void = { _ in }) -> ShelfController {
        ShelfController(window: window, catalog: ItemCatalog(items: [mail, chat], geometry: display), shelfKeys: nil,
                        imageProvider: NoImages(), settings: .init(isPinned: true), peekClock: time,
                        onOpen: open, onAllowAccessibility: {})
    }

    @Test func peekShowsOnlyTheFirstCapsuleAndExpiresAfterFiveUnhoveredSeconds() {
        let shelf = controller()
        var openings = 0
        shelf.onShelfOpened = { openings += 1 }
        shelf.showPeek(for: mail, on: display)
        shelf.showPeek(for: chat, on: display)
        shelf.update(ItemCatalog(items: [chat, mail], geometry: display))
        #expect(window.view?.content == .peek(mail))
        #expect(window.shows == 1 && openings == 0 && !window.pinned)

        time.advance(.seconds(3))
        window.view?.peekHovered(true)
        time.advance(.seconds(30))
        window.view?.peekHovered(true)
        #expect(shelf.peekKey == mail.key)
        window.view?.peekHovered(false)
        time.advance(.milliseconds(1999))
        #expect(shelf.isVisible)
        time.advance(.milliseconds(1))
        #expect(!shelf.isVisible)
    }

    @Test func openingPeekUsesTheCurrentItemAndDoesNotRestoreAPinnedShelf() {
        var opened: [MenuBarItem] = []
        let shelf = controller { opened.append($0) }
        shelf.showPeek(for: mail, on: display)
        shelf.open(chat)
        #expect(opened.isEmpty)
        let fresh = MenuBarItem(key: mail.key, appName: "Mail", title: "Inbox", frame: .zero, zone: .notchZone)
        shelf.update(ItemCatalog(items: [fresh]))
        shelf.open(mail)
        #expect(opened == [fresh])
        shelf.itemMenuDidClose()
        #expect(!shelf.isVisible)
    }

    @Test func fullShelfSupersedesPeekAndKeepsItsOwnLifetime() {
        let shelf = controller()
        var openings = 0
        shelf.onShelfOpened = { openings += 1 }
        shelf.showPeek(for: mail, on: display)
        time.advance(.seconds(4))
        shelf.toggle()
        #expect(shelf.peekKey == nil && window.pinned && openings == 1)
        time.advance(.seconds(5))
        #expect(shelf.isVisible)
        shelf.revealed = [chat.key]
        #expect(window.view?.watchActions.revealed == [chat.key])
    }

    @Test func disappearanceAndHiddenMenuBarDismissPeek() {
        let shelf = controller()
        shelf.showPeek(for: mail, on: display)
        shelf.update(ItemCatalog(items: [chat]))
        #expect(!shelf.isVisible)
        shelf.showPeek(for: chat, on: display)
        shelf.update(ItemCatalog(items: [chat], menuBarHidden: true))
        #expect(!shelf.isVisible)
    }
}

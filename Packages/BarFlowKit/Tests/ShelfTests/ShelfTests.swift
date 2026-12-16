import CoreGraphics
import ItemEngine
import ItemIdentity
import ItemImages
import Testing
@testable import Shelf

private func item(_ name: String, _ zone: Zone, running: Bool = true) -> MenuBarItem {
    MenuBarItem(key: .app(name), appName: name, title: nil, frame: .zero, zone: zone, isRunning: running)
}

private extension ShelfContent {
    var shelf: [MenuBarItem]? {
        guard case .items(let rows) = self else { return nil }
        return rows[.shelf]
    }
}

private let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                      notch: 640 ... 800, menuBarHeight: 33, fixedItemsMinX: 1300)

@Suite struct ShelfContentTests {
    @Test func projectionUsesCatalogOrderAndPlacement() {
        let first = item("First", .notchZone)
        let visible = item("Visible", .visible)
        let second = item("Second", .offScreen)
        let hidden = item("Hidden", .offScreen)
        let stopped = item("Stopped", .offScreen, running: false)
        let locked = MenuBarItem(key: .system("com.apple.menuextra.clock"), appName: "Clock", title: nil,
                                 frame: .zero, zone: .notchZone)
        let catalog = ItemCatalog(items: [first, visible, second, hidden, stopped, locked])
        #expect(ShelfContent(catalog: catalog, shelfKeys: nil, viewOnly: false).shelf == [first, second, hidden])
        let keys: Set<ItemKey> = [second.key, locked.key, visible.key, first.key, stopped.key]
        #expect(ShelfContent(catalog: catalog, shelfKeys: keys, viewOnly: false).shelf == [first, visible, second])
        #expect(ShelfContent(catalog: catalog, shelfKeys: [], viewOnly: false).shelf == [])
    }

    @MainActor @Test func permissionAndViewOnlyFollowTheCatalog() {
        let named = item("App", .notchZone)
        let denied = ItemCatalog(items: [named], hasAccessibility: false, unnamedNotchZoneCount: 4)
        let model = ShelfModel(catalog: denied, shelfKeys: nil, imageProvider: AppIconProvider())
        model.present()
        #expect(model.content == .accessibility(count: 4, viewOnly: false))
        model.deferAccessibility()
        model.dismiss()
        model.update(ItemCatalog(items: [], hasAccessibility: false, unnamedNotchZoneCount: 1), shelfKeys: nil)
        #expect(model.content == nil)
        model.present()
        #expect(model.content == .accessibility(count: 1, viewOnly: true))
        model.update(ItemCatalog(items: [named]), shelfKeys: nil)
        #expect(model.content?.shelf == [named])
        model.update(denied, shelfKeys: nil)
        #expect(model.content == .accessibility(count: 4, viewOnly: false))
    }
}

/// Records presentation commands. No NSPanel, event monitors, or image requests in tests.
@MainActor private final class RecordingWindow: ShelfWindow {
    var menus: Set<CGWindowID> = []
    func menuWindows() -> Set<CGWindowID> { menus }
    var watchActions = ShelfWatchActions()
    var events: [String] = []
    var immediateHides = 0
    var display: MenuBarGeometry?
    var dismiss: (() -> Void)?
    var escape: (() -> Void)?
    var spaceChanged: (() -> Void)?

    func render(_ view: IslandView, on geometry: MenuBarGeometry) {
        watchActions = view.watchActions
        display = geometry
        events.append("render")
    }
    func setPinned(_ pinned: Bool) { events.append(pinned ? "pin" : "unpin") }
    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void) {
        self.dismiss = dismiss
        self.escape = escape
        self.spaceChanged = spaceChanged
        events.append("show")
    }
    func hideImmediately() {
        immediateHides += 1
        hide()
    }
    func hide() {
        dismiss = nil
        escape = nil
        spaceChanged = nil
        events.append("hide")
    }
}

@Suite @MainActor struct ShelfControllerTests {
    private let window = RecordingWindow()
    private let app = item("App", .notchZone)

    private func controller(_ settings: ShelfSettings = .init()) -> ShelfController {
        ShelfController(window: window, catalog: ItemCatalog(items: [app], geometry: display), shelfKeys: nil,
                        imageProvider: AppIconProvider(), settings: settings,
                        onOpen: { _ in window.events.append("open") }, onAllowAccessibility: {})
    }

    @Test func hoverFollowsPointerDisplayAndProtectsMenusEditingAndPins() {
        let shelf = controller(.init(staysVisibleWhileMenuOpen: true))
        let other = MenuBarGeometry(screenFrame: display.screenFrame.offsetBy(dx: 1440, dy: 80),
                                    notch: nil, menuBarHeight: 24, fixedItemsMinX: 2700)
        shelf.show(on: other)
        shelf.update(ItemCatalog(items: [app, item("More", .notchZone)], geometry: display))
        #expect(window.display == other)
        shelf.open(app)
        window.menus = [123]
        shelf.dismissAfterHover()
        #expect(shelf.isVisible)
        window.menus = []
        shelf.dismissAfterHover()
        #expect(!shelf.isVisible)
        shelf.settings.isPinned = true
        shelf.show(on: display)
        #expect(shelf.hoverTarget == nil)
        shelf.settings.isPinned = false
        #expect(shelf.hoverTarget != nil)
        shelf.onEdit = { _, _, _ in }
        shelf.showEditing(on: display)
        #expect(shelf.hoverTarget == nil)
        window.escape?()
        #expect(shelf.hoverTarget != nil)
    }

    @Test func watchSelectionRendersAndForwardsTheChosenItem() {
        let shelf = controller()
        var toggled: [ItemKey] = []
        shelf.onToggleWatching = { toggled.append($0) }
        shelf.toggle()
        #expect(window.watchActions.watched.isEmpty)
        window.watchActions.toggle?(app.key)
        #expect(toggled == [app.key])
        shelf.watchedItems = [app.key]
        #expect(window.watchActions.watched == [app.key])
    }

    @Test func ordersOutBeforeOpeningEvenWhenPinned() {
        let shelf = controller(.init(isPinned: true))
        shelf.toggle()
        #expect(shelf.isVisible)
        #expect(window.display == display)
        shelf.open(app)
        #expect(window.events == ["render", "pin", "show", "hide", "open"])
        #expect(!shelf.isVisible)
        shelf.itemMenuDidClose()
        #expect(shelf.isVisible)
        window.dismiss?()
        #expect(!shelf.isVisible)
        shelf.toggle()
        shelf.toggle()
        #expect(!shelf.isVisible)
    }

    @Test func escapeCanAnimateButOpeningAnItemAndChangingSpacesDismissImmediately() {
        let shelf = controller()
        shelf.show(on: display)
        window.escape?()
        #expect(!shelf.isVisible && window.immediateHides == 0)
        shelf.toggle()
        shelf.open(app)
        #expect(window.immediateHides == 1)
        #expect(window.events.suffix(2) == ["hide", "open"])
        shelf.toggle()
        window.spaceChanged?()
        #expect(!shelf.isVisible && window.immediateHides == 2)
    }

    @Test func missionControlCanCancelPinnedRestoration() {
        let shelf = controller(.init(isPinned: true))
        shelf.show(on: display)
        shelf.open(app)
        shelf.hide()
        shelf.itemMenuDidClose()
        #expect(!shelf.isVisible)
    }

    @Test func onlyPinnedShelfFollowsSpaces() {
        let shelf = controller()
        shelf.toggle()
        window.spaceChanged?()
        #expect(!shelf.isVisible)
        shelf.settings.isPinned = true
        shelf.toggle()
        window.spaceChanged?()
        #expect(shelf.isVisible)
        shelf.hide()
        #expect(!shelf.isVisible)
    }

    @Test func optInKeepsShelfVisibleDuringOpen() {
        let shelf = controller(.init(staysVisibleWhileMenuOpen: true))
        shelf.show(on: display)
        shelf.settings.isPinned = true
        shelf.open(app)
        #expect(window.events == ["render", "unpin", "show", "pin", "open"])
        #expect(shelf.isVisible)
        window.dismiss?()
        #expect(!shelf.isVisible)
    }

    @Test func searchCanOpenHiddenItemsAndRespondsToHiddenOnlyUpdates() {
        let shelf = controller(.init(staysVisibleWhileMenuOpen: true))
        let hidden = item("Hidden app", .offScreen)
        let catalog = ItemCatalog(items: [app, hidden], geometry: display)
        shelf.update(catalog, menuBar: [], shelf: [app.key], hidden: [hidden.key])
        shelf.toggle()
        var opened: [MenuBarItem] = []
        shelf.onOpen = { opened.append($0) }
        shelf.open(hidden)
        #expect(opened == [hidden])

        shelf.update(ItemCatalog(items: [app], geometry: display), menuBar: [], shelf: [app.key], hidden: [])
        #expect(window.events == ["render", "unpin", "show", "render"])
        shelf.open(hidden)
        #expect(opened == [hidden])
        window.escape?()
        #expect(!shelf.isVisible)
    }

    @Test func updatesDoNoPresentationWorkWhileHiddenAndStaleButtonsCannotOpen() {
        let shelf = controller()
        let next = item("Next", .offScreen)
        let fresh = ItemCatalog(items: [next], geometry: display)
        shelf.update(fresh)
        shelf.open(next)
        #expect(window.events.isEmpty)
        shelf.toggle()
        shelf.show(on: display)
        shelf.update(ItemCatalog(items: [next], geometry: display))
        shelf.open(app)
        #expect(window.events == ["render", "unpin", "show"])
        shelf.update(.empty)
        shelf.open(next)
        #expect(window.events.last == "render")
        #expect(window.events.count == 4)
    }
}

@MainActor private final class DeferredImages: ItemImageProvider {
    let (started, signal) = AsyncStream<Void>.makeStream()
    var resume: CheckedContinuation<Void, Never>?
    var calls = 0
    var sawCancellation = false

    func image(for item: MenuBarItem) async -> ItemImage? {
        calls += 1
        guard calls == 1 else { return nil }
        await withCheckedContinuation { continuation in
            resume = continuation
            signal.yield()
        }
        sawCancellation = Task.isCancelled
        return nil
    }
}

@Suite @MainActor struct ShelfImageTests {
    @Test func hideCancelsPendingImagesAndRejectsLateRequestsOnReopen() async throws {
        let provider = DeferredImages()
        let app = item("Drawing", .notchZone)
        let model = ShelfModel(catalog: ItemCatalog(items: [app]), shelfKeys: nil, imageProvider: provider)
        model.present()
        let old = try #require(model.images)
        let request = Task { await old.image(for: app) }
        var started = provider.started.makeAsyncIterator()
        await started.next()
        model.dismiss()
        model.present()
        provider.resume?.resume()
        _ = await request.value
        #expect(provider.sawCancellation)
        #expect(old !== model.images)
        #expect(await old.image(for: app) == nil)
        #expect(provider.calls == 1)
    }
}

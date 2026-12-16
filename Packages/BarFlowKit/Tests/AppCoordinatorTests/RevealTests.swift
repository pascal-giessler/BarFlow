import AppKit
import BartopStore
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@Suite struct RevealStateTests {
    @Test func duplicateChangesCountOnceAndOpeningClearsOnlyThatKey() {
        let mail = ItemKey.app("Mail"), chat = ItemKey.app("Chat")
        var state = RevealState()
        state.record(mail, wantsPeek: false)
        state.record(chat, wantsPeek: false)
        state.record(mail, wantsPeek: false)
        #expect(state.badgeCount == 2)
        state.opened(mail)
        #expect(state.changed == [chat])
        #expect(state.badgeCount == 1)
    }

    @Test func onlyOnePeekWaitsAndClearingPreventsItsDelivery() {
        let mail = ItemKey.app("Mail"), chat = ItemKey.app("Chat")
        var state = RevealState()
        state.record(mail, wantsPeek: true)
        state.record(chat, wantsPeek: true)
        #expect(state.pendingPeek == mail && state.changed == [chat])
        state.opened(mail)
        #expect(state.takePeek() == nil)
        state.record(mail, wantsPeek: true)
        state.retain(watched: [mail])
        #expect(state.changed.isEmpty)
        #expect(state.takePeek() == mail)
        #expect(state.takePeek() == nil)
    }

    @Test @MainActor func ownIconInstallsVisibilityTemplateAndAccessibleBadgeTogether() {
        var label = ""
        var visible = false
        var image: NSImage?
        let icon = OwnIcon(installMenu: { _ in }, installIcon: {
            visible = $0
            image = $1
            label = $2
        })
        icon.updateIcon(isVisible: true, badgeCount: 0)
        #expect(visible && label == "BarFlow")
        icon.updateIcon(isVisible: true, badgeCount: 2)
        #expect(image?.isTemplate == true && label == "BarFlow, 2 changed Menu bar items")
        icon.updateIcon(isVisible: false, badgeCount: 2)
        #expect(!visible && label == "BarFlow")
        icon.updateIcon(isVisible: true, badgeCount: 1)
        #expect(visible && label == "BarFlow, 1 changed Menu bar item")
        icon.updateIcon(isVisible: true, badgeCount: 0)
        #expect(label == "BarFlow")
    }
}

@MainActor private final class RevealFixture {
    let engine = FakeEngine()
    let menu = FakeMenu()
    let events = FakeEvents()
    let shelf = FakeShelf()
    let watcher = FakeWatcher()
    let settings = WindowlessSettings()
    let mail = MenuBarItem(key: .app("Mail"), appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
    let chat = MenuBarItem(key: .app("Chat"), appName: "Chat", title: nil, frame: .zero, zone: .notchZone)
    let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                  notch: 680...720, menuBarHeight: 32, fixedItemsMinX: 1350)
    let store: BartopStore
    let coordinator: AppCoordinator

    init(preferences: [String: String] = [:]) async throws {
        let files = MemoryFiles()
        let main = Bartop(name: "Main", shelf: [mail.key, chat.key], watchedItems: [mail.key, chat.key])
        try files.externalEdit(SettingsFile(bartops: [main], shelfSettings: preferences))
        let store = try await BartopStore.open(visible: [], behindNotch: [], applicationSupport: files.directory, files: files)
        self.store = store
        coordinator = AppCoordinator(engine: engine, shelf: shelf, menu: menu, events: events,
                                     applier: RecordingApplier(), watchedItems: watcher, alerts: FakeAlerts(),
                                     makeSettings: { [settings] _, _, _ in settings }, openStore: { _, _ in store },
                                     makeSwitcher: { _ in WindowlessSwitcher() })
        events.screenRecording = true
        coordinator.start()
        publish(hidden: false)
        try await waitFor { self.watcher.keys.count == 2 }
    }

    func publish(hidden: Bool) {
        engine.publish(ItemCatalog(items: [mail, chat], menuBarHidden: hidden, geometry: display))
    }

    func waitFor(_ predicate: () -> Bool, at location: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate(), sourceLocation: location)
    }
}

@Suite @MainActor struct CoordinatorRevealTests {
    /// Opening the Shelf clears the badge (the user looked) but keeps the glow, or it would never
    /// be seen; a glow lasts until its item opens or one more Shelf opening has passed.
    @Test func defaultBadgesAndGlowsClearOnSuccessfulOpenOrShelfOpening() async throws {
        let f = try await RevealFixture()
        f.watcher.onItemChanged(f.mail.key)
        f.watcher.onItemChanged(f.chat.key)
        f.watcher.onItemChanged(.app("Unwatched"))
        #expect(f.menu.iconVisible && f.menu.badgeCount == 2)
        #expect(f.shelf.revealed == [f.mail.key, f.chat.key] && f.shelf.peekKey == nil)
        f.engine.openError.withLock { $0 = .timedOut }
        f.shelf.onOpen(f.mail)
        try await f.waitFor { f.shelf.failedOpens == 1 }
        #expect(f.menu.badgeCount == 2)
        f.engine.openError.withLock { $0 = nil }
        f.shelf.onOpen(f.mail)
        try await f.waitFor { f.shelf.revealed == [f.chat.key] }
        #expect(f.menu.badgeCount == 1)
        f.menu.onShowShelf()
        #expect(f.shelf.isVisible && f.shelf.revealed == [f.chat.key] && f.menu.badgeCount == 0)
        f.shelf.hide()
        f.menu.onShowShelf()
        #expect(f.shelf.isVisible && f.shelf.revealed.isEmpty && f.menu.badgeCount == 0)
    }

    @Test func hiddenMenuBarQueuesFirstPeekAndBadgesLaterChanges() async throws {
        let f = try await RevealFixture(preferences: ["watchedItemReveal": "peek"])
        f.publish(hidden: true)
        try await f.waitFor { f.watcher.environment.menuBarHidden }
        f.watcher.onItemChanged(f.mail.key)
        f.watcher.onItemChanged(f.chat.key)
        #expect(!f.shelf.isVisible && f.menu.badgeCount == 0 && f.shelf.revealed.isEmpty)
        f.publish(hidden: false)
        try await f.waitFor { f.shelf.peekKey == f.mail.key }
        #expect(f.shelf.peekPresentations == [f.mail.key])
        #expect(f.menu.badgeCount == 1 && f.shelf.revealed == [f.chat.key])
        f.watcher.onItemChanged(f.mail.key)
        #expect(f.menu.badgeCount == 2 && f.shelf.peekPresentations.count == 1)
        f.events.pressed(.toggleShelf)
        #expect(f.shelf.isVisible && f.shelf.peekKey == nil)
        #expect(f.menu.badgeCount == 0 && f.shelf.revealed == [f.chat.key, f.mail.key])
    }

    @Test func hidingTheMenuBarInterruptsAnActivePeekAndReplaysItOnce() async throws {
        let f = try await RevealFixture(preferences: ["watchedItemReveal": "peek"])
        f.watcher.onItemChanged(f.mail.key)
        f.publish(hidden: true)
        try await f.waitFor { f.watcher.environment.menuBarHidden }
        #expect(!f.shelf.isVisible)
        f.watcher.onItemChanged(f.chat.key)
        f.publish(hidden: false)
        try await f.waitFor { f.shelf.peekKey == f.mail.key }
        #expect(f.shelf.peekPresentations == [f.mail.key, f.mail.key])
        #expect(f.shelf.revealed == [f.chat.key] && f.menu.badgeCount == 1)
    }

    @Test func unwatchingBeforeTheMenuBarShowsDiscardsThatItemsQueuedBadge() async throws {
        let f = try await RevealFixture()
        f.publish(hidden: true)
        try await f.waitFor { f.watcher.environment.menuBarHidden }
        f.watcher.onItemChanged(f.chat.key)
        f.watcher.onItemChanged(f.mail.key)
        #expect(f.shelf.revealed.isEmpty && f.menu.badgeCount == 0)
        try await f.store.setWatchedItems([f.mail.key])
        try await f.waitFor { f.watcher.keys == [f.mail.key] }
        f.publish(hidden: false)
        try await f.waitFor { !f.watcher.environment.menuBarHidden }
        #expect(f.shelf.revealed == [f.mail.key] && f.menu.badgeCount == 1)
    }

    @Test func clearingWhileHiddenCancelsQueuedPresentation() async throws {
        let f = try await RevealFixture(preferences: ["watchedItemReveal": "peek"])
        f.publish(hidden: true)
        try await f.waitFor { f.watcher.environment.menuBarHidden }
        f.watcher.onItemChanged(f.chat.key)
        f.coordinator.itemDidOpen(f.chat.key)
        f.publish(hidden: false)
        try await f.waitFor { !f.watcher.environment.menuBarHidden }
        #expect(f.shelf.peekPresentations.isEmpty && f.menu.badgeCount == 0)
    }

    @Test func hiddenOwnIconKeepsGlowHotkeyAndSettingsReachable() async throws {
        let f = try await RevealFixture(preferences: ["showsOwnIcon": "false"])
        f.watcher.onItemChanged(f.chat.key)
        #expect(!f.menu.iconVisible && f.menu.badgeCount == 0)
        #expect(f.shelf.revealed == [f.chat.key])
        #expect(f.coordinator.handleReopen())
        #expect(f.settings.presentations == 1)
        f.events.pressed(.toggleShelf)
        #expect(f.shelf.isVisible && f.shelf.revealed == [f.chat.key])
        try await f.store.setShelfSettings(["showsOwnIcon": "true"])
        try await f.waitFor { f.menu.iconVisible }
        #expect(!f.coordinator.handleReopen() && f.settings.presentations == 1)
    }
}

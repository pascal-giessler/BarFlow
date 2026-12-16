import AppShell
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Shelf
import Testing
@testable import AppCoordinator

@MainActor struct EditorHostTests {
    @Test func islandReceivesSavedPositionsAndCanMoveAMissingItem() async throws {
        let f = try await EditorFixture()
        f.menu.onEditBartop()
        let editor = try #require(f.shelf.editor)
        #expect(f.shelf.editingPresentations == 1)
        #expect(editor.items == f.coordinator.bartopEditor.items)
        #expect(editor.items.notOnThisMac == [f.missing])
        #expect(editor.items[.shelf].map(\.key) == [f.missing, f.mail.key])
        #expect(f.shelf.keys == [f.mail.key])
        editor.move(BartopEdit(f.missing, to: .hidden, at: 0))
        try await waitForEditor { f.shelf.editor?.items.placement(of: f.missing) == .hidden }
        #expect(await f.store.snapshot.activeBartop.hidden == [f.missing])

        f.events.grant(false)
        #expect(f.shelf.editor == nil)
        #expect(f.settings.arrangeSettings(for: editor.bartopID) == nil)
    }

    @Test func settingsEditUsesDisplayedPositionsAndReappliesTheStoredBartop() async throws {
        let f = try await EditorFixture()
        let content = try #require(f.settings.arrangeSettings(for: f.main.id))
        try await content.move(f.mail.key, .shelf, 0)
        #expect(await f.store.snapshot.activeBartop.shelf == [f.mail.key, f.missing])
        try await waitForEditor { f.applier.snapshots.last?.activeBartop.shelf == [f.mail.key, f.missing] }
        #expect(f.shelf.editor?.items[.shelf].map(\.key) == [f.mail.key, f.missing])
    }

    @Test func settingsRemovalAffectsOnlyTheDisplayedActiveBartop() async throws {
        let f = try await EditorFixture()
        let content = try #require(f.settings.arrangeSettings(for: f.main.id))
        try await content.remove(f.missing)
        let saved = await f.store.snapshot
        #expect(saved.activeBartop.shelf == [f.mail.key])
        #expect(!saved.activeBartop.watchedItems.contains(f.missing))
        #expect(saved.settings.bartops.last == f.work)
        try await waitForEditor { f.shelf.editor?.items.notOnThisMac.isEmpty == true }

        try await f.store.activate(f.work.id)
        try await waitForEditor { f.shelf.editor?.bartopID == f.work.id }
        try await content.remove(f.missing)
        try await content.move(f.mail.key, .menuBar, 0)
        #expect(await f.store.snapshot.activeBartop == f.work)
        #expect(f.settings.arrangeSettings(for: f.main.id) == nil)
    }
}

@MainActor private struct EditorFixture {
    let events = FakeEvents()
    let menu = FakeMenu()
    let shelf = FakeShelf()
    let applier = RecordingApplier()
    let mail = MenuBarItem(key: .app("Mail"), appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
    let missing = ItemKey.app("elsewhere.Calendar")
    let store: BartopStore
    let main: Bartop
    let work: Bartop
    let coordinator: AppCoordinator
    let settings: CoordinatorSettings

    init() async throws {
        main = Bartop(name: "Main", shelf: [missing, mail.key], watchedItems: [missing])
        work = Bartop(name: "Work", shelf: [mail.key], hidden: [missing], watchedItems: [missing])
        let files = MemoryFiles()
        try files.externalEdit(SettingsFile(bartops: [main, work]))
        store = try await BartopStore.open(visible: [], behindNotch: [], applicationSupport: files.directory, files: files)
        let engine = FakeEngine()
        coordinator = AppCoordinator(engine: engine, shelf: shelf, menu: menu, events: events,
                                     applier: applier, alerts: FakeAlerts(), makeSettings: { _, _, _ in WindowlessSettings() },
                                     openStore: { [store] _, _ in store }, makeSwitcher: { _ in WindowlessSwitcher() })
        let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900), notch: 680...720,
                                      menuBarHeight: 32, fixedItemsMinX: 1350)
        let catalog = ItemCatalog(items: [mail], geometry: display)
        settings = CoordinatorSettings(store: store, registry: HotkeyRegistry(registrar: UnusedRegistrar()) { _ in },
                                       spacing: .default, catalog: { catalog }, editor: coordinator.bartopEditor)
        coordinator.start()
        engine.publish(catalog)
        try await waitForEditor { shelf.editor != nil }
    }
}

@MainActor private final class UnusedRegistrar: HotkeyRegistering {
    func register(_ shortcut: Shortcut, pressed: @escaping @MainActor () -> Void) throws -> UInt32 {
        Issue.record("Unexpected registration")
        return 0
    }

    func unregister(_ token: UInt32) throws { Issue.record("Unexpected unregistration") }
}

@MainActor private func waitForEditor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition(), sourceLocation: sourceLocation)
}

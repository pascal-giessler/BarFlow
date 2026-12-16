import AppShell
import BartopStore
import Foundation
import ItemEngine
import Switcher
import Testing
@testable import AppCoordinator

@Suite @MainActor struct ShortcutsTests {
    @Test func navigationWrapsInTheCurrentSettingsOrder() async throws {
        let home = Bartop(name: "Home"), work = Bartop(name: "Work"), art = Bartop(name: "Art")
        let f = try await ShortcutsFixture([home, work, art])
        try await f.store.reorder(art.id, to: 1)
        try await f.store.renameActive(to: "Weekend")
        try await waitForShortcut {
            f.coordinator.bartopsForShortcuts().map(\.name) == ["Weekend", "Art", "Work"]
        }
        #expect(f.coordinator.bartopsForShortcuts().map(\.id) == [home.id, art.id, work.id])

        try await f.coordinator.switchToPreviousBartop().value
        #expect(await f.store.snapshot.activeBartop.id == work.id)
        try await f.coordinator.switchToNextBartop().value
        #expect(await f.store.snapshot.activeBartop.id == home.id)
        try await f.coordinator.switchToNextBartop().value
        #expect(await f.store.snapshot.activeBartop.id == art.id)
    }

    @Test func unknownIDThrowsWithoutApplyingOrFlashing() async throws {
        let main = Bartop(name: "Main")
        let f = try await ShortcutsFixture([main])
        #expect(throws: (any Error).self) { try f.coordinator.switchToBartop(id: UUID()) }
        #expect(f.applier.snapshots.map(\.activeBartop.id) == [main.id])
        #expect(f.switcher.effects.isEmpty)
    }

    @Test func toggleShelfShowsThenHides() async throws {
        let f = try await ShortcutsFixture([Bartop(name: "Main")])
        #expect(!f.shelf.isVisible)
        f.coordinator.toggleShelf()
        #expect(f.shelf.isVisible)
        f.coordinator.toggleShelf()
        #expect(!f.shelf.isVisible)
        #expect(f.shelf.presentations == 1)
    }

    @Test func shortcutAndNumberHotkeyFlashTheChosenBartopWithoutArranging() async throws {
        let a = Bartop(name: "Home"), b = Bartop(name: "Work")
        let f = try await ShortcutsFixture([a, b])
        try await f.coordinator.switchToBartop(id: b.id).value
        #expect(await f.store.snapshot.activeBartop.id == b.id)
        #expect(f.switcher.effects == [.flashNamePill(b.id)])

        f.switcher.effects.removeAll()
        f.events.pressed(.switchToBartop(1))
        try await waitForShortcut { f.switcher.effects == [.commit(a.id), .flashNamePill(a.id)] }
        for _ in 0..<100 where await f.store.snapshot.activeBartop.id != a.id {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await f.store.snapshot.activeBartop.id == a.id)
        // Bartops share the Menu bar row, so a switch moves nothing.
        #expect(f.applier.snapshots.map(\.activeBartop.id) == [a.id])
    }

    @Test func consecutiveRequestsStepFromTheLastSelection() async throws {
        let a = Bartop(name: "One"), b = Bartop(name: "Two"), c = Bartop(name: "Three")
        let f = try await ShortcutsFixture([a, b, c])
        f.events.pressed(.switchToBartop(2))
        f.coordinator.switchToNextBartop()
        f.coordinator.switchToNextBartop()
        try await f.coordinator.switchToPreviousBartop().value
        #expect(await f.store.snapshot.activeBartop.id == c.id)
        #expect(f.switcher.effects.last == .flashNamePill(c.id))
    }

    @Test func laterHotkeyCanKeepTheCurrentlyDisplayedBartop() async throws {
        let a = Bartop(name: "One"), b = Bartop(name: "Two")
        let f = try await ShortcutsFixture([a, b])
        try f.coordinator.switchToBartop(id: b.id)
        f.events.pressed(.switchToBartop(1))
        // A subsequent step must start from One, even if its store update is still pending.
        try await f.coordinator.switchToNextBartop().value
        #expect(await f.store.snapshot.activeBartop.id == b.id)
    }
}

@MainActor
private struct ShortcutsFixture {
    let events = FakeEvents()
    let shelf = FakeShelf()
    let applier = RecordingApplier()
    let switcher = WindowlessSwitcher()
    let store: BartopStore
    let coordinator: AppCoordinator

    init(_ bartops: [Bartop]) async throws {
        let files = MemoryFiles()
        try files.externalEdit(SettingsFile(bartops: bartops))
        store = try await BartopStore.open(visible: [], behindNotch: [], applicationSupport: files.directory, files: files)
        let engine = FakeEngine()
        coordinator = AppCoordinator(engine: engine, shelf: shelf, menu: FakeMenu(), events: events,
                                     applier: applier, alerts: FakeAlerts(), makeSettings: { _, _, _ in WindowlessSettings() },
                                     openStore: { [store] _, _ in store }, makeSwitcher: { [switcher] commit in
                                         switcher.commit = commit
                                         return switcher
                                     })
        coordinator.start()
        let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                      notch: nil, menuBarHeight: 32, fixedItemsMinX: 1350)
        engine.publish(ItemCatalog(items: [], geometry: display))
        try await waitForShortcut { !applier.snapshots.isEmpty }
    }
}

@MainActor
private func waitForShortcut(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition(), sourceLocation: sourceLocation)
}

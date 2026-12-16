import AppKit
import AppShell
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@MainActor
private final class Fixture {
    let engine = FakeEngine()
    let events = FakeEvents()
    let shelf = FakeShelf()
    let menu = FakeMenu()
    let applier = RecordingApplier()
    let switcher = WindowlessSwitcher()
    let images = FakeSwitcherImages()
    let files = MemoryFiles()
    let settings = WindowlessSettings()
    var settingsCreations = 0
    var useEngineApplier = false
    var driftDelay: Duration = .seconds(10)
    var checkForUpdates: (@MainActor () -> Void)?
    let alerts = FakeAlerts()
    var intervalsStarted = 0
    var intervalsEnded = 0
    let watcher = FakeWatcher()
    var completedBatches: Int { watcher.suppressions }
    var storeOpens = 0
    var store: BartopStore?
    private(set) var engineApplier: EngineBartopApplier?
    lazy var coordinator = makeCoordinator()

    private func makeCoordinator() -> AppCoordinator {
        let applying: any BartopApplying
        if useEngineApplier {
            let engineApplier = EngineBartopApplier(engine: engine, driftDelay: driftDelay, beginApply: { [weak self] in
                // The applier's task can outlive a test, so its callbacks must not assume the fixture.
                self?.intervalsStarted += 1
                return { [weak self] in self?.intervalsEnded += 1 }
            }) { [watcher] in await watcher.suppress() }
            self.engineApplier = engineApplier
            applying = engineApplier
        } else {
            applying = applier
        }
        return AppCoordinator(engine: engine, shelf: shelf, menu: menu, events: events, applier: applying, watchedItems: watcher,
            images: images, alerts: alerts, checkForUpdates: checkForUpdates,
            makeSettings: { [weak self, settings] _, _, _ in
                self?.settingsCreations += 1
                return settings
            },
            openStore: { [weak self] visible, behindNotch in
                guard let self else { throw CancellationError() }
                storeOpens += 1
                let opened = try await BartopStore.open(visible: visible, behindNotch: behindNotch,
                                                        applicationSupport: files.directory, files: files)
                store = opened
                return opened
            }, makeSwitcher: { [switcher] commit in
                switcher.commit = commit
                return switcher
            })
    }

    let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900), notch: 680...720,
                                  menuBarHeight: 32, fixedItemsMinX: 1350)

    func publish(_ items: [MenuBarItem], geometry: MenuBarGeometry? = nil) {
        engine.publish(ItemCatalog(items: items, geometry: geometry ?? display))
    }
    func deny(_ count: Int) {
        engine.publish(ItemCatalog(items: [], geometry: display, hasAccessibility: false, unnamedNotchZoneCount: count))
    }
}

private func item(_ name: String, _ zone: Zone = .notchZone, running: Bool = true) -> MenuBarItem {
    MenuBarItem(key: .app(name), appName: name, title: nil, frame: .zero, zone: zone, isRunning: running)
}

@MainActor
private func waitUntil(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(3)
    while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(condition(), sourceLocation: sourceLocation)
}

@Suite @MainActor struct AppCoordinatorTests {
    @Test func firstLaunchWaitsForANamedCatalogAndCreatesMainOnce() async throws {
        let f = Fixture()
        f.coordinator.start()
        f.coordinator.start()
        f.engine.updates.continuation.yield(.empty)
        f.deny(4)
        try await waitUntil { f.shelf.isVisible }
        #expect(f.menu.needsAccessibility)
        #expect(!f.shelf.catalog.hasAccessibility)
        #expect(f.shelf.catalog.unnamedNotchZoneCount == 4)
        #expect(f.events.hasCompletedFirstLaunch)
        #expect(f.events.requests == 0)
        #expect(f.events.listeners.isEmpty)
        #expect(f.storeOpens == 0)

        f.events.pressed(.toggleShelf)
        f.deny(5)
        try await waitUntil { f.shelf.catalog.unnamedNotchZoneCount == 5 }
        #expect(!f.shelf.isVisible)
        f.menu.onShowShelf()
        f.menu.onShowShelf()
        #expect(f.shelf.presentations == 2)
        f.shelf.onAllowAccessibility()
        #expect(f.events.requests == 1)
        #expect(f.events.watchChanges == [true])
        f.events.grant(true)
        #expect(f.storeOpens == 0)

        let visible = item("Visible", .visible), behind = item("Behind")
        f.publish([behind, visible])
        try await waitUntil { !f.applier.snapshots.isEmpty }
        let main = try #require(f.applier.snapshots.last?.activeBartop)
        #expect(main.name == "Main")
        #expect(main.menuBar == [visible.key])
        #expect(main.shelf == [behind.key])
        #expect(main.hidden.isEmpty)
        #expect(!f.menu.needsAccessibility)
        #expect(f.menu.activeID == main.id)
        #expect(f.shelf.items == [behind])
        #expect(f.shelf.isVisible)
        #expect(f.events.watchChanges == [true, false])
        f.publish([behind, visible, item("New")])
        try await waitUntil { f.shelf.items.count == 2 }
        #expect(f.storeOpens == 1)
        #expect(f.events.listeners.count == 1)
        #expect(f.applier.snapshots.last?.activeBartop.id == main.id)
    }

    @Test func menuExplainsHowToReplaceAnOlderCopyOnlyWhileDenied() {
        var titles: [String] = []
        let icon = OwnIcon(installMenu: { titles = $0.items.map(\.title) })
        for missing in [true, false, true] {
            icon.update(bartops: [], activeID: nil, manager: .resumed, needsAccessibility: missing, shortcuts: .init())
            #expect(titles.contains { $0.contains("older BarFlow") } == missing)
            #expect(titles.contains { $0.contains("add this copy") } == missing)
        }
    }

    @Test func returningLaunchAndOutsideDismissal() async throws {
        let f = Fixture()
        f.events.hasCompletedFirstLaunch = true
        f.coordinator.start()
        f.deny(2)
        try await waitUntil { !f.shelf.catalog.hasAccessibility }
        #expect(!f.shelf.isVisible)
        f.events.pressed(.toggleShelf)
        #expect(f.shelf.isVisible)
        f.shelf.onAllowAccessibility()
        f.shelf.hide() // Outside click, Escape or Space change within ShelfController.
        try await waitUntil { f.events.watchChanges == [true, false] }
        f.events.pressed(.toggleShelf)
        #expect(f.shelf.isVisible)
        f.events.pressed(.toggleShelf)
        #expect(!f.shelf.isVisible)
    }

    @Test func switcherRefreshesRunningItemsOnCatalogChanges() async throws {
        let f = Fixture()
        let mail = item("Mail"), stopped = item("Mail", running: false)
        let main = Bartop(name: "Main", shelf: [mail.key, .app("Absent")])
        try f.files.externalEdit(SettingsFile(bartops: [main]))
        f.coordinator.start()
        f.publish([stopped])
        try await waitUntil { f.menu.activeID == main.id }
        f.events.pressed(.nextBartop)
        f.publish([mail])
        try await waitUntil { f.switcher.itemImages[mail.key] === f.images.picture }
        f.publish([stopped])
        try await waitUntil { f.switcher.itemImages.isEmpty }
        #expect(f.images.requests == [mail])
    }

    @Test func switcherSkipsIdleCatalogUpdatesAndNamePills() async throws {
        let f = Fixture()
        let mail = item("Mail", .visible), notes = item("Notes", .visible)
        let main = Bartop(name: "Main", shelf: [mail.key, notes.key])
        try f.files.externalEdit(SettingsFile(bartops: [main]))
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.menu.activeID == main.id }
        f.events.pressed(.switchToBartop(1))
        f.publish([notes])
        try await waitUntil { f.shelf.catalog.items == [notes] }
        let tap = try #require(f.events.listeners.first)
        tap.input.continuation.yield(.flagsChanged([.control, .option]))
        try await waitUntil { f.switcher.chordHeld }
        #expect(f.images.requests.isEmpty)

        f.events.pressed(.nextBartop)
        try await waitUntil { f.switcher.itemImages[notes.key] != nil }
        tap.input.continuation.yield(.flagsChanged([]))
        try await waitUntil { !f.switcher.chordHeld }
        f.publish([mail])
        try await waitUntil { f.switcher.itemImages.isEmpty && f.shelf.catalog.items == [mail] }
        #expect(f.images.requests == [notes])
    }

    @Test func switcherCancelsAnObsoleteRequestAndKeepsTheNewPicture() async throws {
        let f = Fixture()
        let mail = item("Mail"), notes = item("Notes")
        let main = Bartop(name: "Main", shelf: [mail.key, notes.key])
        try f.files.externalEdit(SettingsFile(bartops: [main]))
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.menu.activeID == main.id }
        f.images.holdNext = true
        f.events.pressed(.nextBartop)
        try await waitUntil { f.images.release != nil }
        do {
            defer { f.images.release?.resume() }
            f.publish([mail])
            f.publish([notes])
            try await waitUntil { f.switcher.itemImages[notes.key] != nil }
        }
        try await waitUntil { f.images.release == nil }
        #expect(f.images.cancelled == [mail.key])
        #expect(f.images.requests == [mail, notes])
        #expect(Set(f.switcher.itemImages.keys) == [notes.key])
    }

    @Test func switcherOnlyRequestsDistinctCardPreviewsAndFollowsBartopEdits() async throws {
        let f = Fixture()
        let items = (1...9).map { item("App\($0)") }
        let keys = items.map(\.key)
        let main = Bartop(name: "Main", menuBar: [keys[8]], shelf: Array(keys.prefix(7)), hidden: [keys[7]])
        let work = Bartop(name: "Work", menuBar: [keys[8]], shelf: Array(keys[1...3]) + Array(keys[5...7]),
                          hidden: [keys[0], keys[4]])
        try f.files.externalEdit(SettingsFile(bartops: [main, work]))
        f.coordinator.start()
        f.publish(items)
        try await waitUntil { f.menu.activeID == main.id }
        f.events.pressed(.previousBartop)
        f.events.pressed(.nextBartop)
        // Cards preview their Shelf; an item on both cards is captured once.
        let expected = Set(keys.prefix(4) + keys[5...7])
        try await waitUntil { Set(f.switcher.itemImages.keys) == expected }
        #expect(f.images.requests.count == expected.count)
        #expect(Set(f.images.requests.map(\.key)) == expected)

        try await f.store?.move(keys[0], to: .hidden)
        try await waitUntil { Set(f.switcher.itemImages.keys) == Set(keys[1...7]) }
        #expect(f.switcher.itemImages[keys[4]] === f.images.picture)
        #expect(f.images.requests.count == expected.count + 1)
    }

    @Test func releaseCommitsAndDigitsFlashOnlyTheNamePill() async throws {
        let f = Fixture()
        let a = Bartop(name: "Main"), b = Bartop(name: "Work")
        try f.files.externalEdit(SettingsFile(bartops: [a, b]))
        f.coordinator.start()
        f.publish([])
        try await waitUntil { f.menu.activeID == a.id }
        let tap = try #require(f.events.listeners.first)
        tap.input.continuation.yield(.flagsChanged([.control, .option]))
        try await waitUntil { f.switcher.chordHeld }
        f.events.pressed(.nextBartop)
        #expect(f.switcher.effects == [.show(highlightedIndex: 1)])
        #expect(await f.store?.snapshot.activeBartop.id == a.id)
        tap.input.continuation.yield(.flagsChanged([.control]))
        try await waitUntil { f.menu.activeID == b.id }
        #expect(await f.store?.snapshot.activeBartop.id == b.id)
        f.switcher.effects.removeAll()
        f.events.pressed(.switchToBartop(1))
        try await waitUntil { f.menu.activeID == a.id }
        #expect(f.switcher.effects == [.commit(a.id), .flashNamePill(a.id)])
        #expect(!f.shelf.isVisible)

        // The chord was already down when the tap started. Its first flags event is the release.
        f.events.pressed(.previousBartop)
        tap.input.continuation.yield(.flagsChanged([]))
        try await waitUntil { f.menu.activeID == b.id }
        // Switching changes only what the Shelf shows: nothing was arranged after the start.
        #expect(f.applier.snapshots.map(\.activeBartop.id) == [a.id])
    }

    @Test func managerPausesApplyingUntilResumeIncludingExternalReloads() async throws {
        let f = Fixture()
        f.coordinator.start()
        f.events.manager(.pausedForManager("Other"))
        f.publish([item("Mail")])
        try await waitUntil { f.menu.activeID != nil }
        #expect(f.menu.manager == .pausedForManager("Other"))
        #expect(f.applier.snapshots.isEmpty)

        let b = Bartop(name: "Work", hidden: [.app("Mail")])
        try f.files.externalEdit(SettingsFile(bartops: [b]))
        try await waitUntil { f.menu.activeID == b.id }
        #expect(f.shelf.items.isEmpty)
        #expect(f.applier.snapshots.isEmpty)
        f.events.manager(.resumed)
        #expect(f.menu.manager == .resumed)
        #expect(f.applier.snapshots.map(\.activeBartop) == [b])
        let c = Bartop(name: "Personal", shelf: [.app("Mail")])
        try f.files.externalEdit(SettingsFile(bartops: [c]))
        try await waitUntil { f.menu.activeID == c.id }
        #expect(f.applier.snapshots.map(\.activeBartop) == [b, c])
        #expect(f.shelf.items == [item("Mail")])
    }

    @Test func shelfUsesBartopOrderThenNewItemsAndExcludesHidden() async throws {
        let f = Fixture()
        let a = item("A"), b = item("B"), c = item("C", .visible), d = item("D", .offScreen)
        let visible = item("Menu bar", .visible), hidden = item("Hidden"), stopped = item("Quit", running: false)
        let layout = Bartop(name: "Reading", menuBar: [visible.key], shelf: [b.key, a.key], hidden: [hidden.key])
        try f.files.externalEdit(SettingsFile(bartops: [layout]))
        f.coordinator.start()
        f.publish([a, b, hidden, visible])
        try await waitUntil { f.menu.activeID == layout.id }
        f.publish([c, a, hidden, d, visible, stopped, b])
        try await waitUntil { f.shelf.items.count == 4 }
        #expect(f.shelf.items == [b, a, c, d])
        #expect(f.shelf.keys == [b.key, a.key, c.key, d.key])
    }

    @Test(arguments: [false, true])
    func shelfOpensTheSelectedMenuBarItemAndHandlesAnOrdinaryFailure(menuBarHidden: Bool) async throws {
        let f = Fixture(), mail = item("Mail")
        f.coordinator.start()
        f.engine.publish(ItemCatalog(items: [mail], menuBarHidden: menuBarHidden, geometry: f.display))
        try await waitUntil { f.shelf.items == [mail] }
        if menuBarHidden { #expect(f.applier.snapshots.isEmpty) }
        f.events.pressed(.toggleShelf)
        #expect(f.shelf.isVisible)
        let selected = try #require(f.shelf.items.first)
        f.shelf.onOpen(selected)
        try await waitUntil { f.engine.opened.withLock { $0 == [selected.key] } }
        f.engine.openError.withLock { $0 = .timedOut }
        f.shelf.onOpen(selected)
        try await waitUntil { f.shelf.failedOpens == 1 }
        #expect(f.engine.opened.withLock { $0 } == [selected.key, selected.key])
        #expect(f.shelf.catalog.hasAccessibility)
        #expect(f.events.requests == 0)
    }

    @Test func openingWithoutAccessibilityShowsTheAskWithoutPrompting() async throws {
        let f = Fixture(), mail = item("Mail")
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.shelf.items == [mail] }
        f.engine.openError.withLock { $0 = .needsAccessibility }
        f.shelf.onOpen(mail)
        try await waitUntil { f.shelf.isVisible && !f.shelf.catalog.hasAccessibility }
        #expect(f.engine.opened.withLock { $0 } == [mail.key])
        #expect(f.shelf.catalog.unnamedNotchZoneCount == 1)
        #expect(f.events.requests == 0)
        f.deny(3)
        try await waitUntil { f.shelf.catalog.unnamedNotchZoneCount == 3 }
        #expect(f.shelf.presentations == 1)
        f.publish([mail])
        try await waitUntil { f.shelf.items == [mail] }
        #expect(f.events.listeners.count == 2)
        #expect(f.storeOpens == 1)
    }
    /// A Bartop switch changes what the Shelf shows and moves nothing: moving even six items
    /// took 8–11 s of drags (log 2026-12-15 23:22:57). Edits still move items.
    @Test func switchMovesNothingAndEditsApplyEngineMovesIgnoringCatalogJitter() async throws {
        let f = Fixture(), mail = item("Mail")
        let main = Bartop(name: "Main", shelf: [mail.key]), work = Bartop(name: "Work", hidden: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [main, work]))
        f.useEngineApplier = true
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.completedBatches == 1 }
        #expect(f.shelf.keys == [mail.key])
        f.menu.onSelectBartop(work.id)
        try await waitUntil { f.menu.activeID == work.id && f.shelf.keys.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        #expect(f.engine.batches.count == 1)
        #expect(f.shelf.hidden == [mail.key])
        #expect(!f.menu.needsAccessibility)
        f.shelf.onEdit?(mail.key, .menuBar, 0)
        try await waitUntil { f.completedBatches >= 2 && f.engine.batches.last?.isEmpty == false }
        #expect(await f.store?.snapshot.activeBartop.menuBar == [mail.key])
        #expect(f.shelf.menuBar == [mail.key])
        #expect(f.engine.batches.last == [ItemMove(mail.key, to: .menuBar, at: 0)])

        let moved = item("Mail", .visible)
        f.publish([moved])
        try await waitUntil { f.shelf.catalog.items == [moved] }
        let count = f.engine.batches.count
        f.menu.onSelectBartop(main.id)
        try await waitUntil { f.menu.activeID == main.id }
        try await Task.sleep(for: .milliseconds(50))
        #expect(f.engine.batches.count == count)
    }

    /// Near the notch macOS re-lays out items when a width changes, so an applied bar can drift
    /// (live run 21 left Codex visible). A bar that stays wrong is re-applied, at most three times.
    @Test func aDriftedBarIsReappliedAfterADelayAtMostThreeTimesInARow() async throws {
        let f = Fixture(), mail = item("Mail")
        try f.files.externalEdit(SettingsFile(bartops: [Bartop(name: "Main", shelf: [mail.key])]))
        f.driftDelay = .milliseconds(40)
        f.useEngineApplier = true
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.completedBatches == 1 }
        // A batch counts once its move ends, but the applier then checks that the bar settled,
        // which frees the budget. Drift that lands before that check is charged to the first
        // apply, leaving two retries instead of three (seen under load on CI runners).
        try await waitUntil { f.engineApplier?.isIdle == true }
        // One update only: a static bar sends no more, so the applier must come back by itself
        // (live run 22 dropped the request and never re-applied).
        let drifted = item("Mail", .visible)
        f.publish([drifted])
        #expect(f.completedBatches == 1)
        try await waitUntil { f.completedBatches == 4 }
        try await Task.sleep(for: .milliseconds(150))
        f.publish([drifted])
        try await Task.sleep(for: .milliseconds(100))
        #expect(f.completedBatches == 4)
        #expect(f.engine.batches.last == [ItemMove(mail.key, to: .notchZone, at: 0)])
    }

    @Test func equalBartopsShareAnApplyButNewDisplayGeometryAlignsDividers() async throws {
        let f = Fixture(), mail = item("Mail")
        let main = Bartop(name: "Main", shelf: [mail.key]), work = Bartop(name: "Work", shelf: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [main, work]))
        f.useEngineApplier = true
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.completedBatches == 1 }
        f.menu.onSelectBartop(work.id)
        try await waitUntil { f.menu.activeID == work.id }
        let wider = MenuBarGeometry(screenFrame: f.display.screenFrame, notch: f.display.notch,
                                    menuBarHeight: 32, fixedItemsMinX: 1380)
        f.publish([mail], geometry: wider)
        try await waitUntil { f.shelf.catalog.geometry == wider && f.completedBatches >= 2 }
        #expect(f.engine.batches == [[], []])
    }

    @Test func onlyLatestPendingBartopRunsAndUsesPostBatchCatalog() async throws {
        let f = Fixture(), mail = item("Mail", .visible)
        let a = Bartop(name: "Hidden", hidden: [mail.key])
        let b = Bartop(name: "Shelf", shelf: [mail.key])
        let c = Bartop(name: "Menu bar", menuBar: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [a, b, c]))
        f.useEngineApplier = true
        f.engine.holdNextBatch = true
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.engine.releaseBatch != nil }
        // Two edits while the first batch runs: only the latest is applied afterwards.
        try await f.store?.move(mail.key, to: .shelf)
        try await waitUntil { f.shelf.keys == [mail.key] }
        try await f.store?.move(mail.key, to: .menuBar)
        try await waitUntil { f.shelf.menuBar == [mail.key] }
        #expect(f.engine.batches == [[ItemMove(mail.key, to: .offScreen, at: 0)]])
        // The engine has published A's positions. Its subscription may still be catching up.
        f.engine.latest.withLock { $0 = ItemCatalog(items: [item("Mail", .offScreen)], geometry: f.display) }
        f.engine.releaseBatch?.resume()
        try await waitUntil { f.completedBatches == 2 }
        #expect(f.engine.batches == [[ItemMove(mail.key, to: .offScreen, at: 0)], [ItemMove(mail.key, to: .menuBar, at: 0)]])
    }

    @Test func managerAndAccessibilityGateMovesIncludingPendingRequests() async throws {
        let f = Fixture(), mail = item("Mail")
        let a = Bartop(name: "Main", shelf: [mail.key]), b = Bartop(name: "Work", hidden: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [a, b]))
        f.useEngineApplier = true
        f.coordinator.start()
        f.events.manager(.pausedForManager("Other"))
        f.publish([mail])
        try await waitUntil { f.menu.activeID == a.id }
        #expect(f.engine.batches.isEmpty)
        f.engine.holdNextBatch = true
        f.events.manager(.resumed)
        try await waitUntil { f.engine.releaseBatch != nil }
        try await f.store?.move(mail.key, to: .hidden)
        try await waitUntil { f.shelf.hidden == [mail.key] }
        f.deny(1)
        try await waitUntil { !f.shelf.catalog.hasAccessibility }
        #expect(f.menu.needsAccessibility)
        f.engine.releaseBatch?.resume()
        try await waitUntil { f.completedBatches == 1 }
        f.events.manager(.pausedForManager("Other"))
        f.events.manager(.resumed)
        #expect(f.engine.batches == [[]])
        f.publish([mail])
        try await waitUntil { f.completedBatches == 2 }
        #expect(!f.menu.needsAccessibility)
        #expect(f.engine.batches.last == [ItemMove(mail.key, to: .offScreen, at: 0)])
    }

    @Test func displayOverflowAndDiscoveredItemsReachTheShelf() async throws {
        let f = Fixture(), a = item("A", .visible), b = item("B", .visible), c = item("C"), d = item("D")
        let main = Bartop(name: "Main", menuBar: [a.key, b.key], shelf: [c.key])
        let work = Bartop(name: "Work", menuBar: [c.key], hidden: [a.key, b.key])
        try f.files.externalEdit(SettingsFile(bartops: [main, work]))
        f.useEngineApplier = true
        f.coordinator.start()
        f.publish([a, b, c])
        try await waitUntil { f.completedBatches == 1 }
        #expect(f.shelf.keys == [c.key])
        let narrow = MenuBarGeometry(screenFrame: f.display.screenFrame, notch: f.display.notch,
                                     menuBarHeight: 32, fixedItemsMinX: 736)
        f.publish([a, b, c, d], geometry: narrow)
        // The narrow bar and D's discovery are one apply or two, depending on timing: wait for
        // the outcome, not for an exact count it can pass (seen at 3 under load on CI runners).
        try await waitUntil {
            f.completedBatches >= 2 && f.shelf.keys == [a.key, c.key, d.key] && f.engineApplier?.isIdle == true
        }
        #expect(f.shelf.keys == [a.key, c.key, d.key])
        #expect(f.shelf.doesntFit == [a.key])
        #expect(f.shelf.newItems == [d.key])
        // Work had C on its own row; the shared row moved it to Work's Shelf.
        #expect(await f.store?.snapshot.settings.bartops.map(\.shelf) == [[c.key, d.key], [c.key, d.key]])
        f.shelf.onEdit?(d.key, .shelf, 1) // After overflow, before C.
        try await waitUntil { f.shelf.keys == [a.key, d.key, c.key] }
        #expect(await f.store?.snapshot.activeBartop.shelf == [d.key, c.key])
    }

    @Test func settingsReusesItsControllerAndOutsideShortcutChangesReachTheListener() async throws {
        let f = Fixture()
        f.coordinator.start()
        f.publish([])
        try await waitUntil { f.menu.activeID != nil }
        f.menu.onShowSettings()
        f.menu.onShowSettings()
        #expect(f.settingsCreations == 1)
        #expect(f.settings.presentations == 2)
        let shift = Shortcut.Modifiers.shift
        try await f.store?.setShortcuts(["switcherModifiers": String(shift.rawValue)])
        try await waitUntil { f.events.bindings.last?.switcherModifiers == shift }
        let listener = try #require(f.events.listeners.first)
        listener.input.continuation.yield(.flagsChanged(shift))
        try await waitUntil { f.switcher.chordHeld }
        #expect(SpacingPreset.default.launchArguments == ["-NSStatusItemSpacing", "16", "-NSStatusItemSelectionPadding", "16"])
        #expect(SpacingPreset.compact.launchArguments == ["-NSStatusItemSpacing", "12", "-NSStatusItemSelectionPadding", "10"])
        #expect(SpacingPreset.tight.launchArguments == ["-NSStatusItemSpacing", "4", "-NSStatusItemSelectionPadding", "4"])
    }

    @Test func watchedItemsFollowPermissionAndEnvironmentChanges() async throws {
        let f = Fixture(), mail = item("Mail")
        let main = Bartop(name: "Main", shelf: [mail.key], watchedItems: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [main]))
        f.useEngineApplier = true
        var notifications: [ItemKey] = []
        f.coordinator.onItemChanged = { notifications.append($0) }
        f.coordinator.start()
        f.publish([mail])
        try await waitUntil { f.events.recordingChanged != nil && f.completedBatches == 1 }
        #expect(f.watcher.keys.isEmpty)
        f.events.screenRecording = true
        f.events.recordingChanged?()
        #expect(f.watcher.keys == [mail.key])
        f.watcher.onItemChanged(mail.key)
        #expect(notifications == [mail.key])
        var environment = ItemWatchEnvironment()
        environment.appearance.isDark = true
        environment.appearance.displayRevision = 1
        environment.displayAsleep = true
        f.events.environmentChanged?(environment)
        #expect(f.watcher.environment == environment)
        f.engine.publish(ItemCatalog(items: [mail], menuBarHidden: true, geometry: f.display))
        try await waitUntil { f.watcher.environment.menuBarHidden }
        f.events.screenRecording = false
        f.events.recordingChanged?()
        #expect(f.watcher.keys.isEmpty)
        try await f.store?.setWatchedItems([])
        try await waitUntil { f.events.recordingChanged == nil }
    }

    @Test func watchActionIsPerBartopAndSamplesOnlyRunningItemsBehindTheNotch() async throws {
        let f = Fixture(), mail = item("Mail"), offScreen = item("Mail", .offScreen)
        let main = Bartop(name: "Main", shelf: [mail.key])
        let work = Bartop(name: "Work", shelf: [mail.key])
        try f.files.externalEdit(SettingsFile(bartops: [main, work]))
        f.coordinator.start()
        f.publish([offScreen])
        try await waitUntil { f.menu.activeID == main.id }
        f.shelf.onToggleWatching?(mail.key)
        #expect(f.alerts.explanations == 1)
        #expect(await f.store?.snapshot.activeBartop.watchedItems.isEmpty == true)
        f.events.screenRecording = true
        f.shelf.onToggleWatching?(mail.key)
        try await waitUntil { f.shelf.watchedItems == [mail.key] }
        #expect(f.watcher.keys.isEmpty)
        f.publish([mail])
        try await waitUntil { f.watcher.keys == [mail.key] }
        for unavailable in [item("Mail", .visible), item("Mail", running: false)] {
            f.publish([unavailable])
            try await waitUntil { f.watcher.keys.isEmpty }
            f.publish([mail])
            try await waitUntil { f.watcher.keys == [mail.key] }
        }
        f.menu.onSelectBartop(work.id)
        try await waitUntil { f.menu.activeID == work.id }
        #expect(f.shelf.watchedItems.isEmpty && f.watcher.keys.isEmpty)
        f.menu.onSelectBartop(main.id)
        try await waitUntil { f.watcher.keys == [mail.key] }
        f.shelf.onToggleWatching?(mail.key)
        try await waitUntil { f.shelf.watchedItems.isEmpty }
        #expect(f.watcher.keys.isEmpty)
    }

    @Test func aNewerSettingsFileStaysReadOnlyWithoutARecoveryOffer() async throws {
        let f = Fixture(), mail = item("Mail")
        let current = f.files.directory.appending(path: "Settings.json")
        let newer = Data(#"{"schemaVersion":101}"#.utf8)
        try f.files.writeMacState(newer, to: current)
        try f.files.writeMacState(SettingsFile(bartops: [Bartop(name: "Old")]).encoded(), to: current.appendingPathExtension("1"))
        f.alerts.choice = .restoreLatest
        f.coordinator.start()
        f.publish([mail])
        // The coordinator holds applying while the file is unreadable; give it time to (not) offer.
        try await Task.sleep(for: .milliseconds(800))
        #expect(f.alerts.offered.isEmpty)
        #expect(try f.files.read(current) == newer)
    }

    @Test func startFreshSeedsMainFromRunningItemsAfterCorruption() async throws {
        let f = Fixture(), mail = item("Mail"), clock = item("Clock", .visible)
        let current = f.files.directory.appending(path: "Settings.json")
        try f.files.writeMacState(Data("damaged".utf8), to: current)
        f.alerts.choice = .startFresh
        f.coordinator.start()
        f.publish([mail, clock, item("Stopped", running: false)])
        try await waitUntil { f.applier.snapshots.last?.fileStatus == .writable }
        #expect(f.alerts.offered.count == 1)
        #expect(f.alerts.latest == nil)
        let bytes = try #require(try f.files.read(current))
        let restored = try SettingsFile.decode(bytes)
        #expect(restored.bartops.count == 1)
        #expect(restored.bartops[0].name == "Main")
        #expect(restored.bartops[0].menuBar == [clock.key])
        #expect(restored.bartops[0].shelf == [mail.key])
    }

    @Test func quitDuringRecoveryLeavesFileUntouchedAndAsksOnlyOnce() async throws {
        let f = Fixture(), current = f.files.directory.appending(path: "Settings.json")
        let corrupt = Data("damaged".utf8)
        try f.files.writeMacState(corrupt, to: current)
        f.coordinator.start()
        f.publish([])
        try await waitUntil { f.alerts.quits == 1 }
        try await f.store?.setSpacing(.compact)
        f.publish([item("Mail")])
        try await waitUntil { f.shelf.catalog.items.count == 1 }
        #expect(f.alerts.offered.count == 1)
        #expect(f.applier.snapshots.isEmpty)
        #expect(try f.files.read(current) == corrupt)
    }

    @Test func menuReceivesAnUpdateActionOnlyWhenSupplied() {
        let withoutUpdater = Fixture()
        withoutUpdater.coordinator.start()
        #expect(withoutUpdater.menu.checkForUpdates == nil)

        let f = Fixture()
        var checks = 0
        f.checkForUpdates = { checks += 1 }
        f.coordinator.start()
        f.menu.checkForUpdates?()
        #expect(checks == 1)
    }

    @Test func ownIconOffersEditBartopRightAfterShowShelf() {
        var titles: [String] = []
        let icon = OwnIcon(installMenu: { menu in titles = menu.items.map(\.title) })
        icon.update(bartops: [], activeID: nil, manager: .resumed, shortcuts: .init())
        #expect(titles.prefix(2) == ["Show Shelf", "Edit Bartop…"])
    }

    @Test func editBartopOpensTheShelfInEditMode() async throws {
        let f = Fixture()
        f.coordinator.start()
        f.publish([item("Mail")])
        try await waitUntil { f.shelf.catalog.items.count == 1 }
        f.menu.onEditBartop()
        #expect(f.shelf.isVisible)
        #expect(f.shelf.editingPresentations == 1)
    }

    /// Settings can only describe an opening animation; this plays it on the real Shelf.
    @Test func previewShelfReplaysTheOpeningEvenWhenTheShelfIsOpen() async throws {
        let f = Fixture()
        f.coordinator.start()
        f.publish([item("Mail")])
        try await waitUntil { f.shelf.catalog.items.count == 1 }
        f.coordinator.previewShelf()
        #expect(f.shelf.isVisible && f.shelf.presentations == 1)
        f.coordinator.previewShelf()
        try await waitUntil { f.shelf.presentations == 2 }
        #expect(f.shelf.isVisible)
    }

    @Test func ownIconPlacesCheckForUpdatesImmediatelyAboveQuit() {
        var titles: [String] = []
        let icon = OwnIcon(installMenu: { menu in titles = menu.items.map(\.title) })
        icon.update(bartops: [], activeID: nil, manager: .resumed, shortcuts: .init())
        #expect(titles.suffix(2) == ["Settings…", "Quit BarFlow"])
        icon.checkForUpdates = {}
        icon.update(bartops: [], activeID: nil, manager: .resumed, shortcuts: .init())
        #expect(titles.suffix(2) == ["Check for Updates…", "Quit BarFlow"])
    }

    @Test func applyIntervalSpansTheEngineBatchAndClosesOnFailure() async throws {
        let f = Fixture()
        f.useEngineApplier = true
        f.engine.holdNextBatch = true
        f.engine.batchError = .needsAccessibility
        f.coordinator.start()
        f.publish([item("Mail")])
        try await waitUntil { f.engine.releaseBatch != nil }
        #expect(f.intervalsStarted == 1 && f.intervalsEnded == 0)
        f.engine.releaseBatch?.resume()
        try await waitUntil { f.intervalsEnded == 1 }
        #expect(f.intervalsStarted == 1)
        #expect(f.completedBatches == 1)
    }

}

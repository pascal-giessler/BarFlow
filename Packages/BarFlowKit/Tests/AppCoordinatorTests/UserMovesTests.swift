import AppShell
import BartopStore
import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@MainActor
private final class DragFixture {
    let a = ItemKey.app("A"), b = ItemKey.app("B"), c = ItemKey.app("C")
    let engine = FakeEngine()
    let events = FakeEvents()
    let shelf = FakeShelf()
    let observer = FakeDragObserver()
    let applier = DragRecordingApplier()
    let store: BartopStore
    let coordinator: AppCoordinator
    var pendingRead: CheckedContinuation<ItemCatalog, Never>?
    let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1200, height: 900),
                                   notch: 540...660, menuBarHeight: 32, fixedItemsMinX: 1150)

    init() async throws {
        let files = MemoryFiles()
        let store = try await BartopStore.open(visible: [a, b], behindNotch: [c], applicationSupport: files.directory, files: files)
        self.store = store
        coordinator = AppCoordinator(engine: engine, shelf: shelf, menu: FakeMenu(), events: events,
                                     applier: applier, makeDragObserver: { [observer] in observer }, alerts: FakeAlerts(),
                                     makeSettings: { _, _, _ in WindowlessSettings() }, openStore: { _, _ in store },
                                     makeSwitcher: { _ in WindowlessSwitcher() })
        engine.onRefresh = { [weak self] in
            guard let self else { return .empty }
            return await withCheckedContinuation { pendingRead = $0 }
        }
        coordinator.start()
        publish(bar: [a, b], parked: [c])
        try await wait { !self.applier.applied.isEmpty }
    }

    func catalog(bar: [ItemKey], parked: [ItemKey]) -> ItemCatalog {
        func items(_ keys: [ItemKey], x: Int, zone: Zone) -> [MenuBarItem] {
            keys.enumerated().map { index, key in
                MenuBarItem(key: key, appName: key.description, title: nil,
                            frame: CGRect(x: x + index * 24, y: 0, width: 24, height: 32), zone: zone)
            }
        }
        return ItemCatalog(items: items(parked, x: 510, zone: .notchZone) + items(bar, x: 800, zone: .visible),
                           geometry: geometry)
    }

    func publish(bar: [ItemKey], parked: [ItemKey]) {
        engine.publish(catalog(bar: bar, parked: parked))
    }

    func finishRead(_ sample: ItemCatalog) throws {
        let reply = try #require(pendingRead)
        pendingRead = nil
        reply.resume(returning: sample)
    }

    func settle(bar: [ItemKey], parked: [ItemKey]) throws {
        let sample = catalog(bar: bar, parked: parked)
        engine.publish(sample)
        try finishRead(sample)
    }

    func begin(at point: CGPoint = CGPoint(x: 811, y: 16)) async throws {
        observer.send(.userDragBegan(at: point))
        try await wait { self.applier.invalidations > 0 }
    }

    func drop() async throws {
        observer.send(.userDragEnded(at: .now))
        try await wait { self.pendingRead != nil }
    }

    func wait(for timeout: Duration = .seconds(4), _ condition: () -> Bool,
              at location: SourceLocation = #_sourceLocation) async throws {
        let clock = ContinuousClock(), deadline = ContinuousClock.now + timeout
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), sourceLocation: location)
    }
}

@Suite @MainActor struct UserMovesTests {
    @Test func draggingAAfterBWaitsForTheSettledCatalogAndNewBartop() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        let applied = f.applier.applied.count
        try await f.begin()
        f.publish(bar: [f.b], parked: [f.c, f.a])
        try await f.wait { f.shelf.catalog[f.a]?.zone == .notchZone }
        try await f.drop()
        #expect(await f.store.snapshot.activeBartop == original)
        #expect(f.applier.applied.count == applied)

        f.publish(bar: [f.a], parked: [f.b, f.c])
        try await f.wait { f.shelf.catalog[f.b]?.zone == .notchZone }
        try f.settle(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.applier.applied.last?.menuBar == [f.b, f.a] }
        let updated = await f.store.snapshot.activeBartop
        #expect(updated.menuBar == [f.b, f.a])
        #expect(updated.shelf == [f.c])
        #expect(f.applier.applied.dropFirst(applied).allSatisfy { $0 == updated })
    }

    @Test func draggingIntoTheNotchZoneAppendsToTheShelf() async throws {
        let f = try await DragFixture()
        try await f.begin()
        try await f.drop()
        try f.settle(bar: [f.b], parked: [f.a, f.c])
        try await f.wait { f.shelf.keys == [f.c, f.a] }
        let result = await f.store.snapshot.activeBartop
        #expect(result.menuBar == [f.b])
        #expect(result.shelf == [f.c, f.a])
    }

    @Test func droppingBetweenTheNotchAndNearDividerSavesToTheShelf() async throws {
        let f = try await DragFixture()
        try await f.begin()
        try await f.drop()
        let frame = CGRect(x: 700, y: 0, width: 24, height: 32)
        let item = MenuBarItem(key: f.a, appName: "A", title: nil, frame: frame,
                               zone: f.geometry.zone(of: frame), side: .shelf)
        #expect(item.zone == .visible)
        let rest = f.catalog(bar: [f.b], parked: [f.c])
        try f.finishRead(ItemCatalog(items: (rest.items + [item]).sorted { $0.frame.minX < $1.frame.minX },
                                     geometry: f.geometry))
        try await f.wait { f.applier.applied.last?.shelf == [f.c, f.a] }
        #expect(await f.store.snapshot.activeBartop.menuBar == [f.b])
    }

    @Test func savesFromAFreshReadWhenFinalPositionsWerePublishedBeforeMouseUp() async throws {
        let f = try await DragFixture()
        try await f.begin()
        f.publish(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.shelf.catalog.items.last?.key == f.a }
        try await f.drop()
        try f.finishRead(f.catalog(bar: [f.b, f.a], parked: [f.c]))
        try await f.wait(for: .seconds(1)) { f.applier.applied.last?.menuBar == [f.b, f.a] }
        #expect(await f.store.snapshot.activeBartop.menuBar == [f.b, f.a])
    }

    @Test func bringingAShelfItemBetweenVisibleItemsPreservesAbsentAndHiddenEntries() async throws {
        let f = try await DragFixture()
        let absent = ItemKey.app("Absent"), hidden = ItemKey.app("Hidden")
        try await f.store.move(absent, to: .menuBar, at: 1)
        try await f.store.move(hidden, to: .hidden)
        try await f.wait { f.applier.applied.last?.hidden == [hidden] }
        try await f.begin(at: CGPoint(x: 519, y: 16))
        try await f.drop()
        try f.settle(bar: [f.a, f.c, f.b], parked: [])
        try await f.wait { f.shelf.menuBar == [f.a, f.c, f.b] }
        let result = await f.store.snapshot.activeBartop
        #expect(result.menuBar == [f.a, absent, f.c, f.b])
        #expect(result.shelf.isEmpty)
        #expect(result.hidden == [hidden])
    }

    @Test func aDragOutsideTheItemsDoesNotAdoptAnotherAppsReorder() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        let applied = f.applier.applied.count
        try await f.begin(at: CGPoint(x: 100, y: 16))
        try await f.drop()
        try f.settle(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.applier.applied.count > applied }
        #expect(await f.store.snapshot.activeBartop == original)
    }

    @Test func engineBatchWithoutAUserDragPreservesBartopAndReconcilesDrift() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        let applied = f.applier.applied.count
        try await f.engine.perform([ItemMove(f.a, to: .menuBar, at: 1)])
        f.publish(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.applier.applied.count > applied }
        #expect(await f.store.snapshot.activeBartop == original)
        #expect(f.applier.applied.last == original)
    }

    @Test func aDropBackInPlaceDoesNotSavePreexistingDrift() async throws {
        let f = try await DragFixture()
        f.publish(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.shelf.catalog.items.last?.key == f.a }
        let original = await f.store.snapshot
        let applied = f.applier.applied.count
        try await f.begin()
        try await f.drop()
        try f.settle(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.applier.applied.count > applied }
        #expect(await f.store.snapshot == original)
    }

    @Test func aMissingPostDropCatalogNeverPersistsAnInFlightSample() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        let applied = f.applier.applied.count
        try await f.begin()
        f.publish(bar: [f.b], parked: [f.a, f.c])
        try await f.wait { f.shelf.catalog[f.a]?.zone == .notchZone }
        try await f.drop()
        try await f.wait(for: .seconds(10)) { f.applier.applied.count > applied }
        #expect(await f.store.snapshot.activeBartop == original)
        #expect(f.applier.applied.last == original)
        try f.finishRead(f.catalog(bar: [f.b], parked: [f.a, f.c]))
    }

    @Test func aBartopSwitchWhileWaitingDiscardsTheOldDrop() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        try await f.begin()
        try await f.drop()
        let otherID = try await f.store.create(name: "Other")
        try await f.wait { f.applier.applied.last?.id == otherID }
        f.publish(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.shelf.catalog.items.last?.key == f.a }
        try f.finishRead(f.catalog(bar: [f.b, f.a], parked: [f.c]))
        let result = await f.store.snapshot
        #expect(result.activeBartop.id == otherID)
        #expect(result.activeBartop.menuBar == original.menuBar)
        #expect(result.settings.bartops.first == original)
    }

    @Test func managerPauseDuringADragDiscardsIt() async throws {
        let f = try await DragFixture()
        let original = await f.store.snapshot.activeBartop
        try await f.begin()
        f.events.manager(.pausedForManager("Other manager"))
        #expect(f.observer.stopped)
        f.observer.send(.userDragEnded(at: .now))
        f.publish(bar: [f.b, f.a], parked: [f.c])
        try await f.wait { f.shelf.catalog.items.last?.key == f.a }
        #expect(await f.store.snapshot.activeBartop == original)
        #expect(f.applier.applied.count == 1)
    }
}

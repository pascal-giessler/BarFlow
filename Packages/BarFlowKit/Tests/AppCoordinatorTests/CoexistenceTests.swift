import AppKit
import AppShell
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@MainActor
private final class CoexistenceFixture {
    let engine = FakeEngine()
    let events = FakeEvents()
    let shelf = FakeShelf()
    let menu = FakeMenu()
    var ownIcon: OwnIcon?
    let applier = RecordingApplier()
    var applying: (any BartopApplying)?
    let drag = FakeDragObserver()
    let files = MemoryFiles()
    lazy var coordinator = makeCoordinator()

    private func makeCoordinator() -> AppCoordinator {
        AppCoordinator(
            engine: engine, shelf: shelf, menu: ownIcon ?? menu, events: events, applier: applying ?? applier,
            makeDragObserver: { [drag] in drag }, alerts: FakeAlerts(),
            makeSettings: { _, _, _ in WindowlessSettings() },
            openStore: { [files] visible, parked in
                try await BartopStore.open(visible: visible, behindNotch: parked, applicationSupport: files.directory, files: files)
            }, makeSwitcher: { _ in WindowlessSwitcher() }
        )
    }

    func start(parked: String = "") async throws {
        coordinator.start()
        try await publish("ABCD", parked: parked)
        if applying == nil { #expect(applier.snapshots.count == 1) }
    }

    func publish(_ order: String, parked: String = "", offScreen: String = "", fixedEdge: CGFloat = 1350) async throws {
        let items = order.enumerated().map { index, letter in
            MenuBarItem(key: .app(String(letter)), appName: String(letter), title: nil,
                        frame: CGRect(x: 800 + index * 30, y: 0, width: 20, height: 32),
                        zone: offScreen.contains(letter) ? .offScreen : (parked.contains(letter) ? .notchZone : .visible))
        }
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                       notch: 640...720, menuBarHeight: 32, fixedItemsMinX: fixedEdge)
        let catalog = ItemCatalog(items: items, geometry: geometry)
        engine.publish(catalog)
        try await eventually { self.shelf.catalog == catalog }
    }

    func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }
}

@Suite @MainActor struct CoexistenceTests {
    @Test(arguments: [false, true])
    func heldBartopOffersResumeUntilArrangingRestarts(resumeManually: Bool) async throws {
        let f = CoexistenceFixture()
        var menu = NSMenu()
        f.ownIcon = OwnIcon(installMenu: { menu = $0 })
        let applier = EngineBartopApplier(engine: f.engine, driftDelay: .zero, retryDelay: .zero) {}
        f.applying = applier
        try await f.start()
        try await f.eventually { !f.engine.batches.isEmpty && applier.isIdle }
        let initialCount = f.engine.batches.count
        let move = ItemMove(.app("B"), to: .menuBar, at: 1)
        f.engine.batchError = .moveFailed(move, cause: .paused(reason: "Could not verify"))
        for _ in 0...EngineBartopApplier.maxChurn {
            try await f.publish("BACD")
            try await f.eventually { applier.isIdle }
        }

        let reason = "Couldn’t arrange B"
        #expect(menu.item(withTitle: reason) != nil)
        let beforeParking = try #require(f.shelf.catalog[.app("D")])
        try await f.publish("ABCD", offScreen: "D")
        f.shelf.onOpen(beforeParking)
        try await f.eventually { f.shelf.failedOpens == 1 }
        #expect(f.engine.opened.withLock { $0.isEmpty })
        let resume = try #require(menu.item(withTitle: "Resume"))
        let heldCount = initialCount + EngineBartopApplier.maxChurn
        #expect(f.engine.batches.count == heldCount)
        try await f.publish("ABCD")
        try await f.eventually { applier.isIdle }
        #expect(menu.item(withTitle: reason) != nil)
        #expect(f.engine.batches.count == heldCount)
        f.engine.batchError = nil
        if resumeManually {
            _ = resume.target?.perform(resume.action, with: resume)
        } else {
            try await f.publish("ABCD", fixedEdge: 1380)
        }
        try await f.eventually { f.engine.batches.count > heldCount }
        try await f.eventually { menu.item(withTitle: reason) == nil }
        #expect(menu.item(withTitle: "Resume") == nil)
    }

    @Test func threeChangesAwayFromTheBartopPauseMoves() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        for order in ["BACD", "ABCD", "ABDC", "ABCD"] {
            try await f.publish(order)
            #expect(f.menu.manager == .resumed)
        }
        let beforePause = f.applier.snapshots.count
        try await f.publish("ACBD")
        #expect(f.menu.manager == .pausedForOrderChanges)
        try await f.publish("DCBA")
        #expect(f.applier.snapshots.count == beforePause)
        f.menu.onResume()
        #expect(f.menu.manager == .resumed)
        #expect(f.applier.snapshots.count == beforePause + 1)
        #expect(f.applier.snapshots.last?.activeBartop.menuBar == ["A", "B", "C", "D"].map { .app($0) })
        try await f.publish("ABCD")
        try await f.publish("BACD")
        #expect(f.menu.manager == .resumed)
    }

    @Test func batchAndSettlingTimeAreExemptButWaitingForDriftIsNot() async throws {
        let f = CoexistenceFixture()
        f.applying = EngineBartopApplier(engine: f.engine, didPerform: {})
        f.engine.holdNextBatch = true
        try await f.start()
        try await f.eventually { f.engine.releaseBatch != nil }
        for order in ["BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        #expect(f.menu.manager == .resumed)

        f.engine.releaseBatch?.resume()
        try await f.eventually { f.engine.releaseBatch == nil }
        for order in ["ABCD", "BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        #expect(f.menu.manager == .resumed)
        try await Task.sleep(for: .milliseconds(1100))
        for order in ["ABCD", "BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        #expect(f.menu.manager == .pausedForOrderChanges)
        #expect(f.engine.batches.count == 1)
    }

    @Test func commandDragThroughSeveralOrdersIsSavedWithoutPausing() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        let before = f.applier.invalidations
        f.drag.send(.userDragBegan(at: CGPoint(x: 810, y: 10)))
        try await f.eventually { f.applier.invalidations == before + 1 }
        for order in ["BACD", "BCAD"] { try await f.publish(order) }
        f.drag.send(.userDragEnded(at: .now))
        try await f.publish("BCDA")
        let saved = ["B", "C", "D", "A"].map { ItemKey.app($0) }
        try await f.eventually { f.applier.snapshots.last?.activeBartop.menuBar == saved }
        #expect(f.menu.manager == .resumed)
        try await f.publish("CBDA")
        #expect(f.menu.manager == .resumed)
    }

    @Test func partialCorrectionsAndReturningItemsDoNotAccumulateChanges() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        for order in ["DCBA", "CDBA", "CBDA", "BCDA", "BCAD", "BACD", "ABCD"] {
            try await f.publish(order)
        }
        let count = f.applier.snapshots.count
        for _ in 0..<3 {
            try await f.publish("BCD")
            try await f.publish("BCDA")
            try await f.publish("ABCD")
        }
        #expect(f.menu.manager == .resumed)
        #expect(f.applier.snapshots.count > count)
    }

    @Test func notchOrderIsFreeButCrossingAParkedItemCanUndoTheBartop() async throws {
        let f = CoexistenceFixture()
        try await f.start(parked: "AB")
        for _ in 0..<3 {
            try await f.publish("BACD", parked: "AB")
            try await f.publish("ABCD", parked: "AB")
        }
        for _ in 0..<2 {
            try await f.publish("ACBD", parked: "ABC")
            try await f.publish("ABCD", parked: "AB")
        }
        #expect(f.menu.manager == .resumed)
        try await f.publish("ACBD", parked: "ABC")
        #expect(f.menu.manager == .pausedForOrderChanges)
    }

    @Test func knownManagerTakesPrecedenceUntilItQuits() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        for order in ["BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        #expect(f.menu.manager == .pausedForOrderChanges)
        let count = f.applier.snapshots.count
        f.events.manager(.pausedForManager("Ice"))
        #expect(f.menu.manager == .pausedForManager("Ice"))
        f.menu.onResume()
        for order in ["ABCD", "BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        #expect(f.applier.snapshots.count == count)
        #expect(f.menu.manager == .pausedForManager("Ice"))
        f.events.manager(.resumed)
        #expect(f.menu.manager == .resumed)
        #expect(f.applier.snapshots.count == count + 1)
    }

    /// While paused, BarFlow moves nothing, but items it can open in place (notch zone, visible)
    /// still open: a running Bartender must not make the whole Shelf dead. Off-screen items
    /// would have to move first, so they wait for Resume.
    @Test func pauseBlocksOnlyShelfOpensThatWouldMoveAnItem() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        for order in ["BACD", "BCAD", "BCDA"] { try await f.publish(order) }
        try await f.publish("DCBA", parked: "C", offScreen: "D")
        #expect(f.menu.manager == .pausedForOrderChanges)
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.shelf.failedOpens == 1 }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("C")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("C")] } }
        f.menu.onResume()
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("C"), .app("D")] } }
    }

    /// Opening an off-screen item shortens the far divider, so for a moment every parked item looks
    /// exposed. Applying that frame masked the whole Menu bar and re-parked everything mid-open
    /// (log 2026-12-14 23:20:58, Caffeine). The arrangement is checked again once the open ends.
    @Test func anOpenDoesNotTriggerAnApplyUntilItEnds() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        try await f.publish("ABCD", offScreen: "D")
        let before = f.applier.snapshots.count
        let release = AsyncStream<Void>.makeStream()
        let midOpen = AsyncStream<Void>.makeStream()
        f.engine.duringOpen.withLock {
            $0 = {
                midOpen.continuation.yield()
                for await _ in release.stream { break }
            }
        }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        for await _ in midOpen.stream { break }
        try await f.publish("DABC")
        #expect(f.applier.snapshots.count == before)
        release.continuation.yield()
        try await f.eventually { f.applier.snapshots.count == before + 1 }
    }

    /// An item moved out to open stays in the notch zone while its menu is up; the engine parks
    /// it again once the menu closes. Re-parking it earlier dragged it away under the open menu,
    /// which closed the menu at once (log 2026-12-15 23:24:05, Tailscale and 1Password).
    @Test func anItemMovedOutToOpenIsLeftAloneUntilItIsParkedAgain() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        try await f.publish("ABCD", offScreen: "D")
        let before = f.applier.snapshots.count
        f.engine.openPath.withLock { $0 = .movedFirst }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("D")] } }
        // The menu is open: D sits in the notch zone, which the Bartop does not want.
        try await f.publish("ABCD", parked: "D")
        try await f.publish("ABCD", parked: "D")
        #expect(f.applier.snapshots.count == before)
        // The menu closed and the engine parked D again: arranging resumes.
        try await f.publish("ABCD", offScreen: "D")
        try await f.publish("BACD", offScreen: "D")
        try await f.eventually { f.applier.snapshots.count > before }
    }

    /// The Shelf covers the gap beside the notch while a moved item's menu is open. It must hear
    /// when the item is parked again, and only then.
    @Test func theShelfHearsWhenAMovedOpenEnds() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        try await f.publish("ABCD", offScreen: "D")
        f.engine.openPath.withLock { $0 = .movedFirst }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("D")] } }
        try await f.publish("ABCD", parked: "D")
        #expect(f.shelf.endedOpens.isEmpty)
        try await f.publish("ABCD", offScreen: "D")
        try await f.eventually { f.shelf.endedOpens == [.app("D")] }
        #expect(f.shelf.failedOpens == 0)
    }

    /// An edit made while an open holds applies back must reach the applier when the hold ends,
    /// even if the bar already looks right then: an older queued retry would otherwise win.
    @Test func anEditDuringAnOpenHoldIsAppliedWhenTheHoldEnds() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        try await f.publish("ABCD", offScreen: "D")
        f.engine.openPath.withLock { $0 = .movedFirst }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("D")] } }
        try await f.publish("ABCD", parked: "D")
        let before = f.applier.snapshots.count
        f.shelf.onEdit?(.app("D"), .shelf, 0)
        try await f.eventually { f.shelf.keys == [.app("D")] }
        #expect(f.applier.snapshots.count == before)
        // The engine parks D again, which is also where the edit wants it: no drift to notice.
        try await f.publish("ABCD", offScreen: "D")
        try await f.eventually { f.applier.snapshots.count > before }
        #expect(f.applier.snapshots.last?.arrangedBartop.shelf == [.app("D")])
    }

    /// A static Menu bar publishes nothing. If the engine never parks an opened item again, the
    /// hold must still end by itself, or edits and drift correction would wait forever.
    @Test func anOpenHoldEndsByItselfWhenTheItemIsNeverParkedAgain() async throws {
        let f = CoexistenceFixture()
        try await f.start()
        try await f.publish("ABCD", offScreen: "D")
        f.coordinator.openHoldCap = .milliseconds(150)
        f.engine.openPath.withLock { $0 = .movedFirst }
        f.shelf.onOpen(try #require(f.shelf.catalog[.app("D")]))
        try await f.eventually { f.engine.opened.withLock { $0 == [.app("D")] } }
        let before = f.applier.snapshots.count
        try await f.publish("ABCD", parked: "D")
        #expect(f.applier.snapshots.count == before)
        // No further catalog: only the cap can end the hold, and it re-arranges D.
        try await f.eventually { f.applier.snapshots.count > before }
    }

    @Test(arguments: [ManagerState.resumed, .pausedForOrderChanges])
    func heldBartopKeepsOneResumeReachable(manager: ManagerState) throws {
        var menu = NSMenu()
        var visible = true
        let icon = OwnIcon(installMenu: { menu = $0 }, installIcon: { shown, _, _ in visible = shown })
        icon.updateIcon(isVisible: false, badgeCount: 0)
        icon.update(bartops: [], activeID: nil, manager: manager, heldReason: "Couldn’t arrange Window Magnet", shortcuts: .init())
        #expect(visible)
        #expect(menu.item(withTitle: "Couldn’t arrange Window Magnet") != nil)
        let orderReason = menu.item(withTitle: "BarFlow paused because something keeps rearranging the Menu bar")
        #expect((orderReason != nil) == (manager == .pausedForOrderChanges))
        #expect(menu.items.filter { $0.title == "Resume" }.count == 1)
        icon.update(bartops: [], activeID: nil, manager: .resumed, heldReason: nil, shortcuts: .init())
        #expect(!visible)
        #expect(menu.item(withTitle: "Resume") == nil)
    }

    @Test func pauseMessageOffersTheActionForItsCause() throws {
        var menu: NSMenu?
        var quitRequests: [String] = []
        var resumes = 0
        var visible = true
        let icon = OwnIcon(installMenu: { menu = $0 }, quitManager: { quitRequests.append($0) },
                           installIcon: { shown, _, _ in visible = shown })
        icon.updateIcon(isVisible: false, badgeCount: 0)
        #expect(!visible)
        icon.onResume = { resumes += 1 }
        icon.update(bartops: [], activeID: nil, manager: .pausedForOrderChanges, shortcuts: .init())
        icon.updateIcon(isVisible: false, badgeCount: 0)
        #expect(visible)
        let unknown = try #require(menu)
        #expect(unknown.item(withTitle: "BarFlow paused because something keeps rearranging the Menu bar") != nil)
        #expect(unknown.items.filter { $0.title.hasPrefix("Quit ") }.map(\.title) == ["Quit BarFlow"])
        let resume = try #require(unknown.item(withTitle: "Resume"))
        _ = resume.target?.perform(resume.action, with: resume)
        #expect(resumes == 1 && quitRequests.isEmpty)

        icon.update(bartops: [], activeID: nil, manager: .pausedForManager("Ice"), shortcuts: .init())
        let known = try #require(menu)
        #expect(known.item(withTitle: "Resume") == nil)
        let quit = try #require(known.item(withTitle: "Quit Ice"))
        _ = quit.target?.perform(quit.action, with: quit)
        #expect(quitRequests == ["Ice"])
        icon.update(bartops: [], activeID: nil, manager: .resumed, shortcuts: .init())
        #expect(!visible)
    }
}

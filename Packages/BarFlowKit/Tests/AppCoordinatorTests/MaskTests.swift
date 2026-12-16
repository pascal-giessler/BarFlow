import Arranger
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Shelf
import Testing
@testable import AppCoordinator

@MainActor
private final class RecordingMask: MoveMasking {
    var events: [String] = []
    var holdFade = false
    var completeFade: CheckedContinuation<Void, Never>?
    var displays: [MenuBarGeometry] = []
    var covers = true
    var labels: [MoveMaskLabel?] = []
    func show(over geometry: MenuBarGeometry) async -> Bool { await show(over: geometry, label: nil) }
    func show(over geometry: MenuBarGeometry, label: MoveMaskLabel?) async -> Bool {
        labels.append(label)
        events.append("show")
        displays.append(geometry)
        if holdFade { await withCheckedContinuation { completeFade = $0 } }
        return covers
    }
    func hide() { events.append("hide") }
    func hideImmediately() { events.append("dismiss") }
}

@Suite @MainActor struct MaskTests {
    private let geometry = MenuBarGeometry(screenFrame: CGRect(x: -1600, y: 120, width: 1600, height: 900),
                                           notch: nil, menuBarHeight: 32, fixedItemsMinX: -150)
    private let item = MenuBarItem(key: .app("Mail"), appName: "Mail", title: nil, frame: .zero, zone: .visible)

    private func store(visible: [ItemKey] = [], shelf: [ItemKey] = []) async throws -> BartopStore {
        let files = MemoryFiles()
        return try await BartopStore.open(visible: visible, behindNotch: shelf,
                                          applicationSupport: files.directory, files: files)
    }

    private func until(_ condition: () -> Bool, at location: SourceLocation = #_sourceLocation) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), sourceLocation: location)
    }

    enum Outcome: CaseIterable { case success, failure, cancellation }

    /// A retry or request that comes due while a Shelf item opens waits for the open to end,
    /// instead of masking the Menu bar while the engine is busy opening.
    @Test func deferredAppliesWaitAndThenRun() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        applier.deferApplies(true)
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await Task.sleep(for: .milliseconds(50))
        #expect(mask.events.isEmpty && engine.batches.isEmpty)
        applier.deferApplies(false)
        try await until { !engine.batches.isEmpty }
        #expect(mask.events.first == "show")
    }

    /// A mask that only says nothing read as the Menu bar going black for seconds.
    @Test func maskNamesTheBartopItArranges() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await until { !mask.labels.isEmpty }
        let bartop = snapshot.activeBartop
        #expect(mask.labels == [MoveMaskLabel(name: bartop.name, icon: bartop.icon)])
    }

    @Test(arguments: Outcome.allCases)
    func maskCoversEntireBatch(_ outcome: Outcome) async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        engine.holdNextBatch = true
        engine.onPerform = { mask.events.append("perform") }
        if outcome == .failure { engine.batchError = .paused(reason: "test failure") }
        let applier = EngineBartopApplier(engine: engine, masking: mask) { mask.events.append("finished") }
        defer { applier.invalidate() }
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await until { engine.releaseBatch != nil }
        #expect(mask.displays == [geometry])
        #expect(mask.events == ["show", "perform"])
        #expect(engine.batches.first?.isEmpty == false)
        if outcome == .cancellation { applier.invalidate() }
        engine.releaseBatch?.resume()
        try await until { mask.events.last == "finished" }
        #expect(mask.events == ["show", "perform", "hide", "finished"])
    }

    /// The mask is cosmetic. A display it can't cover (an unusual arrangement) must not block
    /// every apply: before, the applier retried every 250 ms and never moved anything.
    @Test func movesStillRunWhenTheMaskCannotCoverTheBar() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        mask.covers = false
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await until { !engine.batches.isEmpty }
        #expect(engine.batches.count == 1)
        #expect(mask.events.filter { $0 == "show" }.count == 1)
    }

    /// A batch that keeps failing must not retry on every catalog its own drags produce: on
    /// device the applier re-ran the same failing move every 4.5 s. The same target waits.
    @Test func aFailingBatchIsNotRetriedOnEveryUpdate() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        engine.batchError = .paused(reason: "could not verify")
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        for _ in 0..<5 {
            applier.apply(snapshot, catalog: ItemCatalog(items: [item], takenAt: .now, geometry: geometry),
                          capabilities: engine.capabilities)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await until { !engine.batches.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(engine.batches.count == 1)
    }

    /// Live run 2026-12-12: at the notch edge each apply alternately failed (the near divider's fit
    /// reordered the bar) and succeeded (leaving another item out). A failure reset the drift limit
    /// and a success reset the back-off, so BarFlow moved items about four times a minute. The
    /// applier now stops re-applying a Bartop that keeps needing moves until something changes.
    @Test(arguments: [false, true])
    func aBartopThatKeepsNeedingMovesStopsBeingReapplied(editBartop: Bool) async throws {
        let store = try await store(shelf: [item.key])
        let snapshot = await store.snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        var fail = true
        engine.onPerform = {
            engine.batchError = fail ? .paused(reason: "fit reordered the Menu bar") : nil
            fail.toggle()
        }
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero, masking: mask) {}
        defer { applier.invalidate() }
        var changes: [Bool] = []
        applier.observeHeld { changes.append($0) }
        let catalog = ItemCatalog(items: [item], geometry: geometry)
        for _ in 0...(EngineBartopApplier.maxChurn + 1) {
            applier.apply(snapshot, catalog: catalog, capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches.count == EngineBartopApplier.maxChurn)
        #expect(changes == [false, true])
        if editBartop {
            engine.onPerform = nil
            engine.batchError = nil
            engine.publish(ItemCatalog(items: [], geometry: geometry))
            try await store.move(item.key, to: .hidden)
            applier.apply(await store.snapshot, catalog: catalog, capabilities: engine.capabilities)
            try await until { applier.isIdle }
            #expect(engine.batches.count > EngineBartopApplier.maxChurn)
        } else {
            applier.invalidate()
            applier.resumeHeld()
            #expect(applier.isIdle)
            #expect(engine.batches.count == EngineBartopApplier.maxChurn)
        }
        #expect(changes == [false, true, false])
    }

    @Test(arguments: [false, true])
    func failedMoveStopsAfterThreeAppliesUntilRelaunchOrGeometryChange(relaunch: Bool) async throws {
        let key = ItemKey.app("com.crowdcafe.windowmagnet")
        let snapshot = try await store(shelf: [key]).snapshot
        let engine = FakeEngine()
        let move = ItemMove(key, to: .offScreen, at: 0)
        engine.batchError = .moveFailed(move, cause: .paused(reason: "Could not verify"))
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .milliseconds(5)) {}
        defer { applier.invalidate() }
        func catalog(_ pid: Int32, x: CGFloat = 1083, hidden: Bool = false, wider: Bool = false) -> ItemCatalog {
            var magnet = MenuBarItem(key: key, appName: "Window Magnet", title: nil,
                                     frame: CGRect(x: x, y: 4.5, width: 24, height: 24),
                                     zone: x < 0 ? .offScreen : .visible)
            magnet.ownerPID = pid
            let changed = MenuBarGeometry(screenFrame: geometry.screenFrame, notch: nil, menuBarHeight: 32,
                                          fixedItemsMinX: -100)
            return ItemCatalog(items: [magnet], menuBarHidden: hidden, geometry: wider ? changed : geometry)
        }
        applier.apply(snapshot, catalog: catalog(11), capabilities: engine.capabilities)
        try await until { applier.heldReason != nil }
        #expect(applier.heldReason == "Couldn’t arrange Window Magnet")
        #expect(engine.batches == [[move], [move], [move]])
        applier.menuBarChanged(from: catalog(11), to: catalog(11, hidden: true))
        for x: CGFloat in [-1000, 1083, 1323, 1083] {
            applier.apply(snapshot, catalog: catalog(11, x: x), capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches.count == 3)
        engine.batchError = nil
        let pid: Int32 = relaunch ? 12 : 11
        engine.onPerform = { engine.publish(catalog(pid, x: -1000, wider: !relaunch)) }
        defer { engine.onPerform = nil }
        applier.apply(snapshot, catalog: catalog(pid, wider: !relaunch), capabilities: engine.capabilities)
        try await until { applier.isIdle }
        #expect(applier.heldReason == nil)
        #expect(engine.batches.count == 4)
    }

    @Test func editingTheHeldBartopAllowsTheNewPlacement() async throws {
        let store = try await store(shelf: [item.key])
        let engine = FakeEngine()
        let catalog = ItemCatalog(items: [item], geometry: geometry)
        let applier = EngineBartopApplier(engine: engine, retryDelay: .zero) {}
        defer { applier.invalidate() }
        engine.batchError = .paused(reason: "Could not verify")
        applier.apply(await store.snapshot, catalog: catalog, capabilities: engine.capabilities)
        try await until { applier.isIdle }
        #expect(applier.heldReason == "Couldn’t arrange Mail")
        #expect(engine.batches.count == 3)
        engine.batchError = nil
        try await store.move(item.key, to: .menuBar)
        applier.apply(await store.snapshot, catalog: catalog, capabilities: engine.capabilities)
        try await until { applier.isIdle }
        #expect(applier.heldReason == nil)
        #expect(engine.batches.count == 4)
        #expect(engine.batches.last == [])
    }

    @Test func emptyGapAfterRollbackDoesNotTriggerDriftOrSpendChurn() async throws {
        let ollama = ItemKey.app("Ollama")
        let snapshot = try await store(visible: [ollama], shelf: [item.key]).snapshot
        let engine = FakeEngine()
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero) {}
        defer { applier.invalidate() }
        var changes: [Bool] = []
        applier.observeHeld { changes.append($0) }
        let notched = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                      notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        let parked = MenuBarItem(key: item.key, appName: "Mail", title: nil,
                                 frame: CGRect(x: 917, y: 4, width: 24, height: 24), zone: .notchZone, side: .shelf)
        let restored = MenuBarItem(key: ollama, appName: "Ollama", title: nil,
                                   frame: CGRect(x: 1058, y: 4, width: 35, height: 24), zone: .visible, side: .menuBar)
        let displaced = MenuBarItem(key: ollama, appName: "Ollama", title: nil,
                                    frame: CGRect(x: 947, y: 4, width: 35, height: 24), zone: .visible, side: .shelf)
        let initial = ItemCatalog(items: [parked, displaced], geometry: notched)
        engine.onPerform = { engine.publish(ItemCatalog(items: [parked, restored], geometry: notched)) }
        applier.apply(snapshot, catalog: initial, capabilities: engine.capabilities)
        try await until { applier.isIdle }
        engine.onPerform = nil
        for _ in 0...EngineBartopApplier.maxChurn {
            applier.apply(snapshot, catalog: ItemCatalog(items: [parked, restored], geometry: notched),
                          capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches.map { $0.map(\.key) } == [[ollama]])
        #expect(changes == [false])
    }

    @Test func overflowParksTheWholeGroupUnderOneMaskAndStaysSettled() async throws {
        let teams = ItemKey.app("Teams")
        let snapshot = try await store(shelf: [item.key, teams]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero, masking: mask) {}
        defer { applier.invalidate() }
        var changes: [Bool] = []
        applier.observeHeld { changes.append($0) }
        let notched = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                      notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        let overflow = NotchOverflow(gap: 63, keys: [item.key, teams], menuBar: [])
        func catalog(parked: Bool, report: NotchOverflow?) -> ItemCatalog {
            let items = [item.key, teams].enumerated().map { index, key in
                let x = parked ? -5000 + index * 40 : 940 + index * 40
                let frame = CGRect(x: x, y: 4, width: 24, height: 24)
                return MenuBarItem(key: key, appName: key.description, title: nil, frame: frame,
                                   zone: notched.zone(of: frame), side: parked ? .offScreen : .shelf)
            }
            return ItemCatalog(items: items, geometry: notched, notchOverflow: report)
        }
        engine.onPerform = {
            let restored = engine.batches.isEmpty
            mask.events.append(restored ? "fit" : "park")
            engine.publish(catalog(parked: !restored, report: overflow))
        }
        applier.apply(snapshot, catalog: catalog(parked: false, report: nil), capabilities: engine.capabilities)
        try await until { applier.isIdle }
        for _ in 0...EngineBartopApplier.maxChurn {
            let settled = catalog(parked: true, report: overflow)
            #expect(snapshot.arrangement(in: settled, capabilities: engine.capabilities).layout.shelf == [item.key, teams])
            applier.apply(snapshot, catalog: settled, capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches == [[ItemMove(teams, to: .notchZone, at: 1)],
                                   [item.key, teams].map { ItemMove($0, to: .offScreen, at: 0) }])
        #expect(changes == [false])
        #expect(mask.events == ["show", "fit", "park", "hide"])
    }

    @Test func anUnsupportedFitHoldsEvenThroughAnEmptyPlanUntilResume() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine()
        engine.batchError = .unsupported("Ollama did not stay right of the near divider.")
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero) {}
        defer { applier.invalidate() }
        var changes: [Bool] = []
        applier.observeHeld { changes.append($0) }
        let notched = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                      notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        let parked = MenuBarItem(key: item.key, appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
        for current in [item, item, parked, item, parked] {
            applier.apply(snapshot, catalog: ItemCatalog(items: [current], geometry: notched), capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches.count == 1)
        #expect(changes == [false, true])
        engine.batchError = nil
        applier.resumeHeld()
        try await until { applier.isIdle }
        #expect(engine.batches.count == 2)
        #expect(changes == [false, true, false])
    }

    @Test(arguments: [false, true])
    func nearDividerFailuresHoldBeforeAnotherMaskEvenWithCatalogFeedback(emptyPlan: Bool) async throws {
        let items = (0..<18).map { index in
            let name = "App \(index)"
            return MenuBarItem(key: .app(name), appName: name, title: nil,
                               frame: CGRect(x: -1200 + index * 36, y: 4, width: 24, height: 24), zone: .visible)
        }
        let keys = items.map(\.key)
        let snapshot = try await store(visible: emptyPlan ? keys : [], shelf: emptyPlan ? [] : keys).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .milliseconds(5),
                                          masking: mask) {}
        defer { applier.invalidate(); engine.onPerform = nil }
        let catalog = ItemCatalog(items: items, geometry: geometry)
        engine.batchError = .paused(reason: "Could not position the near Menu bar divider.")
        engine.onPerform = {
            // The engine publishes a fresh snapshot even when alignment aborts before the first move.
            let feedback = ItemCatalog(items: items, geometry: geometry)
            engine.publish(feedback)
            applier.apply(snapshot, catalog: feedback, capabilities: engine.capabilities)
        }
        applier.apply(snapshot, catalog: catalog, capabilities: engine.capabilities)
        try await until { applier.isIdle && applier.heldReason != nil }
        #expect(applier.heldReason?.contains("App 0") == true)
        #expect(engine.batches.count == 3)
        #expect(engine.batches.allSatisfy { $0.isEmpty == emptyPlan })
        for _ in 0..<10 {
            applier.apply(snapshot, catalog: ItemCatalog(items: items, geometry: geometry),
                          capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(engine.batches.count == 3)
        #expect(mask.events == ["show", "hide", "show", "hide", "show", "hide"])
    }

    @Test func repeatedFitFailuresWithNoMovesStillSpendTheBudget() async throws {
        let snapshot = try await store(visible: [item.key]).snapshot
        let engine = FakeEngine()
        engine.batchError = .paused(reason: "item overhangs the notch")
        let applier = EngineBartopApplier(engine: engine, retryDelay: .zero) {}
        defer { applier.invalidate() }
        var held = false
        applier.observeHeld { held = $0 }
        for _ in 0...(EngineBartopApplier.maxChurn + 1) {
            applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
            try await until { applier.isIdle }
        }
        #expect(held)
        #expect(engine.batches.count == EngineBartopApplier.maxChurn)
        #expect(engine.batches.allSatisfy { $0.isEmpty })
    }

    @Test func aBarThatSettlesBetweenAppliesNeverUsesUpTheBudget() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, driftDelay: .milliseconds(20), masking: mask) {}
        defer { applier.invalidate() }
        let parked = MenuBarItem(key: item.key, appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
        let notched = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                      notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        // The bar settles while each batch runs. Settling afterwards raced the 20 ms drift
        // retry: a slow test thread let it add a batch (seen under load on CI runners).
        engine.onPerform = {
            applier.apply(snapshot, catalog: ItemCatalog(items: [parked], takenAt: .now, geometry: notched),
                          capabilities: engine.capabilities)
        }
        for round in 1...(EngineBartopApplier.maxChurn + 2) {
            let out = MenuBarItem(key: item.key, appName: "Mail", title: nil, frame: CGRect(x: 1100, y: 4, width: 24, height: 24), zone: .visible)
            applier.apply(snapshot, catalog: ItemCatalog(items: [out], takenAt: .now, geometry: notched), capabilities: engine.capabilities)
            try await until { engine.batches.count == round && applier.isIdle }
        }
        #expect(engine.batches.count == EngineBartopApplier.maxChurn + 2)
    }

    @Test(arguments: [false, true])
    func waitsForFadeAndHonorsCancellationBeforeTheFirstMove(cancel: Bool) async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        mask.holdFade = true
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await until { mask.completeFade != nil }
        #expect(engine.batches.isEmpty)
        if cancel { applier.invalidate() }
        mask.completeFade?.resume()
        try await until { mask.events.contains("hide") }
        #expect(engine.batches.count == (cancel ? 0 : 1))
    }

    @Test func hiddenMenuBarSkipsMaskAndMoves() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        defer { applier.invalidate() }
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], menuBarHidden: true, geometry: geometry),
                      capabilities: engine.capabilities)
        try await until { applier.isIdle }
        #expect(engine.batches.isEmpty)
        #expect(mask.events.isEmpty)
        applier.apply(snapshot, catalog: ItemCatalog(items: [item], geometry: geometry), capabilities: engine.capabilities)
        try await until { !engine.batches.isEmpty }
        #expect(mask.displays == [geometry])
    }

    @Test func hidingMenuBarDismissesAnActiveMaskWhileTheEngineCancels() async throws {
        let snapshot = try await store(shelf: [item.key]).snapshot
        let engine = FakeEngine(), mask = RecordingMask()
        engine.holdNextBatch = true
        let visible = ItemCatalog(items: [item], geometry: geometry)
        let applier = EngineBartopApplier(engine: engine, masking: mask) {}
        applier.apply(snapshot, catalog: visible, capabilities: engine.capabilities)
        try await until { engine.releaseBatch != nil }
        applier.menuBarChanged(from: visible, to: ItemCatalog(items: [item], menuBarHidden: true, geometry: geometry))
        #expect(mask.events == ["show", "dismiss"])
        engine.releaseBatch?.resume()
        try await until { applier.isIdle }
        #expect(engine.batches.count == 1)
    }

    /// An apply that is fading the mask in when a Shelf item starts opening must not move items
    /// under the opening menu. It runs once the open ends instead.
    @Test func anOpenDuringTheMaskFadeHoldsTheMovesUntilItEnds() async throws {
        let store = try await store(shelf: [item.key])
        let engine = FakeEngine(), mask = RecordingMask()
        mask.holdFade = true
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero, masking: mask) {}
        defer { applier.invalidate() }
        let catalog = ItemCatalog(items: [item], geometry: geometry)
        applier.apply(await store.snapshot, catalog: catalog, capabilities: engine.capabilities)
        try await until { mask.completeFade != nil }
        applier.deferApplies(true)
        mask.holdFade = false
        mask.completeFade?.resume()
        mask.completeFade = nil
        try await until { applier.isIdle || mask.events.contains("hide") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.batches.isEmpty)
        applier.deferApplies(false)
        try await until { !engine.batches.isEmpty }
        #expect(engine.batches.first == [ItemMove(item.key, to: .offScreen, at: 0)])
    }

    @Test func missingAppsCanBeMovedAndRemovedFromJustTheEditedBartop() async throws {
        let missing = ItemKey.app("org.example.Missing"), stopped = ItemKey.app("org.example.Stopped")
        let system = ItemKey.system("com.apple.menuextra.battery")
        let store = try await store(visible: [item.key, missing, stopped, system])
        try await store.setWatchedItems([missing])
        let copy = try await store.create(name: "Work")
        let snapshot = await store.snapshot
        var lookups: [String] = []
        let editor = ActiveBartopEditor { id in
            lookups.append(id)
            return id == stopped.bundleID ? URL(filePath: "/installed.app") : nil
        }
        let engine = FakeEngine(), catalog = ItemCatalog(items: [item], geometry: geometry)
        editor.update(snapshot, catalog: catalog, arrangement: snapshot.arrangement(in: catalog, capabilities: engine.capabilities), store: store)
        #expect(Set(lookups) == Set([missing, stopped].compactMap(\.bundleID)))
        #expect(editor.items?.notOnThisMac == [missing])
        #expect(editor.items?[.menuBar].map(\.key) == [item.key, missing])
        try await editor.move(BartopEdit(missing, to: .hidden, at: 0))
        #expect(await store.snapshot.activeBartop.hidden == [missing])
        // Taking it off the shared Menu bar row puts it on the original's Shelf.
        let original = await store.snapshot.settings.bartops[0]
        #expect(original.menuBar == [item.key, stopped, system] && original.shelf == [missing])
        try await store.activate(original.id)
        try await editor.remove(missing)
        #expect(await store.snapshot.activeBartop == original)
        try await store.activate(copy)
        try await editor.remove(missing)
        let updated = await store.snapshot
        #expect(updated.activeBartop.placement(of: missing) == nil)
        #expect(!updated.activeBartop.watchedItems.contains(missing))
        #expect(updated.activeBartop.menuBar == [item.key, stopped, system])
        #expect(updated.settings.bartops.first == original)
    }
}

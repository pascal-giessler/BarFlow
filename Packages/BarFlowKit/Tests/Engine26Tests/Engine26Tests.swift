import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import Engine26

@Suite(.timeLimit(.minutes(1))) struct Engine26Tests {
    @Test func publishesToEachSubscriberAndOnlyReadsChangedApps() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 630)], control: [child(0, x: 1610)]])
        let engine = Engine26(system: system)
        var first = engine.catalogUpdates().makeAsyncIterator()
        var second = engine.catalogUpdates().makeAsyncIterator()
        await engine.refresh()
        #expect(await first.next() == .empty)
        #expect(await second.next() == .empty)
        let initial = await engine.currentCatalog()
        #expect(await first.next() == initial)
        #expect(await second.next() == initial)
        var late = engine.catalogUpdates().makeAsyncIterator()
        #expect(await late.next() == initial)
        await engine.refresh()
        #expect(await engine.currentCatalog() == initial)
        #expect(system.state.withLock { $0.reads } == [editor: 1])

        system.state.withLock { $0.snapshot = fixtureInput([editor, control]) }
        await engine.refresh(.discovery)
        let launched = await engine.currentCatalog()
        #expect(launched.items.count == 2)
        #expect(await first.next() == launched)
        #expect(await second.next() == launched)
        #expect(system.state.withLock { $0.reads } == [editor: 1, control: 1])

        system.state.withLock { $0.snapshot = fixtureInput([control]) }
        await engine.refresh(.discovery)
        #expect(await late.next() == launched)
        #expect(await late.next()?.items.map(\.appName) == ["Control Centre"])
        #expect(system.state.withLock { $0.reads } == [editor: 1, control: 1])
    }

    @Test func readsAppsConcurrentlyAndKeepsCatalogAvailableDuringRefresh() async {
        // Each read hands the test a gate. Neither app can finish before both have started.
        let gates = AsyncStream<AsyncStream<Void>.Continuation>.makeStream()
        let system = FakeMenuBar(fixtureInput([editor, control]), children: [editor: [child(0, x: 990)]],
                                 beforeRead: {
            let gate = AsyncStream<Void>.makeStream()
            gates.continuation.yield(gate.continuation)
            for await _ in gate.stream {}
        })
        let engine = Engine26(system: system)
        let refresh = Task { await engine.refresh() }
        var started = gates.stream.makeAsyncIterator()
        let first = await started.next()
        let second = await started.next()
        #expect(await engine.currentCatalog() == .empty)
        // The termination event arrives before the AX replies to the first read.
        system.state.withLock { $0.snapshot = fixtureInput([control]) }
        await engine.refresh(.discovery)
        first?.finish()
        second?.finish()
        await refresh.value
        let catalog = await engine.currentCatalog()
        #expect(catalog.takenAt != .distantPast && catalog.items.isEmpty)
        #expect(system.state.withLock { $0.reads } == [editor: 1, control: 1])
    }

    @Test func cancellingOneSubscriptionLeavesTheOtherLive() async {
        let engine = Engine26(system: FakeMenuBar(children: [editor: [child(0, x: 630)]]))
        let cancelled = engine.catalogUpdates()
        var surviving = engine.catalogUpdates().makeAsyncIterator()
        let reader = Task { for await _ in cancelled {} }
        reader.cancel()
        await reader.value
        await engine.refresh()
        #expect(await surviving.next() == .empty)
        #expect(await surviving.next()?.items.map(\.key) == [.app(editor.bundleID)])
    }

    @Test func preservesLastGoodReplyAndRetriesTimedOutApp() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 634)]])
        let time = Mutex(ContinuousClock.now)
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        await engine.refresh()
        let initial = await engine.currentCatalog()
        system.state.withLock { state in
            state.failures = [editor]
            state.children[editor] = [child(0, x: 975)]
        }
        await engine.refresh(.invalidateAll)
        #expect(await engine.currentCatalog() == initial)
        system.state.withLock { $0.failures = [] }
        await engine.refresh()
        #expect(await engine.currentCatalog() == initial)
        time.withLock { $0 += .seconds(3) }
        await engine.refresh()
        #expect(await engine.currentCatalog().items.first?.zone == .visible)
        #expect(system.state.withLock { $0.reads[editor] } == 3)
    }

    @Test func revocationClearsNamesAndGrantRediscoversItems() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 720)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock { $0.snapshot = fixtureInput(windows: [window(4)], trusted: false) }
        // A revocation between refreshes must prevent a press on a cached child.
        await #expect(throws: ItemEngineError.needsAccessibility) { _ = try await engine.open(.app(editor.bundleID)) }
        await engine.refresh()
        let denied = await engine.currentCatalog()
        #expect(denied.items.isEmpty && !denied.hasAccessibility && denied.unnamedNotchZoneCount == 1)
        #expect(system.state.withLock { $0.reads[editor] } == 1)
        system.state.withLock { $0.snapshot = fixtureInput() }
        await engine.refresh()
        #expect(await engine.currentCatalog().items.count == 1)
        #expect(system.state.withLock { $0.reads[editor] } == 2)
        #expect(system.state.withLock { $0.pressed.isEmpty })
    }

    @Test(arguments: [634, 990])
    func completesWhileFakePressIsStillBlocked(x: Int) async throws {
        let release = DispatchSemaphore(value: 0)
        let returned = Mutex(false)
        let system = FakeMenuBar(children: [editor: [child(1, x: CGFloat(x))]]) { fake, _ in
            fake.state.withLock { $0.menus.append(window(2, layer: 101, pid: editor.pid, onScreen: true)) }
            _ = release.wait(timeout: .now() + 3)
            returned.withLock { $0 = true }
        }
        defer { release.signal() }
        system.state.withLock { $0.menus = [window(1, layer: 101, pid: editor.pid, onScreen: true)] }
        let engine = Engine26(system: system)
        await engine.refresh()
        let result = try await engine.open(.app(editor.bundleID, index: 1))
        #expect(result.path == .inPlace && result.duration > .zero && result.duration < .milliseconds(1500))
        #expect(!returned.withLock { $0 })
        #expect(system.state.withLock { $0.pressed } == [1])
    }

    @Test(arguments: [true, false])
    func shelfOpensInPlaceWhileMovesWaitForTheHiddenMenuBar(barWindowPresent: Bool) async throws {
        // Auto-hide keeps a shifted bar window. A full-screen Space can omit it entirely.
        let windows = barWindowPresent ? [window(1, x: 0, y: -33, layer: 24)] : []
        let system = FakeMenuBar(fixtureInput(windows: windows),
                                 children: [editor: [child(0, x: 634, y: -28)]]) { fake, _ in
            fake.state.withLock { $0.menus = [window(2, y: 34, layer: 101, pid: editor.pid, onScreen: true)] }
        }
        let engine = Engine26(system: system)
        let key = ItemKey.app(editor.bundleID)
        await engine.refresh()
        let batch = Task { try await engine.perform([ItemMove(key, to: .menuBar, at: 0)]) }
        while system.state.withLock({ $0.inputs }) < 2 { await Task.yield() }
        // Unblock a regression without ever revealing the fake Menu bar.
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            batch.cancel()
        }
        defer { deadline.cancel(); batch.cancel() }
        let result = try await engine.open(key)
        #expect(!batch.isCancelled)
        #expect(result.path == .inPlace)
        #expect(await engine.currentCatalog().menuBarHidden)
        #expect(system.state.withLock { $0.pressed == [0] && $0.actions.isEmpty && $0.fits == 0 })
    }

    @Test func ignoresExistingMenusOffScreenWindowsAndLowerLayers() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 980)]]) { fake, _ in
            fake.state.withLock { $0.menus += [window(2, layer: 100), window(3, layer: 99, onScreen: true)] }
        }
        system.state.withLock { $0.menus = [window(1, layer: 100, pid: editor.pid, onScreen: true)] }
        let engine = Engine26(system: system, openTimeout: .milliseconds(80))
        await engine.refresh()
        await #expect(throws: ItemEngineError.timedOut) { _ = try await engine.open(.app(editor.bundleID)) }
        #expect(system.state.withLock { $0.pressed } == [0])
    }

    @Test func concurrentOpensNeedSeparateMenuAppearances() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 634)]]) { fake, _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(30)) {
                fake.state.withLock { $0.menus = [window(4, layer: 100, pid: editor.pid, onScreen: true)] }
            }
        }
        let engine = Engine26(system: system, openTimeout: .milliseconds(250))
        await engine.refresh()
        async let first = try? engine.open(.app(editor.bundleID))
        async let second = try? engine.open(.app(editor.bundleID))
        let results = await [first, second]
        #expect(results.compactMap { $0 }.count == 1)
        #expect(system.state.withLock { $0.pressed } == [0, 0])
    }

    @Test func rejectsUnknownItemsBeforePressing() async {
        let system = FakeMenuBar(children: [editor: [child(2, x: -40)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        let unknown = ItemKey.app(editor.bundleID)
        await #expect(throws: ItemEngineError.itemNotFound(unknown)) { _ = try await engine.open(unknown) }
        #expect(system.state.withLock { $0.pressed.isEmpty })
    }
}

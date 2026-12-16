import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import Engine26

@Suite struct IdleRefreshTests {
    @Test func quietMinuteBudgetsOneReadPerTickAndOneSweep() async {
        let start = ContinuousClock.now
        let time = Mutex(start)
        let system = FakeMenuBar(fixtureInput(windows: [window(1, x: 0, layer: 24), window(2)]))
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        await engine.refresh()
        for second in stride(from: 3, through: 57, by: 3) {
            time.withLock { $0 = start + .seconds(second) }
            await engine.refresh()
        }
        #expect(system.state.withLock { $0.inputs == 1 && $0.trackedReads == 19 && $0.fits == 1 })
        time.withLock { $0 = start + .seconds(60) }
        await engine.refresh()
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 19 })
        for second in [75, 90, 105, 120] {
            time.withLock { $0 = start + .seconds(second) }
            #expect(await engine.cadence.seconds == 15)
            await engine.refresh()
        }
        #expect(system.state.withLock { $0.inputs == 3 && $0.trackedReads == 22 && $0.menuReads == 0 })
    }

    @Test func sweepFindsAnItemAddedAfterLaunchEvenWhenOtherWindowsKeepChanging() async {
        let start = ContinuousClock.now
        let time = Mutex(start)
        let system = FakeMenuBar(fixtureInput([control, editor], windows: [window(1, x: 0, layer: 24)]))
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        await engine.refresh(.discovery)
        system.state.withLock {
            $0.snapshot = fixtureInput([control, editor], windows: [
                window(1, x: 0, layer: 24, onScreen: true), window(2, x: 1000)
            ])
            $0.children[editor] = [child(0, x: 1007)]
        }
        time.withLock { $0 = start + .seconds(57) }
        await engine.refresh()
        #expect(await engine.currentCatalog().items.isEmpty)
        #expect(system.state.withLock { $0.inputs == 1 && $0.trackedReads == 1 })
        time.withLock { $0 = start + .seconds(60) }
        await engine.refresh()
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 1 })
        #expect(await engine.currentCatalog()[.app(editor.bundleID)]?.frame.minX == 1007)
    }

    @Test func disappearingWindowDiscoversReplacementImmediatelyAndTracksItsVisibility() async {
        let system = FakeMenuBar(fixtureInput(windows: [window(1)]), children: [editor: [child(0, x: 507)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock {
            $0.snapshot = fixtureInput(windows: [window(2, x: 700)])
            $0.children[editor] = [child(0, x: 707)]
        }
        await engine.refresh()
        #expect(await engine.currentCatalog()[.app(editor.bundleID)]?.frame.minX == 707)
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 1 })
        system.state.withLock { $0.snapshot = fixtureInput(windows: [window(2, x: 700, onScreen: true)]) }
        await engine.refresh()
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 2 && $0.reads[editor] == 3 })
    }

    @Test func newDividerMatchIsIncludedOnTheNextTick() async {
        let far = window(7, x: -40), near = window(8, x: 1000)
        let system = FakeMenuBar(fixtureInput(windows: [window(1, x: 960)]),
                                 children: [editor: [child(0, x: 967)]])
        system.state.withLock { $0.dividers.windows = [far, near] }
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock {
            $0.snapshot = CatalogInput(apps: [editor], screens: [laptop],
                                       windows: [window(1, x: 960), far, near], trusted: true, dividerIDs: (7, 8))
        }
        await engine.refresh()
        #expect(await engine.currentCatalog().items.first?.side == .shelf)
    }

    @Test func idlePollsStayOutOfAXAndActivityRestoresFastPolling() async {
        let start = ContinuousClock.now
        let time = Mutex(start)
        let system = FakeMenuBar(fixtureInput([editor, control], windows: [window(1), window(2, x: 700)]),
                                 children: [editor: [child(0, x: 507)]])
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        await engine.refresh()
        let first = await engine.currentCatalog()
        system.state.withLock {
            $0.snapshot = fixtureInput([control, editor], windows: [window(2, x: 700), window(1)])
        }
        for tick in 1...20 {
            time.withLock { $0 = start + .seconds(3 * tick) }
            await engine.refresh()
            #expect(await engine.cadence.seconds == (tick == 20 ? 15 : 3))
        }
        #expect(await engine.currentCatalog() == first)
        #expect(system.state.withLock { $0.reads } == [editor: 1, control: 1])
        await engine.refresh(.interaction)
        #expect(await engine.cadence.seconds == 3)
        time.withLock { $0 += .seconds(60) }
        await engine.refresh()
        #expect(await engine.cadence.seconds == 15)
        system.state.withLock {
            $0.snapshot = fixtureInput([editor, control], windows: [window(1, x: 1000), window(2, x: 700)])
            $0.children[editor] = [child(0, x: 1007)]
        }
        await engine.refresh()
        #expect(await engine.cadence.seconds == 3)
        #expect(system.state.withLock { $0.reads } == [editor: 2, control: 1])
        #expect(await engine.currentCatalog()[.app(editor.bundleID)]?.frame.minX == 1007)
        #expect(system.state.withLock { $0.inputs == 3 && $0.trackedReads == 21 && $0.menuReads == 0 })
        time.withLock { $0 += .seconds(60) }
        await engine.refresh()
        await engine.refresh(.invalidateAll)
        #expect(await engine.cadence.seconds == 3)
        #expect(system.state.withLock { $0.reads } == [editor: 3, control: 2])
    }

    @Test func failedFirstReadBacksOffIndependentlyAndWindowChangeRestartsIt() async {
        let start = ContinuousClock.now
        let time = Mutex(start)
        let system = FakeMenuBar(fixtureInput([editor, control], windows: [window(1, pid: editor.pid)]))
        system.state.withLock { $0.failures = [editor, control] }
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        var readsAt: [Int] = []
        for second in 0...215 {
            time.withLock { $0 = start + .seconds(second) }
            if second == 211 {
                system.state.withLock {
                    $0.snapshot = fixtureInput([editor, control], windows: [window(1, x: 760, pid: editor.pid)])
                }
            }
            await engine.refresh()
            if system.state.withLock({ $0.reads[editor] ?? 0 }) > readsAt.count { readsAt.append(second) }
        }
        #expect(readsAt == [0, 3, 9, 21, 45, 93, 153, 211, 214])
        #expect(system.state.withLock { $0.reads[control] } == 8)
    }

    @Test func shelfPressRefreshesTheItemEvenDuringBackoff() async throws {
        let time = Mutex(ContinuousClock.now)
        let pressedAt = Mutex<CGFloat?>(nil)
        let system = FakeMenuBar(children: [editor: [child(0, x: 700)]]) { system, child in
            pressedAt.withLock { $0 = child.frame.minX }
            system.state.withLock { $0.menus = [window(9, layer: 101, pid: editor.pid, onScreen: true)] }
        }
        let engine = Engine26(system: system, now: { time.withLock { $0 } })
        await engine.refresh()
        system.state.withLock { $0.failures = [editor] }
        await engine.refresh(.invalidateAll)
        system.state.withLock {
            $0.failures = []
            $0.children[editor] = [child(0, x: 750)]
        }
        _ = try await engine.open(.app(editor.bundleID))
        #expect(pressedAt.withLock { $0 } == 750)
        #expect(system.state.withLock { $0.inputs == 3 && $0.trackedReads == 0 && $0.menuReads >= 2 })
        #expect(system.state.withLock { $0.reads[editor] } == 3)
    }

    @Test func relaunchPublishesTheNewOwnerEvenAtAnIdenticalPosition() async throws {
        let next = MenuBarApp(pid: editor.pid + 1, bundleID: editor.bundleID, name: editor.name)
        let system = FakeMenuBar(children: [editor: [child(0, x: 700)], next: [child(0, x: 700)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        let first = try #require(await engine.currentCatalog().items.first)
        system.state.withLock { $0.snapshot = fixtureInput([next]) }
        await engine.refresh(.discovery)
        let second = try #require(await engine.currentCatalog().items.first)
        #expect(first.key == second.key && first.frame == second.frame)
        #expect(first.ownerPID == editor.pid && second.ownerPID == next.pid)
    }

    @Test(arguments: [editor.pid, control.pid])
    func resizingInPlacePreservesAXInsetsAndOperationsForceFreshReads(host: Int32) async {
        func input(x: CGFloat, width: CGFloat) -> CatalogInput {
            let frame = CGRect(x: x, y: 0, width: width, height: 33)
            let item = MenuBarWindow(id: 1, pid: host, layer: 25, frame: frame, onScreen: true)
            return fixtureInput([editor, control], windows: [item])
        }
        let system = FakeMenuBar(input(x: 960, width: 38), children: [editor: [child(1, x: 967)]])
        let engine = Engine26(system: system)
        let key = ItemKey.app(editor.bundleID, index: 1)
        await engine.refresh()
        system.state.withLock { $0.snapshot = input(x: 900, width: 98) }
        await engine.refresh()
        #expect(await engine.currentCatalog()[key]?.frame == CGRect(x: 907, y: 4, width: 84, height: 24))
        // The widened frame still extends past the notch. Shrinking it parks the whole item.
        #expect(await engine.currentCatalog()[key]?.zone == .visible)
        system.state.withLock { $0.snapshot = input(x: 900, width: 38) }
        await engine.refresh()
        #expect(await engine.currentCatalog()[key]?.frame.width == 24)
        #expect(await engine.currentCatalog()[key]?.zone == .notchZone)
        #expect(system.state.withLock { $0.reads } == [editor: 1, control: 1])
        system.state.withLock { $0.children[editor] = [child(1, x: 949)] }
        #expect(system.state.withLock { $0.inputs == 1 && $0.trackedReads == 2 })
        await engine.synchronize()
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 2 })
        #expect(await engine.currentCatalog()[key]?.frame.minX == 949)
        #expect(system.state.withLock { $0.reads } == [editor: 2, control: 1])
    }
}

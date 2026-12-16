import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import Engine26

@Suite struct GapFitTests {
    private static let shelf = Set((0...4).map { ItemKey.app(editor.bundleID, index: $0) })
    private static let bar = [ItemKey.app(editor.bundleID, index: 5)]

    /// 23:51 windows with the seven earlier off-screen neighbours omitted.
    /// At rest, Codex's window starts at 972 (AX 979) and the near
    /// divider's window at 1074 (zero-length button centred at 1082).
    private static func install(in state: inout FakeMenuBar.State, length: CGFloat = 0,
                                claude: Bool = false, shortened: Bool = false, parked: Int = 0) {
        func window(_ id: UInt32, _ x: CGFloat, _ width: CGFloat) -> MenuBarWindow {
            MenuBarWindow(id: id, pid: control.pid, layer: 25,
                          frame: CGRect(x: x, y: 0, width: width, height: 33), onScreen: x + width > 0)
        }
        let near = window(640, 1074 - length, 16 + length)
        let end = (claude ? 932 : [972, 1010, 1042, 1074][min(3, max(0, parked))]) - length
        let width: CGFloat = shortened ? 40 : 5016
        let far = window(642, end - width, width)
        let windows = [
            window(304, parked >= 1 ? -4350 : 972 - length, 38),
            window(112, parked >= 2 ? -4312 : 1010 - length, 32),
            window(82, parked >= 3 ? -4280 : 1042 - length, 32),
            window(497, shortened && parked == 0 ? end - width - 45 : -4135, 45),
            window(139, claude ? 932 : -4175, 40),
            window(48, 1090, 32)
        ]
        let titles = ["Codex", "Ollama", "1Password", "Docker", "Claude", "Spotlight"]
        state.children[editor] = windows.enumerated().map { index, window in
            let frame = window.frame.insetBy(dx: index == 0 ? 7 : -1, dy: 4.5)
            return MenuBarChild(index: index, identifier: nil, title: titles[index], frame: frame)
        }
        state.useSnapshotWindows = true
        state.snapshot = CatalogInput(apps: [editor], screens: [laptop], windows: windows + [far, near],
                                      trusted: true, dividerIDs: (642, 640), dividerInset: 8)
        state.dividers = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0),
                                       windows: [far, near], nearLength: length)
    }

    @Test(arguments: [false, true])
    func parksOverflowThenTriesTheWindowGapBeforeAnyJoin(closes: Bool) async throws {
        let saved = Mutex<Data?>(nil)
        let store = NotchFitStore(read: { saved.withLock { $0 ?? Data() } },
                                  write: { data in saved.withLock { $0 = data } })
        let system = FakeMenuBar()
        system.state.withLock { state in
            Self.install(in: &state, claude: true)
            state.onFarChange = { state, expanded in
                Self.install(in: &state, claude: !expanded, shortened: !expanded)
            }
            state.onDrop = { state in Self.install(in: &state, shortened: true) }
            state.onNearRequest = { state, request in
                guard case .exactly(let length) = request else { return }
                #expect(state.farRequests == [false, true])
                if closes { Self.install(in: &state, length: length) }
            }
        }
        let engine = Engine26(system: system, fitStore: store)
        await engine.synchronize()
        let claude = ItemMove(.app(editor.bundleID, index: 4), to: .offScreen, at: 0)
        let row = try await engine.prepareNotch(overflow: [claude], shelf: Self.shelf, menuBar: Self.bar,
                                                in: engine.currentCatalog())
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 1)
        let lengths = system.state.withLock { $0.lengthRequests.filter { $0 != .keep } }
        if closes {
            #expect(lengths == [.exactly(118)])
            #expect(row.notchOverflow == nil)
            #expect(row.items.filter { $0.zone == .notchZone }.compactMap(\.title) == ["Codex", "Ollama", "1Password"])
        } else {
            #expect(lengths == [.exactly(118), .exactly(0)])
            let failure = NotchOverflow(gap: 118, keys: Self.shelf, menuBar: Self.bar)
            #expect(row.notchOverflow == failure)
            // The first drag parked Claude. Each subsequent drop removes
            // the leftmost remaining window, advancing the far divider.
            system.state.withLock { state in
                state.onFarChange = { state, expanded in
                    let count = state.actions.filter { $0 == .save }.count - 1
                    Self.install(in: &state, shortened: !expanded, parked: count)
                }
                state.onDrop = { state in
                    let count = state.actions.filter { $0 == .save }.count - 1
                    Self.install(in: &state, shortened: true, parked: count)
                }
            }
            let parking = (0...2).map { ItemMove(.app(editor.bundleID, index: $0), to: .offScreen, at: 0) }
            try await engine.perform(parking)
            #expect(await engine.currentCatalog().parkedOffScreenOverflow == Self.shelf)
            #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == lengths)
            let next = FakeMenuBar()
            next.state.withLock { Self.install(in: &$0, parked: 3) }
            let restarted = Engine26(system: next, fitStore: store)
            await restarted.synchronize()
            let parked = await restarted.currentCatalog()
            #expect(parked.notchOverflow == failure)
            #expect(parked.parkedOffScreenOverflow == Self.shelf)
        }
    }

    @Test(arguments: [3, 4])
    func emptyZoneUsesTheThreePointTolerance(gap: CGFloat) async throws {
        let system = FakeMenuBar()
        system.state.withLock { state in
            Self.install(in: &state, length: 118 - gap, parked: 3)
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let row = try await engine.prepareNotch(overflow: [], shelf: Self.shelf, menuBar: Self.bar,
                                                in: engine.currentCatalog())
        let lengths = system.state.withLock { $0.lengthRequests.filter { $0 != .keep } }
        #expect(lengths == (gap == 3 ? [] : [.exactly(118), .exactly(114)]))
        #expect((row.notchOverflow != nil) == (gap == 4))
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func exposedNeighbourStopsTheRecordedDockerRetryBeforeFarRestores() async throws {
        let system = FakeMenuBar()
        system.state.withLock { state in
            Self.install(in: &state)
            state.onFarChange = { state, expanded in Self.install(in: &state, shortened: !expanded) }
            state.onDrop = { _ in } // Docker remains at x886…933, Codex at x979…1003.
        }
        let engine = Engine26(system: system)
        let move = ItemMove(.app(editor.bundleID, index: 3), to: .notchZone, at: 0)
        let destination = MoveDestination(region: .notchZone, left: nil, right: nil)
        await engine.synchronize()
        await #expect(throws: ItemEngineError.openNotchGap) {
            try await engine.relocate(move, to: destination, batch: 1)
        }
        #expect(system.state.withLock { $0.farRequests } == [false, true])
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 1)
        #expect(await engine.currentCatalog()[move.key]?.zone == .offScreen)
    }

    @Test func unverifiedNotchDropOnTheRightStopsAtOneDrag() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1100)]])
        system.state.withLock { state in
            state.onDrop = { $0.children[editor] = [child(0, x: 979)] }
        }
        let engine = Engine26(system: system)
        let move = ItemMove(.app(editor.bundleID), to: .notchZone, at: 0)
        await #expect(throws: ItemEngineError.moveFailed(move, cause: .openNotchGap)) {
            try await engine.perform([move])
        }
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 1)
        let result = await engine.rememberOpenGap(shelf: [move.key], menuBar: [], in: engine.currentCatalog())
        #expect(result.notchOverflow?.keys == [move.key])
    }
}

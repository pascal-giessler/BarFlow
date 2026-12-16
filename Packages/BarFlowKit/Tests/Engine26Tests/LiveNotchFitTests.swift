import Foundation
import ItemEngine
import ItemIdentity
import Synchronization
import Testing
@testable import Engine26

/// Local reconstructions in docs/notch-layout-rule.md. The logs show the divider
/// and some AX frames, so the role and inset of each neighbour are explicit.
@Suite struct LiveNotchFitTests {
    private struct Sample: Sendable {
        let edges: DividerFrames
        let input: CatalogInput
        let children: [MenuBarChild]
        let order: MoveOrder

        // Windows left to right. A nil title marks the divider. Negative insets
        // reproduce the 2 pt wider AX bounds of Teams and Ollama.
        init(_ left: CGFloat, _ row: [(String?, CGFloat, CGFloat)], shelf: Set<String>,
             indices: [String: Int] = [:]) {
            var windows: [MenuBarWindow] = []
            var children: [MenuBarChild] = []
            var order = MoveOrder(.empty)
            func window(_ id: UInt32, _ x: CGFloat, _ width: CGFloat) -> MenuBarWindow {
                MenuBarWindow(id: id, pid: control.pid, layer: 25,
                              frame: CGRect(x: x, y: 0, width: width, height: 33), onScreen: true)
            }
            let far = window(1, left - 5016, 5016)
            var x = left
            for (name, width, inset) in row {
                defer { x += width }
                guard let name else {
                    windows.append(window(2, x, width))
                    continue
                }
                let index = indices[name] ?? children.count
                windows.append(window(UInt32(10 + index), x, width))
                let frame = CGRect(x: x + inset, y: 4.5, width: width - 2 * inset, height: 24)
                children.append(MenuBarChild(index: index, identifier: nil, title: name, frame: frame))
                let key = ItemKey.app(editor.bundleID, index: index)
                if shelf.contains(name) { order.notchZone.append(key) } else { order.menuBar.append(key) }
            }
            let near = windows.first { $0.id == 2 }!
            self.children = children
            self.order = order
            edges = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0),
                                  windows: [far, near], nearLength: near.frame.width - 16)
            input = CatalogInput(apps: [editor], screens: [laptop], windows: [far] + windows,
                                 trusted: true, dividerIDs: (1, 2), dividerInset: 8)
        }

        func install(in state: inout FakeMenuBar.State) {
            state.snapshot = input
            state.dividers = edges
            state.children[editor] = children
        }

        func system() -> FakeMenuBar {
            let system = FakeMenuBar()
            system.state.withLock { install(in: &$0) }
            return system
        }
    }

    private static let teams = ("Teams", CGFloat(36), CGFloat(-1))
    private static let codex = ("Codex", CGFloat(38), CGFloat(7))
    private static let ollama = ("Ollama", CGFloat(33), CGFloat(-1))

    private func lengths(_ system: FakeMenuBar) -> [NearDividerLength] {
        system.state.withLock { $0.lengthRequests.filter { $0 != .keep } }
    }

    @Test func runOneClosesTheMeasuredGapInOneWrite() async throws {
        let start = Sample(924, [("Docker", 45, -1), (nil, 16, 8), Self.codex, Self.teams, Self.ollama],
                           shelf: ["Docker"])
        let after = Sample(911, [("Docker", 45, -1), (nil, 29, 8), Self.codex, Self.teams, Self.ollama],
                           shelf: ["Docker"])
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(13) { after.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(start.order.notchZone[0], to: .notchZone, at: 0)])
        try await engine.perform([])
        #expect(lengths(system) == [.exactly(13)])
        #expect(await engine.currentCatalog().items.first?.frame.maxX == 957)
        #expect(await engine.currentCatalog().notchOverflow == nil)
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func runThreeMovesTeamsAcrossBeforeFitting() async throws {
        let password = ("1Password", CGFloat(32), CGFloat(-1))
        let start = Sample(951, [(nil, 40, 8), password, Self.teams, Self.ollama], shelf: ["Teams"])
        let indices = ["1Password": 0, "Teams": 1]
        let joined = Sample(951, [Self.teams, (nil, 40, 8), password, Self.ollama], shelf: ["Teams"], indices: indices)
        let after = Sample(920, [Self.teams, (nil, 71, 8), password, Self.ollama], shelf: ["Teams"], indices: indices)
        let system = start.system()
        system.state.withLock { state in
            state.onDrop = { joined.install(in: &$0) }
            state.onNearRequest = { state, request in
                if request == .exactly(55) { after.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        let teams = start.order.notchZone[0]
        try await engine.perform([ItemMove(teams, to: .notchZone, at: 0)])
        try await engine.perform([])
        #expect(lengths(system) == [.exactly(55)])
        #expect(await engine.currentCatalog()[teams]?.zone == .notchZone)
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 1)
    }

    @Test(arguments: [2, 4, 5])
    func exchangedRowsRevertThenParkTheEntireShelfOnce(run: Int) async throws {
        let shelf: [(String?, CGFloat, CGFloat)] = run == 4 ? [
            ("Disk Growth", 46, -1), ("Claude", 40, -1), ("Tailscale", 38, 7), ("Docker", 45, -1),
            ("1Password", 32, -1), Self.codex, Self.teams,
        ] : [Self.codex, Self.teams]
        let names = Set(shelf.compactMap { $0.0 })
        let length: CGFloat = run == 2 ? 24 : 0
        let left: CGFloat = run == 2 ? 945 : run == 4 ? 768 : 969
        let start = Sample(left, shelf + [(nil, length + 16, 8), Self.ollama], shelf: names)
        // The 33 pt neighbour passes the divider. AX key order alone is unchanged.
        let crossed = Sample(left - (87 - length), shelf + [Self.ollama, (nil, 103, 8)], shelf: names)
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(87) { crossed.install(in: &state) }
                if request == .exactly(length) { start.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let initial = await engine.currentCatalog()
        let joins = start.order.notchZone.filter { initial[$0]?.zone == .visible }.map { ItemMove($0, to: .notchZone, at: 0) }
        try await engine.perform(joins)
        let restored = await engine.currentCatalog()
        let overflow = try #require(restored.notchOverflow)
        #expect(overflow.keys == Set(start.order.notchZone))
        #expect(restored.parkedOffScreenOverflow.isEmpty)
        #expect(overflow.gap == 87 - length)
        #expect(restored.items.last?.side == .menuBar)
        try await engine.perform(joins)
        #expect(lengths(system) == [.exactly(87), .exactly(length)])
        #expect(system.state.withLock { $0.actions.isEmpty })

        // Replay the applier's single off-screen plan, including a refresh
        // after every drop. The parking order behind the far divider is arbitrary.
        system.state.withLock { state in
            state.onDrop = { state in
                guard case .command(.down, let point) = state.actions.dropLast(2).last,
                      var children = state.children[editor],
                      let index = children.firstIndex(where: { $0.frame.midX == point.x }) else { return }
                let item = children[index]
                let frame = item.frame.offsetBy(dx: -10_000, dy: 0)
                children[index] = MenuBarChild(index: item.index, identifier: nil, title: item.title, frame: frame)
                state.children[editor] = children
            }
        }
        try await engine.perform(start.order.notchZone.map { ItemMove($0, to: .offScreen, at: 0) })
        let final = await engine.currentCatalog()
        #expect(final.notchOverflow == overflow)
        #expect(final.parkedOffScreenOverflow == overflow.keys)
        #expect(final.items.filter { $0.zone != .offScreen }.map(\.key) == start.order.menuBar)
        try await engine.perform([])
        #expect(lengths(system) == [.exactly(87), .exactly(length)])
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == names.count)
    }

    @Test func verificationRejectsAnExposedFrameEvenWithOrderIntactAndRetriesANewWidth() async throws {
        let start = Sample(938, [Self.teams, (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let exposed = Sample(920, [("Teams", 36, -4), (nil, 65, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let changed = Sample(936, [("Teams", 38, -1), (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let accepted = Sample(918, [("Teams", 38, -1), (nil, 65, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(49) { exposed.install(in: &state) }
                if request == .exactly(31) { start.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        try await engine.fitNearDivider(order: start.order, batch: 1)
        try await engine.fitNearDivider(order: start.order, batch: 2)
        #expect(lengths(system) == [.exactly(49), .exactly(31)])
        #expect(await engine.currentCatalog().notchOverflow?.keys == Set(start.order.notchZone))
        system.state.withLock { state in
            changed.install(in: &state)
            state.onNearRequest = { state, request in
                if request == .exactly(49) { accepted.install(in: &state) }
            }
        }
        try await engine.fitNearDivider(order: changed.order, batch: 3)
        #expect(lengths(system) == [.exactly(49), .exactly(31), .exactly(49)])
        #expect(await engine.currentCatalog().notchOverflow == nil)
    }

    @Test func restartRestoresOverflowBeforeTheFirstDividerMatchAndRechecksNewGeometry() async throws {
        let saved = Mutex<Data?>(nil)
        let store = NotchFitStore(read: { saved.withLock { $0 ?? Data() } },
                                  write: { data in saved.withLock { $0 = data } })
        let start = Sample(938, [Self.teams, (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let system = start.system()
        let engine = Engine26(system: system, fitStore: store)
        await engine.synchronize()
        try await engine.fitNearDivider(order: start.order, batch: 1)
        let failure = try #require(await engine.currentCatalog().notchOverflow)
        #expect(lengths(system) == [.exactly(49), .exactly(31)])
        let next = start.system()
        next.state.withLock {
            $0.snapshot = fixtureInput(windows: start.input.windows)
            // Before the dividers return, the previously parked item appears elsewhere in the row.
            $0.children[editor]?[0].frame.origin.x = 1150
        }
        let restarted = Engine26(system: next, fitStore: store)
        await restarted.refresh()
        #expect(await restarted.currentCatalog().notchOverflow == failure)
        next.state.withLock { start.install(in: &$0) }
        await restarted.refresh(.invalidateAll)
        try await restarted.fitNearDivider(order: start.order, batch: 2)
        #expect(lengths(next).isEmpty)
        #expect(await restarted.currentCatalog().notchOverflow == failure)
        let changed = Sample(936, [("Teams", 38, -1), (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        next.state.withLock { changed.install(in: &$0) }
        await restarted.refresh()
        #expect(await restarted.currentCatalog().notchOverflow == nil)
    }

    @Test func exchangingTwoHiddenNeighboursStillRequiresRollback() async throws {
        let start = Sample(900, [Self.teams, Self.codex, (nil, 47, 8), Self.ollama], shelf: ["Teams", "Codex"])
        let crossed = Sample(882, [Self.codex, Self.teams, (nil, 65, 8), Self.ollama],
                             shelf: ["Teams", "Codex"], indices: ["Teams": 0, "Codex": 1])
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(49) { crossed.install(in: &state) }
                if request == .exactly(31) { start.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        try await engine.fitNearDivider(order: start.order, batch: 1)
        #expect(lengths(system) == [.exactly(49), .exactly(31)])
        #expect(await engine.currentCatalog().notchOverflow != nil)

        // Same divider, keys and widths, but a different starting order.
        let changed = Sample(900, [Self.codex, Self.teams, (nil, 47, 8), Self.ollama],
                             shelf: ["Teams", "Codex"], indices: ["Teams": 0, "Codex": 1])
        system.state.withLock { changed.install(in: &$0) }
        try await engine.fitNearDivider(order: changed.order, batch: 2)
        #expect(lengths(system) == [.exactly(49), .exactly(31), .exactly(49)])
        #expect(await engine.currentCatalog().notchOverflow == nil)
    }

    @Test func cancellingDuringTheTrialRestoresTheOriginalLength() async throws {
        let start = Sample(938, [Self.teams, (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let crossed = Sample(920, [Self.teams, Self.codex, (nil, 65, 8), Self.ollama], shelf: ["Teams"])
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(49) { crossed.install(in: &state) }
                if request == .exactly(31) { start.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let attempt = Task { try await engine.fitNearDivider(order: start.order, batch: 1) }
        let deadline = ContinuousClock.now + .seconds(2)
        while lengths(system).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        attempt.cancel()
        await #expect(throws: ItemEngineError.paused(reason: "The move was cancelled.")) {
            try await attempt.value
        }
        #expect(lengths(system) == [.exactly(49), .exactly(31)])
        #expect(await engine.currentCatalog().items.last?.side == .menuBar)
        #expect(await engine.currentCatalog().notchOverflow == nil)
    }

    @Test func failedRestorationCannotAuthorizeParking() async {
        let start = Sample(938, [Self.teams, (nil, 47, 8), Self.codex, Self.ollama], shelf: ["Teams"])
        let crossed = Sample(920, [Self.teams, Self.codex, (nil, 65, 8), Self.ollama], shelf: ["Teams"])
        let stuck = Sample(938, [Self.teams, Self.codex, (nil, 47, 8), Self.ollama], shelf: ["Teams"])
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(49) { crossed.install(in: &state) }
                if request == .exactly(31) { stuck.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        await #expect(throws: ItemEngineError.paused(reason: "Could not verify the original Menu bar order after restoring the near divider.")) {
            try await engine.fitNearDivider(order: start.order, batch: 1)
        }
        #expect(lengths(system) == [.exactly(49), .exactly(31)])
        #expect(await engine.currentCatalog().notchOverflow == nil)
    }

    /// Repack the five remaining windows from 23:31 against the same near
    /// right edge (1090). Test the initial zero length and a previous, longer fit.
    @Test(arguments: [0, 130])
    func crowdedPrefixFitsBothEdgesInOneResize(previous: CGFloat) async throws {
        let group: [(String?, CGFloat, CGFloat)] = [
            ("Ollama", 32, -1), Self.codex, Self.teams, ("1Password", 32, -1), ("Claude", 40, -1)
        ]
        let names = Set(group.compactMap { $0.0 })
        let start = Sample(896 - previous, group + [(nil, previous + 16, 8), ("Spotlight", 32, -1)], shelf: names)
        let after = Sample(778, group + [(nil, 134, 8), ("Spotlight", 32, -1)], shelf: names)
        let system = start.system()
        system.state.withLock { state in
            state.onNearRequest = { state, request in
                if request == .exactly(118) { after.install(in: &state) }
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform(start.order.notchZone.map { ItemMove($0, to: .notchZone, at: 0) })
        try await engine.perform([])
        let result = await engine.currentCatalog()
        #expect(lengths(system) == [.exactly(118)])
        #expect(result.notchOverflow == nil)
        #expect(result.farDividerMaxX == 778)
        let parked = result.items.filter { $0.side == .shelf }
        #expect(parked.compactMap(\.windowWidth) == [32, 38, 36, 32, 40])
        #expect(parked.allSatisfy { $0.frame.minX >= 768 && $0.frame.maxX <= 959 })
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test(arguments: [767, 768])
    func leftEdgeChecksTheFarWindowEvenWhenAllAXFramesAreCovered(left: CGFloat) async throws {
        let start = Sample(left, [Self.codex, ("Wide", 918 - left, 7), (nil, 16, 8), Self.ollama],
                           shelf: ["Codex", "Wide"])
        let system = start.system()
        let engine = Engine26(system: system)
        try await engine.perform([])
        let catalog = await engine.currentCatalog()
        #expect(catalog.items.first?.frame.minX == left + 7)
        if left < 768 {
            #expect(catalog.notchOverflow?.keys == Set(start.order.notchZone))
            try await engine.perform([])
            #expect(await engine.currentCatalog().notchOverflow == catalog.notchOverflow)
        } else {
            #expect(catalog.notchOverflow == nil)
        }
        #expect(lengths(system).isEmpty)
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func threePointGapKeepsTheNotchZone() async throws {
        let start = Sample(921, [Self.codex, (nil, 16, 8), Self.ollama], shelf: ["Codex"])
        let system = start.system()
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(lengths(system).isEmpty)
        #expect(await engine.currentCatalog().notchOverflow == nil)
    }
}

import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct NotchRowTests {
    private static let disk = ItemKey.app(editor.bundleID)
    private static let ollama = ItemKey.app(editor.bundleID, index: 7)
    private static let spotlight = ItemKey.app(editor.bundleID, index: 8)

    // Main after the failed 95 pt fit. Only the items left of the divider shift with it.
    private static func row(shift: CGFloat = 0, ollamaX: CGFloat? = nil) -> [MenuBarChild] {
        let items: [(String, CGFloat, CGFloat)] = [
            ("Disk Growth", 672, 720), ("Claude", 718, 760), ("Tailscale", 766, 790),
            ("Docker", 796, 843), ("Teams", 841, 879), ("1Password", 877, 911),
            ("Codex", 917, 941), ("Ollama", 947, 982), ("Spotlight", 1091, 1125),
        ]
        return items.enumerated().map { index, item in
            let x = index == 8 ? item.1 : item.1 + shift
            let frame = CGRect(x: index == 7 ? ollamaX ?? x : x, y: 4, width: item.2 - item.1, height: 24)
            return MenuBarChild(index: index, identifier: nil, title: item.0, frame: frame)
        }
    }

    private static func edges(_ x: CGFloat, _ length: CGFloat, shift: CGFloat = 0, inset: CGFloat = 1) -> DividerFrames {
        let far = CGRect(x: -4336 + shift, y: 0, width: 5002, height: 33)
        let near = CGRect(x: x, y: 0, width: length, height: 33)
        let windows = [far, near].map { $0.insetBy(dx: -inset, dy: 0) }.enumerated().map { index, frame in
            MenuBarWindow(id: UInt32(index + 1), pid: control.pid, layer: 25, frame: frame, onScreen: true)
        }
        return DividerFrames(far: far, near: near, windows: windows, nearLength: length)
    }

    private static func input(_ edges: DividerFrames) -> CatalogInput {
        CatalogInput(apps: [editor], screens: [laptop], windows: edges.windows, trusted: true,
                     dividerIDs: (far: 1, near: 2), dividerInset: edges.near.minX - edges.nearWindow.minX)
    }

    @Test func mainLeavesTeamsAndPasswordBetweenDividersForOneFit() async throws {
        // Reconstruct the start from the recorded window, item widths and divider sides.
        let start = Self.edges(1051, 0, inset: 8)
        #expect(start.nearWindow.minX == 1043 && start.nearWindow.maxX == 1059)
        let items: [(String, CGFloat, CGFloat)] = [
            ("Disk Growth", 838, 48), ("Claude", 884, 42), ("Tailscale", 932, 24),
            ("1Password", 972, 34), ("Teams", 1004, 38), ("Ollama", 1058, 34),
            ("Spotlight", 1091, 34), ("Docker", 1131, 47), ("Codex", 1184, 24),
        ]
        let children = items.enumerated().map { index, item in
            MenuBarChild(index: index, identifier: nil, title: item.0,
                         frame: CGRect(x: item.1, y: 4.5, width: item.2, height: 24))
        }
        let system = FakeMenuBar(Self.input(start), children: [editor: children])
        system.state.withLock { state in
            state.dividers = start
            state.onDrop = { state in
                // Each drop joins at the left of the parked group.
                guard case .command(.up, let point) = state.actions.last,
                      case .command(.down, let source) = state.actions.dropLast(2).last,
                      var row = state.children[editor],
                      let index = row.firstIndex(where: { $0.frame.midX == source.x }) else { return }
                let item = row[index]
                let frame = CGRect(x: point.x - 6 - item.frame.width, y: 4.5, width: item.frame.width, height: 24)
                row[index] = MenuBarChild(index: index, identifier: nil, title: item.title, frame: frame)
                state.children[editor] = row
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let catalog = await engine.currentCatalog()
        #expect(catalog.items.filter { $0.side == .shelf && $0.zone == .visible }.compactMap(\.title)
                == ["1Password", "Teams"])
        let order = MoveOrder(catalog)
        #expect(order.notchZone.compactMap { catalog[$0]?.title } == ["Disk Growth", "Claude", "Tailscale"])
        let moves = [4, 3, 7, 8].map { ItemMove(.app(editor.bundleID, index: $0), to: .notchZone, at: 3) }
        try await engine.perform(moves)
        let final = await engine.currentCatalog()
        #expect(final.notchOverflow?.keys.count == 7)
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 2)
        let lengths = system.state.withLock { $0.lengthRequests.filter { $0 != .keep } }
        #expect(lengths == [.exactly(87), .exactly(0)])
        #expect(system.state.withLock { $0.dividers.near.minX } == 1051)
    }

    @Test func measuredRowNeedsOllamaBetweenTheNearDividerAndSpotlight() throws {
        let edges = Self.edges(989, 95)
        let input = Self.input(edges)
        let bad = input.catalog(records: [editor: Self.row()], takenAt: .now).catalog
        #expect(edges.nearWindow.minX == 988 && edges.nearWindow.maxX == 1085)
        #expect(bad[Self.ollama]?.side == .shelf)
        var order = MoveOrder(bad)
        let move = ItemMove(Self.ollama, to: .menuBar, at: 0, right: Self.spotlight)
        let destination = try order.insert(move)
        let fit = NearDividerFit(order: order, notchEdge: 956)
        #expect(fit.shelf.count == 7)
        #expect(!fit.isSatisfied(in: bad, dividers: edges))
        #expect(order.menuBarCorrections(in: bad, dividers: edges) == [move])
        let frames = Dictionary(uniqueKeysWithValues: bad.items.map { ($0.key, $0.frame) })
        #expect(destination.point(frames: frames, dividers: edges)?.x == 1097)
        let fitted = Self.edges(956, 87, shift: 8)
        let records = Self.row(shift: 8, ollamaX: 1049)
        let crossed = Self.input(fitted).catalog(records: [editor: records], takenAt: .now).catalog
        // Ollama crossed successfully but seven items still spill to the left.
        #expect(!fit.isSatisfied(in: crossed, dividers: fitted))
        #expect(order.menuBarCorrections(in: crossed, dividers: fitted).isEmpty)

        // Park Disk Growth and Claude behind the far divider, so the far window can end at 769.
        var parked = records
        for index in 0...1 {
            parked[index].frame.origin.x -= 5100
            _ = try order.insert(ItemMove(parked[index].key(for: editor), to: .offScreen, at: 0))
        }
        let narrower = Self.edges(956, 87, shift: 8 + 94)
        let good = Self.input(narrower).catalog(records: [editor: parked], takenAt: .now).catalog
        #expect(NearDividerFit(order: order, notchEdge: 956).isSatisfied(in: good, dividers: narrower))
    }

    @Test func displacedOllamaMovesBeforeAssessingTheRestingRow() async throws {
        var initial = Self.row(ollamaX: 1057)
        initial[0] = child(0, x: 1130, title: "Disk Growth")
        let system = FakeMenuBar(children: [editor: initial])
        system.state.withLock { state in
            state.dividers = Self.edges(1027, 24)
            state.onDrop = { state in
                // Reconstruct the packed row by undoing the 71 pt growth. Moving Ollama
                // across then takes 41 pt from the divider's right edge, leaving 1043.
                if state.children[editor]?.first?.frame.minX == 1130 {
                    state.children[editor] = Self.row(shift: 71)
                    state.dividers = Self.edges(1060, 24, shift: 71)
                } else {
                    state.children[editor] = Self.row(ollamaX: 1049)
                    state.dividers = Self.edges(1019, 24)
                }
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(Self.disk, to: .notchZone, at: 4)])
        let actions = system.state.withLock { $0.actions }
        #expect(actions.filter { $0 == .save }.count == 2)
        #expect(actions.contains(.command(.down, CGPoint(x: 1035.5, y: 16))))
        #expect(actions.contains(.command(.up, CGPoint(x: 1097, y: 16))))
        #expect(system.state.withLock { $0.dividers.near.minX } == 1019)
        #expect(await engine.currentCatalog().items.filter { $0.zone == .visible }.map(\.key) == [Self.ollama, Self.spotlight])
    }

    @Test func staleMeasurementCannotChooseTheLengthForTheSettledWindows() async throws {
        let settled = Self.edges(1019, 24)
        let system = FakeMenuBar(Self.input(settled), children: [editor: Self.row(ollamaX: 1049)])
        system.state.withLock { state in
            state.dividers = Self.edges(1027, 24)
            state.onNearRequest = { state, request in
                if request == .keep, state.dividers.near.minX == 1027, state.fits > 1 { state.dividers = settled }
                if case .exactly(let length) = request {
                    state.dividers = Self.edges(1043 - length, length)
                    state.snapshot = Self.input(state.dividers)
                }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let order = MoveOrder(await engine.currentCatalog())
        try await engine.fitNearDivider(order: order, batch: 1)
        #expect(system.state.withLock { $0.dividers.near.minX } == 1019)
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func plannedJoinMovesOllamaWithoutDraggingTheDividerAcrossIt() async throws {
        let system = FakeMenuBar(children: [editor: Self.row(ollamaX: 1018)])
        system.state.withLock { state in
            state.dividers = Self.edges(1060, 24)
            state.onDrop = {
                $0.children[editor] = Self.row(ollamaX: 1049)
                $0.dividers = Self.edges(1019, 24)
            }
            state.onNearRequest = { state, request in
                if case .exactly(let length) = request { state.dividers = Self.edges(1043 - length, length) }
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(Self.ollama, to: .menuBar, at: 0, right: Self.spotlight)])
        let actions = system.state.withLock { $0.actions }
        #expect(actions.filter { $0 == .save }.count == 1)
        #expect(actions.contains(.command(.down, CGPoint(x: 1035.5, y: 16))))
        #expect(actions.contains(.command(.up, CGPoint(x: 1097, y: 16))))
        #expect(system.state.withLock { $0.lengthRequests.allSatisfy { $0 == .keep } })
        #expect(system.state.withLock { $0.dividers.near.minX } == 1019)
    }

    @Test func parkedRowAtZeroLengthNeedsNoGripOrGrowth() async throws {
        let start = Self.edges(1051, 0, inset: 8)
        let system = FakeMenuBar(Self.input(start), children: [editor: Self.row(ollamaX: 1058)])
        system.state.withLock { $0.dividers = start }
        try await Engine26(system: system).perform([])
        #expect(system.state.withLock { $0.lengthRequests.allSatisfy { $0 == .keep } })
    }

    @Test func wideEmptyGapNeverStartsAStepLoop() async throws {
        let start = Self.edges(1200, 24)
        let system = FakeMenuBar(Self.input(start), children: [editor: [child(0, x: 1240)]])
        system.state.withLock { $0.dividers = start }
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(system.state.withLock { $0.lengthRequests.allSatisfy { $0 == .keep } })
        #expect(await engine.currentCatalog().items.first?.side == .menuBar)
    }
}

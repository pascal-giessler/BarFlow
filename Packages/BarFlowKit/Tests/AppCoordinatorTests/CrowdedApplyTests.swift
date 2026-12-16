import Arranger
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@MainActor @Suite struct CrowdedApplyTests {
    private let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                           notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1555)
    private let shelf = ["Codex", "1Password", "Ollama", "Claude", "Teams", "Flow", "Toolbox",
                         "MicroSnitch", "Notion", "Citrix", "Magnet", "Docker"].map { ItemKey.app($0) }

    /// The 23:31 AX row. Window widths include spacing and can be smaller than AX bounds.
    private func recordedRow() -> ItemCatalog {
        let row: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("Docker", -4408, 47, 45), ("Magnet", -4355, 24, 38), ("Notion", 691, 34, 32),
            ("Toolbox", 731, 24, 38), ("Flow", 769, 46, 60), ("MicroSnitch", 821, 38, 36),
            ("Ollama", 857, 34, 32), ("Codex", 897, 24, 38), ("Teams", 927, 38, 36),
            ("Citrix", 971, 24, 38), ("1Password", 1001, 34, 32), ("Claude", 1033, 42, 40),
            ("Spotlight", 1089, 34, 32), ("Caffeine", 1282, 40, 38), ("OneDrive", 1328, 26, 40)
        ]
        let items = row.map { name, x, width, footprint in
            let frame = CGRect(x: x, y: 4, width: width, height: 24)
            let zone: Zone = frame.maxX > 959 ? .visible : geometry.zone(of: frame)
            let side: DividerSide = x < 0 ? .offScreen : (x < 1081 ? .shelf : .menuBar)
            var item = MenuBarItem(key: .app(name), appName: name, title: nil, frame: frame, zone: zone, side: side)
            item.windowWidth = footprint
            return item
        }
        var catalog = ItemCatalog(items: items, geometry: geometry)
        catalog.farDividerMaxX = 692 // Button ends at 685.
        return catalog
    }

    /// Replay the batch with right-packed windows. A join already between
    /// dividers keeps its relative position, as in Engine26.
    private func packed(_ row: ItemCatalog, after moves: [ItemMove]) throws -> ItemCatalog {
        let parked = Set(moves.filter { $0.region == .offScreen }.map(\.key))
        var right: CGFloat = 956
        var off: CGFloat = -4300
        var items: [MenuBarItem] = []
        for item in row.items.reversed() {
            if item.side == .menuBar {
                items.append(item)
                continue
            }
            let width = try #require(item.windowWidth)
            let behind = item.side == .offScreen || parked.contains(item.key)
            let centre = (behind ? off : right) - width / 2
            if behind { off -= width } else { right -= width }
            let frame = item.frame.offsetBy(dx: centre - item.frame.midX, dy: 0)
            var moved = MenuBarItem(key: item.key, appName: item.appName, title: nil, frame: frame,
                                    zone: geometry.zone(of: frame), side: behind ? .offScreen : .shelf)
            moved.windowWidth = width
            items.append(moved)
        }
        var result = ItemCatalog(items: items.sorted { $0.frame.minX < $1.frame.minX }, geometry: geometry)
        result.farDividerMaxX = right
        return result
    }

    @Test(arguments: [false, true])
    func crowdedRowSettlesOrHoldsWithoutFurtherInput(stuck: Bool) async throws {
        let row = recordedRow()
        let files = MemoryFiles()
        let bar = row.items.filter { $0.side == .menuBar }.map(\.key)
        let store = try await BartopStore.open(visible: bar, behindNotch: shelf,
                                               applicationSupport: files.directory, files: files)
        try await store.setWatchedItems([.app("Notion")])
        let snapshot = await store.snapshot
        let engine = FakeEngine()
        let initial = snapshot.arrangement(in: row, capabilities: engine.capabilities)
        #expect(initial.layout.shelf == shelf)
        #expect(initial.offScreenOverflow == Set(shelf.dropFirst(5)))
        let moves = Arranger.moves(from: row, to: initial)
        #expect(Set(moves.prefix(5).map(\.key)) == Set(shelf[5..<10]))
        #expect(moves.prefix(5).allSatisfy { $0.region == .offScreen })
        #expect(moves.dropFirst(5).allSatisfy { $0.region == .notchZone })
        let settled = try packed(row, after: moves)
        #expect(settled.farDividerMaxX == 778)
        #expect(settled.items.filter { $0.side == .shelf }.allSatisfy { $0.frame.minX >= 768 && $0.frame.maxX <= 959 })
        let final = snapshot.arrangement(in: settled, capabilities: engine.capabilities)
        #expect(final == initial)
        #expect(Arranger.moves(from: settled, to: final).isEmpty)

        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero) {
            if !stuck { engine.publish(settled) }
        }
        defer { applier.invalidate() }
        for _ in 0...EngineBartopApplier.maxChurn {
            applier.apply(snapshot, catalog: row, capabilities: engine.capabilities)
            let deadline = ContinuousClock.now + .seconds(2)
            while !applier.isIdle && ContinuousClock.now < deadline { await Task.yield() }
            try #require(applier.isIdle)
        }
        #expect(engine.batches == Array(repeating: moves, count: stuck ? 3 : 1))
        #expect((applier.heldReason != nil) == stuck)
    }
}

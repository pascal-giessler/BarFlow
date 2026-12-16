import Arranger
import BartopStore
import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing

@Suite struct CrowdedRowTests {
    let capabilities = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true)
    let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                   notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)

    private func item(_ name: String, _ x: CGFloat, _ width: CGFloat = 24) -> MenuBarItem {
        let frame = CGRect(x: x, y: 4, width: width, height: 24)
        return MenuBarItem(key: .app(name), appName: name, title: nil, frame: frame, zone: geometry.zone(of: frame))
    }

    /// Without a window match, 32 pt AX bounds occupy 32 - 2 + 16 = 46 pt.
    @Test(arguments: [false, true])
    func exactFitAndOneTooMany(extra: Bool) {
        var items = [item("A", 1000, 32), item("B", 1046, 32), item("C", 1092, 32), item("D", 1138, 33)]
        if extra { items.append(item("E", 1185)) }
        let catalog = ItemCatalog(items: items.reversed(), geometry: geometry)
        let shelf = items.map(\.key)
        let plan = Arranger.target(for: Bartop(name: "Main", shelf: shelf), catalog: catalog, capabilities: capabilities)
        #expect(plan.layout.shelf == shelf)
        #expect(plan.offScreenOverflow == Set(shelf.dropFirst(4)))
        #expect(plan.physicalTargets[shelf[3]] == .notchZone(3))
    }

    @Test func wideFirstItemDoesNotLetLaterItemsSkipAhead() {
        let items = [item("Wide", 1000, 172), item("Small", 1186)]
        let shelf = items.map(\.key)
        let plan = Arranger.target(for: Bartop(name: "Main", shelf: shelf),
                                   catalog: ItemCatalog(items: items, geometry: geometry), capabilities: capabilities)
        #expect(plan.offScreenOverflow == Set(shelf))
    }

    @Test func overflowLeavesBeforeNotchAndMenuBarJoins() {
        let items = [item("A", -4408), item("E", 800), item("Bar", 851), item("B", 975),
                     item("C", 1013), item("D", 1051), item("F", 1089), item("Anchor", 1127)]
        let shelf = ["A", "B", "C", "D", "E", "F"].map { ItemKey.app($0) }
        let bartop = Bartop(name: "Main", menuBar: [.app("Bar"), .app("Anchor")], shelf: shelf)
        let catalog = ItemCatalog(items: items, geometry: geometry)
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: capabilities)
        let moves = Arranger.moves(from: catalog, to: plan)
        #expect(moves.map(\.region) == [.offScreen, .offScreen, .notchZone, .notchZone, .notchZone, .notchZone, .menuBar])
        #expect(Set(moves.prefix(2).map(\.key)) == Set(shelf.suffix(2)))
        #expect(moves.filter { $0.region == .notchZone }.allSatisfy { $0.index == 0 })
        #expect(moves.last?.right == .app("Anchor"))
        #expect(moves.allSatisfy { move in
            [move.left, move.right].compactMap { $0 }.allSatisfy { !plan.offScreenOverflow.contains($0) }
        })
    }

    @Test func rememberedFailureParksOnlyTheRemainingPrefix() {
        let names = ["A", "B", "C", "D", "E", "F"]
        let shelf = names.map { ItemKey.app($0) }
        let bartop = Bartop(name: "Main", shelf: shelf)
        let failure = NotchOverflow(gap: 118, keys: Set(shelf.prefix(4)), menuBar: [])
        let row = [item("F", -4408), item("E", -4355), item("A", 921), item("B", 959),
                   item("C", 997), item("D", 1035)]
        let catalog = ItemCatalog(items: row, geometry: geometry, notchOverflow: failure)
        let fallback = Arranger.target(for: bartop, catalog: catalog, capabilities: capabilities)
        #expect(fallback.layout.shelf == shelf)
        #expect(fallback.offScreenOverflow == Set(shelf))
        #expect(Arranger.moves(from: catalog, to: fallback) == shelf.prefix(4).map { ItemMove($0, to: .offScreen, at: 0) })
        let parked = names.reversed().enumerated().map { item($0.element, -4408 + CGFloat($0.offset) * 38) }
        let settled = ItemCatalog(items: parked, geometry: geometry, notchOverflow: failure)
        #expect(Arranger.target(for: bartop, catalog: settled, capabilities: capabilities) == fallback)
        #expect(Arranger.moves(from: settled, to: fallback).isEmpty)
    }

    @Test func leftEdgeDriftCannotLookSettled() {
        func settled(_ x: CGFloat, far: CGFloat?) -> Bool {
            let a = item("A", x)
            var catalog = ItemCatalog(items: [a], geometry: geometry)
            catalog.farDividerMaxX = far
            let plan = Arranger.target(for: Bartop(name: "Main", shelf: [a.key]),
                                       catalog: catalog, capabilities: capabilities)
            return Arranger.moves(from: catalog, to: plan).isEmpty
        }
        #expect(!settled(691, far: nil))
        #expect(!settled(774, far: 767))
        #expect(settled(774, far: 768))
    }

    @Test(arguments: [3, 4])
    func rightEdgeDriftDefersTheJoinUntilTheFit(overlap: Int) {
        let button = item("Ollama", 932 + CGFloat(overlap))
        let catalog = ItemCatalog(items: [button], geometry: geometry)
        let target = Arranger.target(for: Bartop(name: "Main", shelf: [button.key]),
                                     catalog: catalog, capabilities: capabilities)
        let plan = Arranger.plan(from: catalog, to: target)
        #expect(plan.moves.isEmpty)
        #expect(plan.needsNotchFit == (overlap > 3))
        #expect(plan.isEmpty == (overlap == 3))
    }
}

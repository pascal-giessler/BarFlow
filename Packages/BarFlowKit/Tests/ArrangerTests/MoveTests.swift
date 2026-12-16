import Arranger
import BartopStore
import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing

@Suite struct MoveTests {
    let a = ItemKey.app("a"), b = ItemKey.app("b"), c = ItemKey.app("c"), d = ItemKey.app("d")

    @Test func noDragForAnIndexShiftCausedByLeavingTheMenuBar() {
        let current = Parking(menuBar: [a, b], notchZone: [c], offScreen: [d])
        #expect(planMoves(from: current, to: current).isEmpty)
        let target = Parking(menuBar: [b], notchZone: [c, a], offScreen: [d])
        #expect(planMoves(from: current, to: target) == [ItemMove(a, to: .notchZone, at: 1)])
    }

    /// The notch hides the zone's order and macOS reshuffles it at the notch edge: keep it.
    @Test func notchZoneKeepsItsOrderWatchedOrNot() throws {
        let current = Parking(notchZone: [b, c, a], offScreen: [d])
        let bartop = Bartop(name: "Main", shelf: [a, b, c], hidden: [d])
        let plan = Arranger.target(for: bartop, catalog: current.catalog, capabilities:
                                    EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true),
                                   watched: [b])
        let moves = Arranger.moves(from: current.catalog, to: plan)
        #expect(plan.layout.shelf == [a, b, c])
        #expect(moves.isEmpty)
    }

    /// The first real apply on the build Mac: Main's Shelf already sat in the notch zone in
    /// order except Claude, just right of the notch. One drag, not a reversal of the zone.
    @Test func aShelfAlreadyInOrderNeedsOnlyTheMisplacedItem() throws {
        let current = Parking(menuBar: [c, d], notchZone: [a, b])
        let bartop = Bartop(name: "Main", menuBar: [d], shelf: [a, c, b])
        let plan = Arranger.target(for: bartop, catalog: current.catalog, capabilities:
                                    EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true))
        let moves = Arranger.moves(from: current.catalog, to: plan)
        #expect(moves == [ItemMove(c, to: .notchZone, at: 2)])
        #expect(try replay(moves, from: current) == Parking(menuBar: [d], notchZone: [a, b, c]))
    }

    /// Live run 19: 1Password joined the Menu bar while Codex was still in it, the near divider
    /// came within 20 pt of the notch, and macOS reshuffled the items there. Leave first, join last.
    @Test func itemsLeaveTheMenuBarBeforeOthersJoinIt() throws {
        let current = Parking(menuBar: [b, c], notchZone: [a])
        let target = Parking(menuBar: [a, b], notchZone: [c])
        let moves = planMoves(from: current, to: target)
        #expect(moves.map(\.region) == [.notchZone, .menuBar])
        #expect(try replay(moves, from: current) == target)
    }

    /// Aligning the dividers changes which items count as Menu bar items, so an index can go
    /// stale before the drag (live run 20). Every move also names its settled neighbours.
    @Test func movesNameTheirSettledNeighbours() {
        let moves = planMoves(from: Parking(menuBar: [b, c, a]), to: Parking(menuBar: [a, b, c]))
        #expect(moves == [ItemMove(a, to: .menuBar, at: 0)])
        #expect(moves.first?.left == nil)
        #expect(moves.first?.right == b)
    }

    @Test func mainParksAllFourVisibleShelfItems() {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                       notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        func item(_ name: String, _ x: Int, _ width: Int, _ side: DividerSide) -> MenuBarItem {
            let frame = CGRect(x: x, y: 4, width: width, height: 24)
            return MenuBarItem(key: .app(name), appName: name, title: nil, frame: frame,
                               zone: geometry.zone(of: frame), side: side)
        }
        // Main with the near divider window at 1043…1059, before it acquires a grip.
        let disk = item("Disk Growth", 838, 48, .shelf)
        let claude = item("Claude", 884, 42, .shelf)
        let tailscale = item("Tailscale", 932, 24, .shelf)
        let password = item("1Password", 972, 34, .shelf)
        let teams = item("Teams", 1004, 38, .shelf)
        let ollama = item("Ollama", 1058, 34, .menuBar)
        let spotlight = item("Spotlight", 1091, 34, .menuBar)
        let docker = item("Docker", 1131, 47, .menuBar)
        let codex = item("Codex", 1184, 24, .menuBar)
        let catalog = ItemCatalog(items: [disk, claude, tailscale, password, teams, ollama, spotlight, docker, codex],
                                  geometry: geometry)
        let shelf = [codex, disk, claude, tailscale, docker, password, teams].map(\.key)
        let bar = [ollama.key, spotlight.key]
        let capabilities = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true,
                                              menuBarReserve: 54)
        let plan = Arranger.target(for: Bartop(name: "Main", menuBar: bar, shelf: shelf), catalog: catalog,
                                   capabilities: capabilities)
        #expect(plan.layout == Layout(menuBar: bar, shelf: shelf))
        let moves = Arranger.moves(from: catalog, to: plan)
        let overflow = [password, docker, tailscale, teams]
        #expect(plan.offScreenOverflow == Set(overflow.map(\.key)))
        #expect(moves == overflow.map { ItemMove($0.key, to: .offScreen, at: 0) }
                + [ItemMove(codex.key, to: .notchZone, at: 2)])

        // The drift check uses the same plan. In the recorded failed row the divider
        // ended at 984 and only 1Password and Teams remained outside the parking area.
        let parked = [item("Codex", 748, 24, .shelf), item("Disk Growth", 778, 48, .shelf),
                      item("Claude", 824, 42, .shelf), item("Tailscale", 872, 24, .shelf),
                      item("Docker", 902, 47, .shelf)]
        let stranded = [item("1Password", 990, 34, .menuBar), item("Teams", 1022, 38, .menuBar)]
        let failed = ItemCatalog(items: parked + stranded + [ollama, spotlight], geometry: geometry)
        #expect(Arranger.moves(from: failed, to: plan) == moves)
        let behindFar = overflow.enumerated().map { index, old in
            item(old.appName, -4400 + index * 60, Int(old.frame.width), .offScreen)
        }
        let covered = [item("Codex", 808, 24, .shelf), disk, claude]
        let settled = ItemCatalog(items: behindFar + covered + [ollama, spotlight], geometry: geometry)
        #expect(Arranger.moves(from: settled, to: plan).isEmpty)
    }

    @Test(arguments: [947, 960])
    func ollamaLeftOfTheNearDividerMustJoinBeforeSpotlight(x: Int) {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                       notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1500)
        func item(_ name: String, _ start: Int, _ end: Int, _ side: DividerSide) -> MenuBarItem {
            let frame = CGRect(x: start, y: 4, width: end - start, height: 24)
            return MenuBarItem(key: .app(name), appName: name, title: nil, frame: frame,
                               zone: geometry.zone(of: frame), side: side)
        }
        let codex = item("Codex", 917, 941, .shelf)
        let ollama = item("Ollama", x, x + 35, .shelf)
        let spotlight = item("Spotlight", 1091, 1125, .menuBar)
        let catalog = ItemCatalog(items: [codex, ollama, spotlight], geometry: geometry)
        let bartop = Bartop(name: "Main", menuBar: [ollama.key, spotlight.key], shelf: [codex.key])
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities:
                                    EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true))
        let moves = Arranger.moves(from: catalog, to: plan)
        #expect(moves == [ItemMove(ollama.key, to: .menuBar, at: 0)])
        #expect(moves.first?.right == spotlight.key)
    }

    @Test func overflowParksEveryNotchSlotTogetherIncludingWatchedItems() throws {
        let hidden = ItemKey.app("Hidden")
        let current = Parking(menuBar: [c, d], notchZone: [a, b], offScreen: [hidden])
        let bartop = Bartop(name: "Main", menuBar: [d], shelf: [b, a, c], hidden: [hidden])
        var catalog = current.catalog
        catalog.notchOverflow = NotchOverflow(gap: 63, keys: [a, b, c], menuBar: [d])
        let capabilities = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true)
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: capabilities, watched: [b])
        #expect(plan.layout == Layout(menuBar: [d], shelf: [b, a, c], hidden: [hidden]))
        #expect(plan.doesntFit.isEmpty)
        #expect(plan.offScreenOverflow == [a, b, c])
        let moves = Arranger.moves(from: catalog, to: plan)
        #expect(moves == [a, b, c].map { ItemMove($0, to: .offScreen, at: 0) })
        let settled = try replay(moves, from: current)
        #expect(Arranger.moves(from: settled.catalog, to: plan).isEmpty)

        let changed = Bartop(name: "Work", menuBar: [c, d], shelf: [a, b], hidden: [hidden])
        let retry = Arranger.target(for: changed, catalog: catalog, capabilities: capabilities)
        #expect(retry.offScreenOverflow.isEmpty)
    }

    @Test func adjacentSwapCostsOneDrag() throws {
        let current = Parking(menuBar: [a, b, c, d])
        let target = Parking(menuBar: [a, c, b, d])
        let moves = planMoves(from: current, to: target)
        #expect(moves.count == 1)
        #expect(try replay(moves, from: current) == target)
    }

    @Test func bothFixedItemsKeepTheirPhysicalOrder() {
        let control = ItemKey.system("com.apple.menuextra.controlcenter")
        let clock = ItemKey.system("com.apple.menuextra.clock")
        let current = Parking(menuBar: [a, control, clock])
        #expect(planMoves(from: current, to: current).isEmpty)
    }

    @Test func keepingFixedItemsCanRequireMovingALongerRunOfOtherItems() throws {
        let clock = ItemKey.system("com.apple.menuextra.clock")
        let current = Parking(menuBar: [clock, a, b, c])
        let target = Parking(menuBar: [a, b, c, clock])
        let moves = planMoves(from: current, to: target)
        #expect(Set(moves.map(\.key)) == [a, b, c])
        #expect(moves.count == 3)
        #expect(try replay(moves, from: current) == target)
    }

    @Test func perAppBatchMovesLinkedItemsConsecutivelyAndPreservesInterleavedOrder() throws {
        let a1 = ItemKey.app("a", index: 1), b1 = ItemKey.app("b", index: 1)
        let c1 = ItemKey.app("c", index: 1)
        let current = Parking(menuBar: [c, d, c1], notchZone: [b, a], offScreen: [a1, b1])
        let bartop = Bartop(name: "Main", menuBar: [a, b, a1, b1], shelf: [c, d], hidden: [c1])
        let catalog = current.catalog
        let capabilities = EngineCapabilities(granularity: .perApp, opensInPlace: false, canReorder: false)
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: capabilities)
        let moves = Arranger.moves(from: catalog, to: plan)
        #expect(moves.count == 7)
        for app in ["a", "b", "c"] {
            let indices = moves.indices.filter { moves[$0].key.bundleID == app }
            #expect(indices.count == 2)
            #expect(indices.last == indices.first.map { $0 + 1 })
        }
        #expect(try replay(moves, from: current) == Parking(menuBar: [a, b, a1, b1], offScreen: [c, d, c1]))
    }

    @Test func mixedPlacementsAndPermutationsReplayInTheMinimumNumberOfDrags() throws {
        var random = RepeatableRandom()
        let keys = (0..<9).map { ItemKey.app("item", index: $0) }
        func layout() -> Parking {
            let ordered = keys.shuffled(using: &random)
            let barEnd = Int.random(in: 0...ordered.count, using: &random)
            let shelfEnd = Int.random(in: barEnd...ordered.count, using: &random)
            return Parking(menuBar: Array(ordered[..<barEnd]), notchZone: Array(ordered[barEnd..<shelfEnd]),
                          offScreen: Set(ordered[shelfEnd...]))
        }
        for _ in 0..<512 {
            let current = layout(), target = layout()
            let moves = planMoves(from: current, to: target)
            let result = try replay(moves, from: current)
            #expect(result.menuBar == target.menuBar && result.offScreen == target.offScreen)
            #expect(Set(result.notchZone) == Set(target.notchZone))
            let kept = mostPossibleUnmoved(current.menuBar, target.menuBar)
                + Set(current.notchZone).intersection(target.notchZone).count
                + current.offScreen.intersection(target.offScreen).count
            #expect(moves.count == keys.count - kept)
        }
    }

    private func planMoves(from current: Parking, to target: Parking) -> [ItemMove] {
        let catalog = current.catalog
        let bartop = Bartop(name: "Main", menuBar: target.menuBar, shelf: target.notchZone,
                            hidden: Array(target.offScreen))
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities:
                                    EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true))
        return Arranger.moves(from: catalog, to: plan)
    }

    /// Independent oracle for small inputs: try every subset that could stay in place.
    private func mostPossibleUnmoved(_ current: [ItemKey], _ target: [ItemKey]) -> Int {
        var longest = 0
        for mask in 0..<(1 << current.count) where mask.nonzeroBitCount > longest {
            let subset = current.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil }
            if target.filter(Set(subset).contains) == subset { longest = subset.count }
        }
        return longest
    }

    private func replay(_ moves: [ItemMove], from initial: Parking) throws -> Parking {
        var layout = initial
        for move in moves {
            layout.menuBar.removeAll { $0 == move.key }
            layout.notchZone.removeAll { $0 == move.key }
            layout.offScreen.remove(move.key)
            switch move.region {
            case .menuBar:
                try #require((0...layout.menuBar.count).contains(move.index))
                layout.menuBar.insert(move.key, at: move.index)
            case .notchZone:
                try #require((0...layout.notchZone.count).contains(move.index))
                layout.notchZone.insert(move.key, at: move.index)
            case .offScreen:
                layout.offScreen.insert(move.key)
            }
        }
        return layout
    }
}

private struct RepeatableRandom: RandomNumberGenerator {
    var state: UInt64 = 6
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}


private struct Parking: Equatable {
    var menuBar: [ItemKey] = []
    var notchZone: [ItemKey] = []
    var offScreen: Set<ItemKey> = []

    var catalog: ItemCatalog {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 2000, height: 900),
                                       notch: 500...1000, menuBarHeight: 33, fixedItemsMinX: 2000)
        var items: [MenuBarItem] = []
        for (keys, start, zone) in [(menuBar, 1000, Zone.visible), (notchZone, 500, .notchZone),
                                    (Array(offScreen), -1000, .offScreen)] {
            for (index, key) in keys.enumerated() {
                items.append(MenuBarItem(key: key, appName: "Example", title: nil,
                                         frame: CGRect(x: start + index * 40, y: 4, width: 24, height: 24), zone: zone))
            }
        }
        // Deliberately deliver a different enumeration order from the AX frames.
        return ItemCatalog(items: items.reversed(), geometry: geometry)
    }
}

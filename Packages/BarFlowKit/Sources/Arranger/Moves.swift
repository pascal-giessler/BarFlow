import ItemEngine
import ItemIdentity

private struct PhysicalLayout: Equatable {
    var menuBar: [ItemKey] = []
    var notchZone: [ItemKey] = []
    var offScreen: Set<ItemKey> = []
}

extension Arranger {
    package struct MovePlan {
        /// Before a fit, only the moves that free capacity are safe to issue.
        package let moves: [ItemMove]
        package let needsNotchFit: Bool
        package var isEmpty: Bool { moves.isEmpty && !needsNotchFit }
    }

    /// Resolve insertion indices only once the notch is available.
    public static func moves(from catalog: ItemCatalog, to arrangement: Arrangement) -> [ItemMove] {
        plan(from: catalog, to: arrangement, notchReady: true).moves
    }

    package static func plan(from catalog: ItemCatalog, to arrangement: Arrangement,
                             notchReady: Bool = false) -> MovePlan {
        var current = PhysicalLayout()
        for item in catalog.items.sorted(by: { $0.frame.minX < $1.frame.minX })
        where item.isRunning && arrangement.physicalTargets[item.key] != nil {
            switch item.zone {
            case .visible:
                // The gap between the notch and the near divider can contain a drawn item.
                // It cannot stay in the Menu bar or anchor another join until it crosses.
                if item.side == nil || item.side == .menuBar || item.isLocked {
                    current.menuBar.append(item.key)
                }
            case .notchZone:
                // The broad zone also includes items visible left of the notch.
                if let notch = catalog.geometry?.notch, !item.frame.isEmpty,
                   item.frame.minX < notch.lowerBound - MenuBarGeometry.notchTolerance { continue }
                current.notchZone.append(item.key)
            case .offScreen: current.offScreen.insert(item.key)
            }
        }
        var bar: [(Int, ItemKey)] = []
        var parked: Set<ItemKey> = []
        var offScreen: Set<ItemKey> = []
        for (key, destination) in arrangement.physicalTargets {
            switch destination {
            case .menuBar(let index): bar.append((index, key))
            case .notchZone: parked.insert(key)
            case .offScreen: offScreen.insert(key)
            }
        }
        // Shelf order decides membership. Keep the system's order among items
        // already under the notch. The engine resolves the actual leftmost
        // landing window after each resize, independent of the insertion index.
        let staying = current.notchZone.filter(parked.contains)
        let joining = arrangement.layout.shelf.filter { parked.contains($0) && !staying.contains($0) }
        let target = PhysicalLayout(menuBar: bar.sorted { $0.0 < $1.0 }.map(\.1),
                                    notchZone: staying + joining, offScreen: offScreen)
        // A narrow AX button can hide a drifting far window. At the other
        // edge, an exposed resident needs a fit but keeps its insertion slot.
        let drifted: Bool
        if !staying.isEmpty, let notch = catalog.geometry?.notch {
            let left = notch.lowerBound - MenuBarGeometry.notchTolerance
            let right = notch.upperBound + MenuBarGeometry.notchTolerance
            drifted = (catalog.farDividerMaxX ?? left) < left || staying.contains { key in
                guard let frame = catalog[key]?.frame, !frame.isEmpty else { return false }
                return frame.maxX > right
            }
        } else {
            drifted = false
        }
        var pending = target.offScreen.subtracting(current.offScreen)
            .sorted { $0.description < $1.description }.map { ItemMove($0, to: .offScreen, at: 0) }
        if !notchReady, !joining.isEmpty || drifted {
            return MovePlan(moves: pending, needsNotchFit: true)
        }
        if current == target {
            if drifted, let key = staying.first { pending.append(ItemMove(key, to: .notchZone, at: 0)) }
            return MovePlan(moves: pending, needsNotchFit: false)
        }
        var settled = commonSubsequence(current.menuBar, target.menuBar)
        settled.formUnion(commonSubsequence(current.notchZone, target.notchZone))
        // Each join pushes the near divider toward the notch by the item's width.
        // Leaving first avoids a temporary overrun before the final fit (live run 19).
        for (placement, order) in [(ParkingRegion.notchZone, target.notchZone), (.menuBar, target.menuBar)] {
            for (index, key) in order.enumerated().reversed() where !settled.contains(key) {
                pending.append(ItemMove(key, to: placement, at: index))
            }
        }

        if arrangement.granularity == .perApp {
            var groups = Dictionary(grouping: pending, by: { $0.key.bundleID })
            pending = pending.flatMap { move -> [ItemMove] in
                guard let id = move.key.bundleID else { return [move] }
                return groups.removeValue(forKey: id) ?? []
            }
        }

        // Translate final indices to live insertion indices. Settled keys are already in
        // relative order, even when Linked items must move before an intervening app.
        func insert(_ move: ItemMove, into live: inout [ItemKey], order: [ItemKey]) -> ItemMove {
            let rightNeighbor = order.dropFirst(move.index + 1).first(where: settled.contains)
            let leftNeighbor = order.prefix(move.index).last(where: settled.contains)
            let index: Int
            if let rightNeighbor {
                index = live.firstIndex(of: rightNeighbor)!
            } else if move.region == .notchZone {
                // Menu bar joins waiting between the dividers are not anchors.
                index = leftNeighbor.map { live.firstIndex(of: $0)! + 1 } ?? 0
            } else {
                index = live.endIndex
            }
            live.insert(move.key, at: index)
            settled.insert(move.key)
            return ItemMove(move.key, to: move.region, at: index, left: leftNeighbor, right: rightNeighbor)
        }

        var live = current
        let moves = pending.map { move in
            live.menuBar.removeAll { $0 == move.key }
            live.notchZone.removeAll { $0 == move.key }
            switch move.region {
            case .menuBar: return insert(move, into: &live.menuBar, order: target.menuBar)
            case .notchZone: return insert(move, into: &live.notchZone, order: target.notchZone)
            case .offScreen: return move
            }
        }
        return MovePlan(moves: moves, needsNotchFit: false)
    }

    /// Unmoved items must form a common subsequence. Maximize its length subject to keeping
    /// every fixed item: one fixed match outweighs all possible movable matches combined.
    private static func commonSubsequence(_ current: [ItemKey], _ target: [ItemKey]) -> Set<ItemKey> {
        var scores = Array(repeating: Array(repeating: 0, count: target.count + 1), count: current.count + 1)
        for (i, key) in current.enumerated() {
            let weight = key.isLocked ? current.count + 1 : 1
            for (j, other) in target.enumerated() {
                scores[i + 1][j + 1] = key == other
                    ? scores[i][j] + weight
                    : max(scores[i][j + 1], scores[i + 1][j])
            }
        }

        var kept: Set<ItemKey> = []
        var i = current.count
        var j = target.count
        while i > 0 && j > 0 {
            if current[i - 1] == target[j - 1] {
                kept.insert(current[i - 1])
                i -= 1
                j -= 1
            } else if scores[i - 1][j] >= scores[i][j - 1] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return kept
    }
}

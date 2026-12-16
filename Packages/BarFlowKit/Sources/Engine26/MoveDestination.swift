import CoreGraphics
import ItemEngine
import ItemIdentity

/// Keep insertion neighbours stable across the drag. Other items can shift by their entire
/// width, including across the notch or screen edge while a batch is still in progress.
struct MoveDestination {
    let region: ParkingRegion
    let left: ItemKey?
    let right: ItemKey?

    /// Shortening the far divider can carry even the previous join behind it.
    /// Only the first item still between the two dividers can anchor the next join.
    func settled(in catalog: ItemCatalog, dividers: DividerFrames, excluding key: ItemKey) -> Self {
        guard region == .notchZone else { return self }
        let first = catalog.items.first { $0.key != key && NotchEdge.betweenDividers($0.frame, dividers) }
        return Self(region: region, left: nil, right: first?.key)
    }

    func point(frames: [ItemKey: CGRect], dividers: DividerFrames, screen: CGRect? = nil) -> CGPoint? {
        if region == .notchZone {
            // Join at the zone's left end: added width shifts only what is left of it, so the
            // item at the notch edge stays put (live run 21 pushed Codex across the edge).
            if let right, let frame = frames[right], frame.midX >= dividers.farWindow.maxX,
               frame.midX < dividers.nearWindow.minX { return edge(of: frame, left: true) }
            return edge(of: dividers.farWindow, left: false)
        }
        if let right { return frames[right].map { edge(of: $0, left: true) } }
        if region == .offScreen {
            if dividers.farWindow.width >= FarDivider.length {
                guard let screen, dividers.windows.count == 2 else { return nil }
                return FarDivider.drop(in: dividers.farWindow, on: screen)
            }
            // Legacy grip. The outer padding still belongs to the divider.
            return CGPoint(x: dividers.farWindow.minX - 2, y: dividers.farWindow.midY)
        }
        if let left {
            guard let frame = frames[left] else { return nil }
            if frame.midX >= dividers.nearWindow.maxX { return edge(of: frame, left: false) }
            // The previous Menu bar item may itself still be waiting to cross.
        }
        return edge(of: dividers.nearWindow, left: false)
    }

    private func edge(of rect: CGRect, left: Bool) -> CGPoint {
        // Clear of the boundary shared with the neighbour, still in the outer quarter of the window.
        let inset = min(6, rect.width / 4)
        return CGPoint(x: left ? rect.minX + inset : rect.maxX - inset, y: rect.midY)
    }

    func contains(_ frame: CGRect, frames: [ItemKey: CGRect], dividers: DividerFrames, notchEdge: CGFloat?) -> Bool {
        if region == .notchZone {
            return NotchEdge.isParked(frame, dividers: dividers, notchEdge: notchEdge)
        }
        let x = frame.midX
        if let left, !(frames[left].map { $0.midX < x } ?? false) { return false }
        if let right, !(frames[right].map { x < $0.midX } ?? false) { return false }
        return region == .menuBar ? NotchEdge.isRightOfDivider(frame, dividers) : x < dividers.farWindow.minX
    }
}

struct MoveOrder {
    var menuBar: [ItemKey]
    var notchZone: [ItemKey]

    init(_ catalog: ItemCatalog) {
        let ordered = catalog.items.sorted { $0.frame.minX < $1.frame.minX }
        menuBar = ordered.filter { $0.zone == .visible }.map(\.key)
        notchZone = ordered.filter { $0.zone == .notchZone }.map(\.key)
    }

    /// A drop can carry an unmoved neighbour across the divider after planning. Restore
    /// the rightmost one first so each subsequent drop has a settled right neighbour.
    func menuBarCorrections(in catalog: ItemCatalog, dividers: DividerFrames) -> [ItemMove] {
        menuBar.indices.reversed().compactMap { index in
            let key = menuBar[index]
            guard let item = catalog[key], !NotchEdge.isRightOfDivider(item.frame, dividers) else { return nil }
            return ItemMove(key, to: .menuBar, at: index)
        }
    }

    mutating func insert(_ move: ItemMove) throws(ItemEngineError) -> MoveDestination {
        guard !move.key.isLocked else { throw .unsupported("A fixed Menu bar item cannot move.") }
        let parked = notchZone
        menuBar.removeAll { $0 == move.key }
        notchZone.removeAll { $0 == move.key }
        func insert(in keys: inout [ItemKey]) throws(ItemEngineError) -> MoveDestination {
            // Named neighbours survive the dividers' realignment; the index may not (live run 20).
            let right = move.right.flatMap { keys.firstIndex(of: $0) }
            let left = move.left.flatMap { keys.firstIndex(of: $0) }
            if right != nil || left != nil {
                let index = right ?? (left! + 1)
                let destination = MoveDestination(region: move.region, left: left.map { keys[$0] },
                                                  right: right.map { keys[$0] })
                keys.insert(move.key, at: index)
                return destination
            }
            guard (0...keys.count).contains(move.index) else { throw .paused(reason: "Invalid insertion index for \(move).") }
            let destination = MoveDestination(region: move.region, left: move.index > 0 ? keys[move.index - 1] : nil,
                                              right: move.index < keys.count ? keys[move.index] : nil)
            keys.insert(move.key, at: move.index)
            return destination
        }
        switch move.region {
        case .notchZone:
            // Order inside the zone is hidden; joins go to its left end (see `point`). An item
            // already parked keeps its place, or the plan aims later joins at it (live run 22).
            let wasParked = parked.contains(move.key)
            let destination = MoveDestination(region: .notchZone, left: nil, right: notchZone.first)
            if wasParked { notchZone = parked } else { notchZone.insert(move.key, at: 0) }
            return destination
        case .menuBar:
            if let fixed = menuBar.firstIndex(where: \.isLocked), move.index > fixed {
                throw .unsupported("Menu bar items must precede Control Centre and Clock.")
            }
            return try insert(in: &menuBar)
        case .offScreen: return MoveDestination(region: .offScreen, left: nil, right: nil)
        }
    }
}

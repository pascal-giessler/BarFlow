import BartopStore
import CoreGraphics
import ItemEngine
import ItemIdentity

/// Ordered left to right in the Menu bar and on the Shelf. Each present key occurs once.
public struct Layout: Equatable, Sendable {
    public var menuBar: [ItemKey]
    public var shelf: [ItemKey]
    public var hidden: Set<ItemKey>

    public init(menuBar: [ItemKey] = [], shelf: [ItemKey] = [], hidden: Set<ItemKey> = []) {
        self.menuBar = menuBar
        self.shelf = shelf
        self.hidden = hidden
    }
}

public enum PhysicalTarget: Equatable, Sendable {
    case menuBar(Int)
    /// Parking priority: zero keeps its notch-zone slot longest (watched items first). Left to
    /// right, the notch zone follows the Shelf's order.
    case notchZone(Int)
    case offScreen
}

public struct Arrangement: Equatable, Sendable {
    public let layout: Layout
    /// Shelf items that would be in the Menu bar if there were enough room.
    public let doesntFit: Set<ItemKey>
    public let physicalTargets: [ItemKey: PhysicalTarget]
    /// Shelf items parked off-screen for lack of room. Hidden items never count.
    public var offScreenOverflow: Set<ItemKey> {
        Set(layout.shelf.filter { physicalTargets[$0] == .offScreen })
    }
    package var notchKeys: Set<ItemKey> {
        Set(layout.shelf).subtracting(offScreenOverflow)
    }

    let granularity: EngineCapabilities.Granularity
}

public enum Arranger {
    /// Plans from the catalog's AX frames in points. Without geometry, honors Menu bar intent
    /// and assumes no notch-zone capacity until the display has been measured.
    public static func target(
        for bartop: Bartop, catalog: ItemCatalog, capabilities: EngineCapabilities,
        spacing: SpacingPreset = .default, watched: Set<ItemKey> = []
    ) -> Arrangement {
        let items = catalog.items.filter(\.isRunning)
        let widths = Dictionary(items.map { item in
            (item.key, max(0, item.frame.width - 2) + CGFloat(spacing.spacing))
        }, uniquingKeysWith: { first, _ in first })

        // Consume each key once, even if an older settings file lists it in two places.
        var unassigned = Set(widths.keys)
        let locked = items.sorted { $0.frame.minX < $1.frame.minX }.map(\.key).filter { $0.isLocked && unassigned.remove($0) != nil }
        let menuBar = bartop.menuBar.filter { unassigned.remove($0) != nil }
        let savedShelf = bartop.shelf.filter { unassigned.remove($0) != nil }
        let hidden = bartop.hidden.filter { unassigned.remove($0) != nil }
        let shelf = savedShelf + items.map(\.key).filter { unassigned.remove($0) != nil }

        // Promoted Linked items precede the explicit Menu bar order. Newcomers inherit their
        // app's preference but have no vote in it.
        var candidates = menuBar
        if capabilities.granularity == .perApp {
            let onBar = linkedMenuBarApps(menuBar: menuBar, offBar: savedShelf + hidden)
            func wantsMenuBar(_ key: ItemKey) -> Bool { key.bundleID.map(onBar.contains) ?? false }
            candidates = (shelf + hidden).filter(wantsMenuBar)
                + menuBar.filter { $0.bundleID == nil || wantsMenuBar($0) }
        }

        let available = catalog.geometry.map { max(0, $0.widthRightOfNotch - capabilities.menuBarReserve) }
        let visible = fittingItems(candidates, widths: widths, available: available,
                                   granularity: capabilities.granularity)
        let hiddenKeys = Set(hidden)
        // When an app stays off the bar, preserve its per-item Hidden choices.
        let overflow = candidates.filter { !visible.contains($0) && !hiddenKeys.contains($0) }
        let doesntFit = Set(overflow)
        let elsewhere = visible.union(doesntFit)
        let layout = Layout(menuBar: candidates.filter(visible.contains) + locked,
                            shelf: overflow + (menuBar + shelf).filter { !elsewhere.contains($0) },
                            hidden: hiddenKeys.subtracting(visible))

        var notchWidth: CGFloat = 0
        if capabilities.opensInPlace, let notch = catalog.geometry?.notch {
            notchWidth = notch.upperBound - notch.lowerBound
        }
        // AX bounds vary by app. The hosting window already includes the actual spacing.
        var parkingWidths = widths
        for item in items {
            if let measured = item.windowWidth { parkingWidths[item.key] = measured }
        }
        var physicalTargets = parking(for: layout, watched: watched, widths: parkingWidths, available: notchWidth)
        // The row packs from the right. Leaving even one item between the dividers
        // puts it back in the same gap. Keep this decision on subsequent drift checks.
        if let overflow = catalog.notchOverflow, overflow.menuBar == layout.menuBar,
           overflow.keys == Set(layout.shelf) ||
           overflow.keys == Set(layout.shelf.filter { physicalTargets[$0] != .offScreen }) {
            // A preflight failure covers the entire Shelf, even if a window
            // match changes the capacity estimate after parking. Older fits
            // record just the prefix that reached the final check.
            for key in layout.shelf { physicalTargets[key] = .offScreen }
        }
        return Arrangement(layout: layout, doesntFit: doesntFit, physicalTargets: physicalTargets,
                           granularity: capabilities.granularity)
    }

    /// The lowest-index present item of an app explicitly saved in the Bartop decides whether
    /// that app wants the Menu bar. System items have individual identities.
    private static func linkedMenuBarApps(menuBar: [ItemKey], offBar: [ItemKey]) -> Set<String> {
        var votes: [String: (index: Int, onBar: Bool)] = [:]
        for (keys, onBar) in [(menuBar, true), (offBar, false)] {
            for key in keys {
                guard case let .app(bundleID, index) = key.kind else { continue }
                if let first = votes[bundleID], first.index <= index { continue }
                votes[bundleID] = (index, onBar)
            }
        }
        return Set(votes.compactMap { $0.value.onBar ? $0.key : nil })
    }

    private static func fittingItems(
        _ candidates: [ItemKey], widths: [ItemKey: CGFloat], available: CGFloat?,
        granularity: EngineCapabilities.Granularity
    ) -> Set<ItemKey> {
        guard var remaining = available else { return Set(candidates) }
        // A linked app takes its turn at its rightmost member. Its index-zero key
        // identifies the reservation even when that particular item is absent.
        func reservation(for key: ItemKey) -> ItemKey {
            if granularity == .perApp, let id = key.bundleID { return .app(id) }
            return key
        }
        var totals: [ItemKey: CGFloat] = [:]
        for key in candidates { totals[reservation(for: key), default: 0] += widths[key]! }

        var accepted: Set<ItemKey> = []
        for key in candidates.reversed() {
            let group = reservation(for: key)
            if accepted.contains(group) { continue }
            let width = totals[group]!
            guard width <= remaining else { break }
            remaining -= width
            accepted.insert(group)
        }
        return Set(candidates.filter { accepted.contains(reservation(for: $0)) })
    }

    private static func parking(
        for layout: Layout, watched: Set<ItemKey>, widths: [ItemKey: CGFloat], available: CGFloat
    ) -> [ItemKey: PhysicalTarget] {
        var targets: [ItemKey: PhysicalTarget] = [:]
        for (index, key) in layout.menuBar.enumerated() { targets[key] = .menuBar(index) }
        for key in layout.hidden { targets[key] = .offScreen }
        let priority = layout.shelf.filter(watched.contains) + layout.shelf.filter { !watched.contains($0) }
        var remaining = available
        for (index, key) in priority.enumerated() {
            let width = widths[key]!
            if width <= remaining {
                targets[key] = .notchZone(index)
                remaining -= width
            } else {
                // Capacity is a prefix of parking order, including for differently sized items.
                remaining = 0
                targets[key] = .offScreen
            }
        }
        return targets
    }
}

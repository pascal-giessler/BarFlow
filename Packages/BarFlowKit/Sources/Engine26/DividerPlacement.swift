import CoreGraphics
import ItemEngine
import ItemIdentity
import OSLog

let engineLog = Logger(subsystem: "io.extrain.BarFlow", category: "Engine26")

/// On first install AppKit inserts both dividers left of the existing items. Autosaved
/// positions can also become stale across display changes. Put the boundaries around the
/// observed groups before using a neighbour as a drop target. Item order stays intact.
extension Engine26 {
    func alignDividers(batch: UInt64? = nil, plannedMoves: Set<ItemKey> = []) async throws(ItemEngineError) {
        for boundary in [DividerBoundary.near, .far] {
            var attempts = 0
            while true {
                let input = try await dragInput(batch: batch)
                let catalog = currentCatalog()
                guard let geometry = catalog.geometry else { return }
                guard let edges = await dividers.frames(fitting: geometry) else {
                    throw .paused(reason: "The Menu bar dividers are unavailable.")
                }
                let divider = boundary == .near ? edges.near : edges.far
                // A divider can only separate a prefix of the physical row. A drop can
                // carry neighbours across the notch, changing the next attempt's boundary.
                let items = catalog.items.sorted { $0.frame.minX < $1.frame.minX }
                let split = items.firstIndex { item in
                    // A drawn item between the dividers can be joining either group.
                    // Leave it for its own move instead of dragging the divider across it.
                    if boundary == .near, plannedMoves.contains(item.key),
                       NotchEdge.betweenDividers(item.frame, edges) { return false }
                    return !boundary.isLeft(item.zone)
                } ?? items.endIndex
                let left = items[..<split], right = items[split...]
                let strays = left.filter { $0.frame.midX >= divider.minX }.map { "L:\($0.key) \(Int($0.frame.midX))" }
                    + right.filter { $0.frame.midX < divider.maxX }.map { "R:\($0.key) \(Int($0.frame.midX))" }
                let inOrder = strays.isEmpty
                engineLog.notice("align \(String(describing: boundary), privacy: .public) attempt \(attempts) far \(String(describing: edges.far), privacy: .public) near \(String(describing: edges.near), privacy: .public) inOrder \(inOrder) strays \(strays, privacy: .public)")
                if inOrder && (boundary == .near || edges.far.maxX <= edges.near.minX) { break }
                guard attempts < 2 else { throw .paused(reason: "Could not position the \(boundary) Menu bar divider.") }

                // Both dividers must remain on the left of the visible row. With no
                // notch-zone items, the far divider belongs immediately before the near one.
                let insertAfter = boundary == .near && right.isEmpty
                let anchor: ItemKey? = switch boundary {
                case .near: (right.first ?? left.last)?.key
                case .far: right.first?.zone == .notchZone ? right.first?.key : nil
                }
                var grip = edges
                if boundary == .near, edges.measuredLength < MacMenuBarDividers.gripLength {
                    guard let measured = await settleNear(.grip, geometry: geometry) else {
                        throw .paused(reason: "Could not measure the Menu bar dividers.")
                    }
                    guard measured.measuredLength >= MacMenuBarDividers.gripLength else {
                        throw .paused(reason: "Could not obtain a grip on the near Menu bar divider.")
                    }
                    if measured.resized { continue } // The new width can move the anchor.
                    grip = measured
                }
                guard system.hasAccessibility() else { throw .needsAccessibility }
                if boundary == .near, let notch = geometry.notch,
                   let stray = NotchEdge.stray(left: Array(left), right: Array(right), divider: grip.near, notch: notch) {
                    guard let measured = await readFrames([stray.key])[stray.key] else { throw .itemNotFound(stray.key) }
                    let fresh = await system.input()
                    guard fresh.agrees(with: grip),
                          let from = fresh.pressFrame(for: measured, since: input, excluding: Set(grip.windows.map(\.id))),
                          !fresh.isMenuBarHidden(in: geometry, childFrames: [from]) else {
                        throw .paused(reason: "Could not locate the Menu bar item before moving it.")
                    }
                    let point = CGPoint(x: grip.near.minX + min(6, grip.near.width / 4), y: grip.near.midY)
                    attempts += 1
                    engineLog.notice("align near: moving \(stray.key, privacy: .public) at \(String(describing: from), privacy: .public) left of the divider \(String(describing: grip.near), privacy: .public)")
                    try await drag.perform(from: CGPoint(x: from.midX, y: from.midY), to: point, input: fresh, dividers: grip)
                    continue
                }
                let measured: CGRect?
                if let anchor {
                    guard let frame = await readFrames([anchor])[anchor] else { throw .itemNotFound(anchor) }
                    measured = frame
                } else { measured = nil }
                let fresh = await system.input()
                attempts += 1
                guard fresh.agrees(with: grip) else { continue }
                let target: CGRect
                if let measured {
                    target = fresh.pressFrame(for: measured, since: input, excluding: Set(grip.windows.map(\.id))) ?? measured
                } else { target = grip.near }
                let inset = min(6, target.width / 4)
                let point = CGPoint(x: insertAfter ? target.maxX - inset : target.minX + inset, y: target.midY)
                let source = boundary == .near ? grip.near : grip.far
                if !fresh.isMenuBarHidden(in: geometry, childFrames: [target]) {
                    engineLog.notice("align \(String(describing: boundary), privacy: .public) drag \(String(describing: source), privacy: .public) -> \(String(describing: point), privacy: .public) anchor \(anchor?.description ?? "none", privacy: .public) windows \(String(describing: grip.windows.map { ($0.id, $0.frame) }), privacy: .public)")
                    // The far divider extends off-screen. Press its visible end,
                    // because an off-screen press can only be posted to the host, which moves nothing.
                    let press = CGPoint(x: boundary == .far ? source.maxX - min(12, source.width / 2) : source.midX, y: source.midY)
                    try await drag.perform(from: press, to: point, input: fresh, dividers: grip)
                }
            }
        }
    }
}

extension Engine26 {
    /// Changes the near divider's length and waits until AppKit has applied it and two reads
    /// agree. Measured right away, a new length still showed the old width and a press missed.
    func settleNear(_ request: NearDividerLength, geometry: MenuBarGeometry) async -> DividerFrames? {
        guard var frames = await dividers.frames(fitting: geometry, near: request) else { return nil }
        guard frames.resized else { return frames }
        let deadline = ContinuousClock.now + .milliseconds(800)
        var previous: CGRect?
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(60))
            guard let next = await dividers.frames(fitting: geometry) else { break }
            frames = next
            let applied = next.nearLength.map { abs(next.near.width - $0) <= 1 } ?? true
            if applied, previous == next.near { break }
            previous = next.near
        }
        // The follow-up measurements keep the requested length. Report the resize
        // made by the original request alongside the latest measured frames.
        frames.resized = true
        return frames
    }

    /// Match the fresh AX read and both divider measurements to the resting row.
    /// A drop can finish between the window sample and the catalog publication.
    private func settledFitRow(geometry: MenuBarGeometry, keys: Set<ItemKey>, resizingTo length: CGFloat? = nil)
        async throws(ItemEngineError) -> FitRow {
        if let length, await dividers.frames(fitting: geometry, near: .exactly(length)) == nil {
            throw .paused(reason: "Could not resize the near Menu bar divider.")
        }
        let deadline = ContinuousClock.now + .milliseconds(1200)
        repeat {
            let resting = await settledInput(deadline: deadline)
            // At its deadline settledInput returns the last sample even during motion.
            guard ContinuousClock.now < deadline else { break }
            await synchronize(afterBatch: true)
            let catalog = currentCatalog()
            guard catalog.hasAccessibility else { throw .needsAccessibility }
            guard !Task.isCancelled, !catalog.menuBarHidden, catalog.geometry == geometry,
                  Set(catalog.items.map(\.key)) == keys else {
                throw .paused(reason: "The Menu bar changed while fitting the near divider.")
            }
            guard hasFreshPositions(for: resting), let edges = await dividers.frames(fitting: geometry) else { continue }
            if let windows = resting.dividerWindows,
               windows.near != edges.nearWindow || windows.far != edges.farWindow { continue }
            guard resting.hiddenItemsAreOffScreen(in: catalog) else {
                throw .paused(reason: "An item behind the far divider is still on screen.")
            }
            if let length = edges.nearLength, abs(edges.near.width - length) > 1 { continue }
            return FitRow(catalog: catalog, dividers: edges, input: resting)
        } while ContinuousClock.now < deadline
        throw .paused(reason: "Could not measure a settled Menu bar for the near divider fit.")
    }

    /// Free capacity before attempting a fit. The normal end-of-batch fit
    /// would treat exposed Shelf items as Menu bar items and move them away.
    /// Hold the operating turn through verification and any rollback.
    package func prepareNotch(overflow moves: [ItemMove], shelf: Set<ItemKey>, menuBar: [ItemKey],
                              in catalog: ItemCatalog) async throws(ItemEngineError) -> ItemCatalog {
        guard let geometry = catalog.geometry, let notch = geometry.notch else { return catalog }
        await acquireTurn()
        defer { releaseTurn() }
        await synchronize()
        try await waitUntilVisible(beforeMoving: true)
        guard currentCatalog().geometry == geometry else {
            throw .paused(reason: "The display changed before fitting the near divider.")
        }
        let planned = shelf.union(menuBar).union(moves.map(\.key))
        try await alignDividers(plannedMoves: planned)
        for move in moves where currentCatalog()[move.key]?.zone != .offScreen {
            do {
                try await relocate(move, to: MoveDestination(region: .offScreen, left: nil, right: nil))
                temporaryParking[move.key] = nil
            } catch {
                await synchronize(afterBatch: true)
                throw .moveFailed(move, cause: error)
            }
        }

        let keys = Set(catalog.items.map(\.key))
        let row = try await settledFitRow(geometry: geometry, keys: keys)
        let gap = row.dividers.nearWindow.minX - notch.upperBound
        guard gap > NotchEdge.tolerance else { return row.catalog }
        let failure = NotchOverflow(gap: gap, keys: shelf, menuBar: menuBar)
        if let remembered = row.catalog.notchOverflow, remembered.keys == shelf, remembered.menuBar == menuBar {
            return row.catalog
        }

        // Only the residents can be checked before joining. The final fit
        // still checks the entire group and the corrected Menu bar order.
        let residents = shelf.filter { key in
            guard let item = row.catalog[key] else { return false }
            return NotchEdge.betweenDividers(item.frame, row.dividers)
        }
        let length = row.dividers.measuredLength + gap.rounded(.up)
        try await resizeAndVerify(row, geometry: geometry, keys: keys, length: length, failure: failure) { trial in
            NotchEdge.covers(residents, in: trial.catalog, dividers: trial.dividers, right: notch.upperBound)
        }
        return currentCatalog()
    }

    /// The far divider may have been shortened for a drag. Use the restored
    /// geometry for persistence, even if the item has slid off screen again.
    package func rememberOpenGap(shelf: Set<ItemKey>, menuBar: [ItemKey],
                                 in catalog: ItemCatalog) -> ItemCatalog {
        let row = currentCatalog()
        guard let input = previousInput, let notch = catalog.geometry?.notch, row.geometry == catalog.geometry,
              row.items == catalog.items, row.hasAccessibility, !row.menuBarHidden else { return row }
        let gap = max(0, (input.dividerWindows?.near.minX ?? notch.upperBound) - notch.upperBound)
        let overflow = NotchOverflow(gap: gap, keys: shelf, menuBar: menuBar)
        remember(FailedNotchFit(overflow: overflow, catalog: row, input: input))
        return currentCatalog()
    }

    /// Correct displaced Menu bar items once before measuring the gap.
    func fitNearDivider(order: MoveOrder, batch: UInt64) async throws(ItemEngineError) {
        let initial = currentCatalog()
        guard let geometry = initial.geometry, let notch = geometry.notch else { return }
        let keys = Set(initial.items.map(\.key))
        let fit = NearDividerFit(order: order, notchEdge: notch.upperBound)
        var row = try await settledFitRow(geometry: geometry, keys: keys)
        let corrections = order.menuBarCorrections(in: row.catalog, dividers: row.dividers)
        if !corrections.isEmpty {
            var planned = order
            for move in corrections {
                let destination = try planned.insert(move)
                try await relocate(move, to: destination, batch: batch)
                temporaryParking[move.key] = nil
            }
            row = try await settledFitRow(geometry: geometry, keys: keys)
            if let move = order.menuBarCorrections(in: row.catalog, dividers: row.dividers).first {
                throw .unsupported("Menu bar item \(move.key) did not stay right of the near divider.")
            }
        }
        guard !fit.shelf.isEmpty else { return }
        let previous = row.dividers.measuredLength
        if fit.isSatisfied(in: row.catalog, dividers: row.dividers) {
            engineLog.notice("notch gap closed at length \(previous)")
            return
        }
        let offset = row.dividers.nearWindow.minX - notch.upperBound
        let gap = max(0, offset)
        let overflow = NotchOverflow(gap: gap, keys: fit.shelf, menuBar: order.menuBar)
        if row.catalog.notchOverflow == overflow { return }

        // A previous fit can now extend too far under the notch. Shorten it
        // once to recover that space. Growing into a blank gap would only
        // push an exposed left edge farther out.
        let exposedRight = fit.shelf.contains {
            guard let item = row.catalog[$0] else { return false }
            return item.frame.maxX > notch.upperBound + NotchEdge.tolerance
        }
        let length = max(0, previous + offset.rounded(.up))
        if (exposedRight && gap > NotchEdge.tolerance) || length < previous - NotchEdge.tolerance {
            try await resizeAndVerify(row, geometry: geometry, keys: keys, length: length, failure: overflow) { trial in
                fit.isSatisfied(in: trial.catalog, dividers: trial.dividers)
            }
        } else {
            remember(FailedNotchFit(overflow: overflow, catalog: row.catalog, input: row.input))
        }
    }

    private func resizeAndVerify(_ row: FitRow, geometry: MenuBarGeometry, keys: Set<ItemKey>, length: CGFloat,
                                 failure: NotchOverflow, verify: (FitRow) -> Bool) async throws(ItemEngineError) {
        guard let notch = geometry.notch else { return }
        let previous = row.dividers.measuredLength
        let trial = try? await settledFitRow(geometry: geometry, keys: keys, resizingTo: length)
        if let trial, trial.dividers.measuredLength == length, trial.sameOrder(as: row),
           trial.dividers.nearWindow.minX <= notch.upperBound + NotchEdge.tolerance, verify(trial) {
            engineLog.notice("notch gap closed at length \(length)")
            return
        }

        // Even a cancelled apply or an inconclusive read must undo the write.
        // Keep the operating turn until the independent cleanup has settled.
        let restored = await Task {
            try? await self.settledFitRow(geometry: geometry, keys: keys, resizingTo: previous)
        }.value
        guard let restored, restored.dividers.measuredLength == previous, restored.sameOrder(as: row) else {
            throw .paused(reason: "Could not verify the original Menu bar order after restoring the near divider.")
        }
        guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
        remember(FailedNotchFit(overflow: failure, catalog: restored.catalog, input: restored.input))
    }
}

/// Check both the keys and the real windows. A neighbour can cross the
/// divider without changing the order of the named items relative to each other.
private struct FitRow {
    let catalog: ItemCatalog
    let dividers: DividerFrames
    let input: CatalogInput

    private var windowOrder: [CGWindowID] {
        let near = dividers.nearWindow
        let neighbours = input.windows.filter {
            $0.layer == 25 && $0.frame.minY == near.minY && $0.frame.height == near.height
                && $0.frame.width > 0 && $0.frame.minX >= dividers.farWindow.maxX
                && $0.frame.minX < (catalog.geometry?.screenFrame.maxX ?? .greatestFiniteMagnitude)
        }
        return (neighbours + dividers.windows).sorted { $0.frame.minX < $1.frame.minX }.map(\.id)
    }

    func sameOrder(as other: FitRow) -> Bool {
        windowOrder == other.windowOrder && catalog.items.elementsEqual(other.catalog.items) { lhs, rhs in
            lhs.key == rhs.key && side(of: lhs) == other.side(of: rhs)
        }
    }

    private func side(of item: MenuBarItem) -> DividerSide {
        if item.frame.midX < dividers.farWindow.midX { return .offScreen }
        return item.frame.midX < dividers.nearWindow.midX ? .shelf : .menuBar
    }
}

/// Moving overflow behind the far divider removes a subsequence from the
/// measured row. Its off-screen order is immaterial. A new neighbour, width,
/// divider position or display allows a new trial.
struct FailedNotchFit: Codable, Sendable {
    let overflow: NotchOverflow
    private let geometry: MenuBarGeometry?
    private let near: CGRect?
    private let order: [ItemKey]
    private let widths: [ItemKey: CGFloat]

    init(overflow: NotchOverflow, catalog: ItemCatalog, input: CatalogInput) {
        self.overflow = overflow
        geometry = catalog.geometry
        near = input.dividerWindows?.near
        let row = catalog.items.filter { $0.zone != .offScreen || overflow.keys.contains($0.key) }
        order = row.map(\.key)
        widths = Dictionary(uniqueKeysWithValues: row.map { ($0.key, $0.frame.width) })
    }

    func matches(_ catalog: ItemCatalog, input: CatalogInput) -> Bool {
        guard catalog.geometry == geometry else { return false }
        // On launch the first catalog precedes the divider match. The near divider
        // also starts at zero length. Its right edge is fixed by the Menu bar row.
        if let observed = input.dividerWindows?.near, observed.maxX != near?.maxX { return false }
        let row = catalog.items.filter { $0.zone != .offScreen || overflow.keys.contains($0.key) }
        guard row.count == order.count, row.allSatisfy({ widths[$0.key] == $0.frame.width }) else { return false }
        // Until the far divider exists again, previously parked items can be back
        // on screen in any order. Keep checking the order of the Menu bar itself.
        let unordered = input.dividerWindows == nil ? overflow.keys : Set(row.filter { $0.zone == .offScreen }.map(\.key))
        return row.map(\.key).filter { !unordered.contains($0) } == order.filter { !unordered.contains($0) }
    }
}

/// The notch's right edge, where macOS lays items out by its own rules.
enum NotchEdge {
    // AX bounds can overlap a neighbour by 2 pt.
    static let tolerance = MenuBarGeometry.notchTolerance

    static func isRightOfDivider(_ frame: CGRect, _ dividers: DividerFrames) -> Bool {
        frame.midX >= dividers.nearWindow.maxX && frame.minX >= dividers.near.maxX - tolerance
    }

    static func betweenDividers(_ frame: CGRect, _ dividers: DividerFrames) -> Bool {
        dividers.far.maxX <= frame.midX && frame.midX < dividers.near.minX
            && frame.minX >= dividers.far.maxX - tolerance && frame.maxX <= dividers.near.minX + tolerance
    }

    static func isParked(_ frame: CGRect, dividers: DividerFrames?, notchEdge: CGFloat?) -> Bool {
        if let dividers, !betweenDividers(frame, dividers) { return false }
        guard let notchEdge else { return true }
        return frame.minX < notchEdge && frame.maxX <= notchEdge + tolerance
    }

    static func covers(_ shelf: Set<ItemKey>, in catalog: ItemCatalog, dividers: DividerFrames, right: CGFloat) -> Bool {
        let left = (catalog.geometry?.notch?.lowerBound ?? -.infinity) - tolerance
        guard shelf.isEmpty || dividers.farWindow.maxX >= left else { return false }
        for key in shelf {
            guard let item = catalog[key], item.zone != .offScreen, item.frame.minX >= left,
                  isParked(item.frame, dividers: dividers, notchEdge: right) else { return false }
        }
        return true
    }

    /// The single notch-zone item that straddles the notch's right edge on the visible side of
    /// the near divider, while the divider sits under the notch. Measured on 26.6.2: dragging the
    /// divider right across such an item overshot past the next item and the drag back didn't
    /// take; dragging the item left of the divider is a verified visible-to-notch move.
    static func stray(left: [MenuBarItem], right: [MenuBarItem], divider: CGRect,
                      notch: ClosedRange<CGFloat>) -> MenuBarItem? {
        let strays = left.filter { $0.frame.midX >= divider.minX }
        guard strays.count == 1, let stray = strays.first, right.allSatisfy({ $0.frame.midX >= divider.maxX }),
              divider.minX >= notch.lowerBound, stray.frame.minX < notch.upperBound,
              stray.frame.maxX > notch.upperBound else { return nil }
        return stray
    }
}

/// The expected groups come from the move plan, before a resize can exchange neighbours.
struct NearDividerFit {
    let menuBar: Set<ItemKey>
    let shelf: Set<ItemKey>
    let notchEdge: CGFloat

    init(order: MoveOrder, notchEdge: CGFloat) {
        menuBar = Set(order.menuBar)
        shelf = Set(order.notchZone)
        self.notchEdge = notchEdge
    }

    func isSatisfied(in catalog: ItemCatalog, dividers: DividerFrames) -> Bool {
        guard NotchEdge.covers(shelf, in: catalog, dividers: dividers, right: notchEdge) else { return false }
        let visible = catalog.items.filter { $0.zone == .visible && NotchEdge.isRightOfDivider($0.frame, dividers) }
        return Set(visible.map(\.key)) == menuBar
    }
}

private enum DividerBoundary {
    case near, far

    func isLeft(_ zone: Zone) -> Bool {
        self == .near ? zone != .visible : zone == .offScreen
    }
}

import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import OSLog

extension ItemEngineError {
    // Keep the observation across restoration of a shortened far divider.
    package static let openNotchGap = Self.paused(reason: "A Shelf item landed right of the notch.")
}

/// A far divider a batch keeps short, and the items that must be parked behind it once it regrows.
struct HeldFar: Sendable {
    let length: CGFloat
    var hidden: [ItemKey]
}

extension Engine26 {
    /// Moves out of the stack behind the far divider, judged by fresh frames like `relocate`.
    func keysLeavingTheStack(_ moves: [ItemMove]) async -> [ItemKey] {
        guard let geometry = currentCatalog().geometry else { return [] }
        let candidates = moves.filter { $0.region != .offScreen }.map(\.key)
        guard candidates.count > 1 else { return [] }
        let frames = await readFrames(candidates)
        return candidates.filter { frames[$0].map { $0.maxX <= geometry.screenFrame.minX } ?? false }
    }

    /// Shorten the far divider once for a batch and wait until the items it moves are exposed.
    func holdFar(exposing keys: [ItemKey]) async throws(ItemEngineError) -> Bool {
        let catalog = currentCatalog()
        guard heldFar == nil, let geometry = catalog.geometry,
              await dividers.frames(fitting: geometry) != nil, let length = await dividers.farLength else { return false }
        let hidden = catalog.items.filter { $0.side == .offScreen && $0.zone == .offScreen }.map(\.key)
        guard await dividers.setFar(length: MacMenuBarDividers.gripLength) else {
            throw .paused(reason: "Could not shorten the far divider.")
        }
        heldFar = HeldFar(length: length, hidden: hidden)
        engineLog.notice("far divider held short for \(keys.count) items")
        await waitForGrip(exposing: keys, geometry: geometry)
        return true
    }

    /// Regrow a held far divider once, re-park what belongs behind it and check the items that left.
    func releaseFar(expectingVisible keys: [ItemKey]) async throws(ItemEngineError) {
        guard let held = heldFar else { return }
        heldFar = nil
        try await restoreFar(length: held.length, keepingHidden: held.hidden)
        let catalog = currentCatalog()
        for key in keys where catalog[key]?.zone == .offScreen || !hasFreshPosition(for: key) {
            throw .paused(reason: "\(key) moved back while restoring the far divider.")
        }
    }

    /// Read the moved item and its two insertion neighbours, including neighbours owned by
    /// another app. Each owner gets one AX request per read, even for several of its items.
    func readFrames(_ keys: [ItemKey]) async -> [ItemKey: CGRect] {
        let requested = Dictionary(grouping: keys, by: { owners[$0] })
        return await withTaskGroup(of: [ItemKey: CGRect].self) { group in
            for (owner, keys) in requested {
                guard let app = owner else { continue }
                group.addTask { [system] in
                    guard let children = await system.children(of: app) else { return [:] }
                    var result: [ItemKey: CGRect] = [:]
                    for child in children where !child.record.frame.isEmpty {
                        let key = child.record.key(for: app)
                        if keys.contains(key) { result[key] = child.record.frame }
                    }
                    return result
                }
            }
            var frames: [ItemKey: CGRect] = [:]
            for await result in group { frames.merge(result) { first, _ in first } }
            return frames
        }
    }

    /// Only a press needs the item itself on screen. For parking, the
    /// visible left half of the full far window is a drop target.
    func relocate(_ move: ItemMove, to destination: MoveDestination, batch: UInt64? = nil) async throws(ItemEngineError) {
        let catalog = currentCatalog()
        guard let geometry = catalog.geometry else { throw .paused(reason: "Menu bar geometry is unavailable.") }
        let parking = destination.region == .offScreen
        if heldFar != nil {
            // The batch already exposed the stack and restores the far divider once at its end.
            try await relocateOnScreen(move, to: destination, batch: batch)
            if parking { heldFar?.hidden.append(move.key) } else { heldFar?.hidden.removeAll { $0 == move.key } }
            return
        }
        let frame = await readFrames([move.key])[move.key]
        let offScreen = frame.map { $0.maxX <= geometry.screenFrame.minX } ?? false
        if !parking && !offScreen {
            try await relocateOnScreen(move, to: destination, batch: batch)
            return
        }
        // An open brings one item out. Try that without shortening the far divider, which
        // reflows the whole Menu bar and flashes the hidden stack.
        if !parking && batch == nil, try await moveDirectly(move, to: destination, geometry: geometry) { return }
        guard let edges = await dividers.frames(fitting: geometry), let length = await dividers.farLength else {
            throw .paused(reason: "The Menu bar dividers are unavailable.")
        }
        let hidden = catalog.items.filter { $0.side == .offScreen && $0.zone == .offScreen }.map(\.key)
        if parking && (offScreen || edges.canParkDirectly(on: geometry, input: previousInput)) {
            try await relocateOnScreen(move, to: destination, batch: batch)
            if deferredParking != nil {
                // The next drag settles and re-reads the bar anyway. The batch checks the stack at its end.
                deferredParking?.append(move.key)
                return
            }
            try await refreshParking()
            try await verifyParking(hidden + [move.key])
            return
        }

        guard await dividers.setFar(length: MacMenuBarDividers.gripLength) else {
            throw .paused(reason: "Could not shorten the far divider.")
        }
        var failure: ItemEngineError?
        await waitForGrip(exposing: parking ? [] : [move.key], geometry: geometry)
        do { try await relocateOnScreen(move, to: destination, batch: batch) }
        catch { failure = error }

        // Cancellation must not strand the other items on screen.
        var keepHidden = hidden.filter { $0 != move.key || failure != nil }
        if parking && failure == nil { keepHidden.append(move.key) }
        let cleanup = Task { () -> ItemEngineError? in
            do throws(ItemEngineError) {
                try await self.restoreFar(length: length, keepingHidden: keepHidden)
                return nil
            } catch { return error }
        }
        if let error = await cleanup.value { throw error }
        if let failure { throw failure }
        if !parking {
            let result = currentCatalog()
            let frames = Dictionary(uniqueKeysWithValues: result.items.map { ($0.key, $0.frame) })
            guard let restored = await dividers.frames(fitting: geometry),
                  let item = result[move.key], hasFreshPosition(for: move.key),
                  destination.contains(item.frame, frames: frames, dividers: restored, notchEdge: nil)
            else { throw .paused(reason: "The item moved while restoring the far divider.") }
        }
    }

    /// Press at the landing point, aimed at the parked item's own window, as BarFlow presses an item
    /// left of the notch. False when macOS ignored it: the caller then shortens the far divider.
    /// Measured 2026-12-16: delivered to the window's process instead of the HID tap, the same
    /// gesture moved nothing (Docker, 1/1). So the real cursor flashes at the landing point.
    private func moveDirectly(_ move: ItemMove, to planned: MoveDestination,
                              geometry: MenuBarGeometry) async throws(ItemEngineError) -> Bool {
        // The drop lands on the far divider's real window.
        guard let edges = await dividers.frames(fitting: geometry), edges.windows.count == 2 else { return false }
        let input = await system.input()
        guard input.trusted, input.agrees(with: edges) else { return false }
        let destination = planned.settled(in: currentCatalog(), dividers: edges, excluding: move.key)
        let keys = [move.key, destination.left, destination.right].compactMap { $0 }
        let frames = await readFrames(keys)
        let excluded = Set(edges.windows.map(\.id))
        guard let frame = frames[move.key], let window = input.itemWindow(at: frame, excluding: excluded),
              let point = destination.point(frames: input.windowFrames(for: frames, excluding: excluded),
                                            dividers: edges, screen: geometry.screenFrame),
              geometry.screenFrame.contains(point) else { return false }
        let before = input.orderFromFar
        engineLog.notice("move \(move.description, privacy: .public) directly: window \(window.id) at \(String(describing: point), privacy: .public)")
        do {
            try await drag.perform(from: CGPoint(x: point.x - 2, y: point.y), to: point, input: input,
                                   dividers: edges, region: destination.region, pressing: window)
        } catch { return false }
        let deadline = ContinuousClock.now + .milliseconds(600)
        repeat {
            try? await Task.sleep(for: .milliseconds(40))
            guard let edges = await dividers.frames(fitting: geometry) else { continue }
            let observed = await readFrames(keys)
            guard let frame = observed[move.key],
                  destination.contains(frame, frames: observed, dividers: edges, notchEdge: nil) else { continue }
            let settled = await settledInput()
            await synchronize(afterBatch: true)
            // The item joined the windows right of the far divider. Nothing else may have.
            guard settled.orderFromFar.filter({ $0 != window.id }) == before,
                  settled.hiddenItemsAreOffScreen(in: currentCatalog()), hasFreshPosition(for: move.key) else {
                throw .paused(reason: "Moving \(move.key) directly disturbed the Menu bar.")
            }
            engineLog.notice("move \(move.description, privacy: .public) directly verified at \(String(describing: frame), privacy: .public)")
            return true
        } while ContinuousClock.now < deadline
        engineLog.notice("move \(move.description, privacy: .public) directly ignored; shortening the far divider")
        await synchronize(afterBatch: true)
        return false
    }

    private func waitForGrip(exposing keys: [ItemKey], geometry: MenuBarGeometry) async {
        if !keys.isEmpty {
            let deadline = ContinuousClock.now + .milliseconds(1200)
            while !Task.isCancelled, ContinuousClock.now < deadline {
                let frames = await readFrames(keys)
                if keys.allSatisfy({ frames[$0].map { $0.minX >= geometry.screenFrame.minX } ?? false }) { break }
                try? await Task.sleep(for: .milliseconds(60))
            }
        } else {
            try? await Task.sleep(for: .milliseconds(300))
        }
        await synchronize(afterBatch: true)
    }

    /// Settle once and check that the whole stack, including `keys`, is behind the far divider.
    func checkParking(_ keys: [ItemKey]) async throws(ItemEngineError) {
        try await refreshParking()
        try await verifyParking(keys)
    }

    private func refreshParking(after resize: CatalogInput? = nil) async throws(ItemEngineError) {
        let resting: CatalogInput
        if let resize { resting = resize } else { resting = await settledInput() }
        await synchronize(afterBatch: true)
        guard let previousInput, resting.hasSamePositions(as: previousInput) else {
            throw .paused(reason: "The Menu bar changed while checking off-screen parking.")
        }
    }

    private func verifyParking(_ keys: [ItemKey]) async throws(ItemEngineError) {
        let catalog = currentCatalog()
        guard let geometry = catalog.geometry, let input = previousInput,
              let edges = await dividers.frames(fitting: geometry), input.agrees(with: edges),
              input.hiddenItemsAreOffScreen(in: catalog) else {
            throw .paused(reason: "Could not verify the items behind the far divider.")
        }
        for key in keys {
            guard hasFreshPosition(for: key), let item = catalog[key],
                  input.isParkedOffScreen(item, behind: edges.farWindow, on: geometry) else {
                throw .paused(reason: "Could not verify off-screen parking for \(key).")
            }
        }
    }

    private func restoreFar(length: CGFloat, keepingHidden hidden: [ItemKey]) async throws(ItemEngineError) {
        let before = await settledInput()
        guard await dividers.setFar(length: length) else {
            throw .paused(reason: "Could not restore the far divider.")
        }
        if before.dividerWindows != nil {
            guard let restored = await settledFar(length: length) else {
                throw .paused(reason: "Could not measure the restored far divider.")
            }
            try await refreshParking(after: restored)
        } else {
            try? await Task.sleep(for: .milliseconds(300))
            try await refreshParking()
        }

        // Growth can leave a previously hidden neighbour on the right.
        // Repair once, without another resize, then verify the entire stack.
        if length == FarDivider.length {
            for key in hidden {
                guard let item = currentCatalog()[key], item.zone != .offScreen else { continue }
                guard let geometry = currentCatalog().geometry,
                      let edges = await dividers.frames(fitting: geometry),
                      edges.canParkDirectly(on: geometry, input: previousInput) else {
                    throw .paused(reason: "The far divider has no on-screen parking target.")
                }
                try await relocateOnScreen(ItemMove(key, to: .offScreen, at: 0),
                                           to: MoveDestination(region: .offScreen, left: nil, right: nil), batch: nil)
                try await refreshParking()
            }
            // A parked item the drop pulled out beside the short divider may go back behind it:
            // that is where it belongs. Only the other windows must keep their order.
            let parked = parkedWindows(hidden)
            guard let after = previousInput,
                  after.orderFromFar.filter({ !parked.contains($0) })
                    == before.orderFromFar.filter({ !parked.contains($0) }) else {
                let after = previousInput.map(Self.describeOrder) ?? "-"
                engineLog.error("far order (moved \(hidden.description, privacy: .public)) before \(Self.describeOrder(before), privacy: .public) after \(after, privacy: .public)")
                throw .paused(reason: "The far divider crossed a neighbour while restoring the Menu bar.")
            }
        }
        try await verifyParking(hidden)
    }

    /// The windows of parked items, matched where they rest now. Unmatched items stay in the order check.
    private func parkedWindows(_ keys: [ItemKey]) -> Set<CGWindowID> {
        guard let input = previousInput, let ids = input.dividerIDs else { return [] }
        let catalog = currentCatalog()
        return Set(keys.compactMap { key in
            catalog[key].flatMap { item in
                item.zone == .offScreen ? input.itemWindow(at: item.frame, excluding: [ids.far, ids.near])?.id : nil
            }
        })
    }

    /// The windows from the far divider rightwards as `id@minX+width`, for diagnosing a failed regrowth.
    static func describeOrder(_ input: CatalogInput) -> String {
        let windows = Dictionary(input.sampledWindows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return input.orderFromFar.map { id in
            windows[id].map { "\(id)/\($0.pid)@\(Int($0.frame.minX))+\(Int($0.frame.width))" } ?? "\(id)"
        }.joined(separator: " ")
    }

    private func relocateOnScreen(_ move: ItemMove, to planned: MoveDestination, batch: UInt64?) async throws(ItemEngineError) {
        let interval = signposter.beginInterval("relocate", id: signposter.makeSignpostID())
        defer { signposter.endInterval("relocate", interval) }
        var attempts = 0
        while attempts < 2 {
            let resting = try await dragInput(batch: batch)
            guard owners[move.key] != nil else { throw .itemNotFound(move.key) }
            guard let geometry = currentCatalog().geometry else { throw .paused(reason: "Menu bar geometry is unavailable.") }
            guard let edges = await dividers.frames(fitting: geometry) else {
                throw .paused(reason: "The Menu bar dividers are unavailable.")
            }
            let destination = planned.settled(in: currentCatalog(), dividers: edges, excluding: move.key)
            let keys = [move.key, destination.left, destination.right].compactMap { $0 }
            let frames = await readFrames(keys)
            let input = await system.input()
            guard input.trusted, system.hasAccessibility() else { throw .needsAccessibility }
            guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
            attempts += 1
            if input.isMenuBarHidden(in: geometry, childFrames: Array(frames.values)) { continue }
            guard input.agrees(with: edges) else { continue }
            if destination.region == .notchZone, !resting.hasSamePositions(as: input) { continue }
            // Verify a drop by its divider side. A batch checks the notch edge
            // in the final fit, and a temporary move for opening can use the gap.
            // Dropping again between the same dividers can swap neighbours.
            if frames.count == keys.count, let current = frames[move.key],
               destination.contains(current, frames: frames, dividers: edges, notchEdge: nil) {
                engineLog.notice("move \(move.description, privacy: .public) already in place")
                return
            }
            let excluded = Set(edges.windows.map(\.id))
            let windows = input.windowFrames(for: frames, excluding: excluded)
            guard frames.count == keys.count, let frame = frames[move.key],
                  let source = input.pressFrame(for: frame, since: resting, excluding: excluded),
                  let point = destination.point(frames: windows, dividers: edges, screen: geometry.screenFrame) else { continue }
            if destination.region == .offScreen, !geometry.screenFrame.contains(point) { continue }
            engineLog.notice("move \(move.description, privacy: .public) attempt \(attempts) from \(String(describing: source), privacy: .public) to \(String(describing: point), privacy: .public) left \(destination.left?.description ?? "-", privacy: .public) right \(destination.right?.description ?? "-", privacy: .public) near \(String(describing: edges.near), privacy: .public)")
            do {
                try await drag.perform(from: CGPoint(x: source.midX, y: source.midY), to: point,
                                       input: input, dividers: edges, region: destination.region)
            } catch {
                if attempts < 2 { continue }
                throw error
            }
            // WindowServer can finish the drop before AX publishes the new order.
            // Fast moves pay only for one read. Allow slower ones to settle before retrying.
            let clock = ContinuousClock()
            // A drag alone takes ~150 ms (three 50 ms steps); the drop then needs to settle.
            let deadline = clock.now + .milliseconds(600)
            repeat {
                guard let edges = await dividers.frames(fitting: geometry) else { break }
                let observed = await readFrames(keys)
                if let frame = observed[move.key],
                   destination.contains(frame, frames: observed, dividers: edges, notchEdge: nil) {
                    engineLog.notice("move \(move.description, privacy: .public) verified at \(String(describing: frame), privacy: .public)")
                    return
                }
                if clock.now >= deadline || Task.isCancelled {
                    let after = await system.input()
                    let row = after.itemWindows.values.filter { $0.frame.minY < 8 && $0.frame.height >= 20 }
                        .sorted { $0.frame.minX < $1.frame.minX }.map { "\($0.id):\(Int($0.frame.minX))-\(Int($0.frame.maxX))" }
                    engineLog.notice("move \(move.description, privacy: .public) unverified: item \(String(describing: observed[move.key]), privacy: .public) neighbours \(String(describing: keys.dropFirst().map { observed[$0] }), privacy: .public) near \(String(describing: edges.near), privacy: .public) row \(row.joined(separator: " "), privacy: .public)")
                    if batch != nil, destination.region == .notchZone, !Task.isCancelled,
                       let notch = geometry.notch {
                        // At 23:51 Docker stayed behind the shortened far divider.
                        // Its landing neighbour Codex was visibly in the gap.
                        let limit = notch.upperBound + NotchEdge.tolerance
                        let exposed = observed.contains { key, frame in
                            guard frame.maxX > limit, geometry.zone(of: frame) != .offScreen else { return false }
                            return key == move.key || (edges.nearWindow.minX > limit && NotchEdge.betweenDividers(frame, edges))
                        }
                        if exposed { throw .openNotchGap }
                    }
                    break
                }
                try? await clock.sleep(until: min(deadline, clock.now + .milliseconds(20)))
            } while true
        }
        throw .paused(reason: "Could not verify the Menu bar order for \(move) after two attempts.")
    }
}

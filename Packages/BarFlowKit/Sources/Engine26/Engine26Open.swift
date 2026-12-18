import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import OSLog
import Synchronization

extension Engine26 {
    public func open(_ key: ItemKey) async throws(ItemEngineError) -> OpenResult {
        let interval = signposter.beginInterval("open", id: signposter.makeSignpostID())
        defer { signposter.endInterval("open", interval) }
        let clock = ContinuousClock()
        let start = clock.now
        await acquireTurn()
        defer { releaseTurn() }
        guard system.hasAccessibility() else { throw .needsAccessibility }
        await synchronize()
        // Full screen and auto-hide slide the row above the display. Only horizontal
        // overflow needs a move. AXPress on an item in the notch zone works in place.
        if currentCatalog()[key]?.zone == .offScreen { try await waitUntilVisible(beforeMoving: true) }
        guard let item = currentCatalog()[key], let owner = owners[key] else { throw .itemNotFound(key) }
        guard hasFreshPosition(for: key) else { throw .paused(reason: "Could not locate the Menu bar item.") }
        let moved = item.zone == .offScreen
        if moved {
            try await alignDividers()
            var order = MoveOrder(currentCatalog())
            let move = ItemMove(key, to: .notchZone, at: order.notchZone.filter { $0 != key }.count)
            let destination = try order.insert(move)
            do {
                try await relocate(move, to: destination)
            } catch {
                await synchronize(afterBatch: true)
                if currentCatalog()[key]?.zone != .offScreen {
                    // Left on screen, the item would read as drift and be arranged behind the mask.
                    // Its own cleanup runs to the end even if the open is cancelled.
                    let cleanup = Task { try? await self.parkAgain(key, owner: owner) }
                    await cleanup.value
                }
                throw error
            }
            await synchronize(afterBatch: true)
        }

        do throws(ItemEngineError) {
            if moved && currentCatalog()[key]?.zone == .offScreen {
                throw ItemEngineError.paused(reason: "The item is still outside the screen after moving to the notch zone.")
            }
            let ids = try await press(key, owner: owner)
            if moved || temporaryParking[key] != nil {
                let token = UUID()
                temporaryParking[key] = token
                Task { [weak self, system] in
                    while !ids.isDisjoint(with: system.menuWindowIDs()) {
                        try? await Task.sleep(for: .milliseconds(50))
                        if self == nil { return }
                    }
                    await self?.returnAfterClose(key, owner: owner, token: token)
                }
            }
            return OpenResult(path: moved ? .movedFirst : .inPlace, duration: start.duration(to: clock.now))
        } catch {
            if moved {
                // A cancelled open must still restore the item. The operation retains
                // its exclusive turn until this independent cleanup task finishes.
                let cleanup = Task { () -> ItemEngineError? in
                    do throws(ItemEngineError) {
                        try await self.parkAgain(key, owner: owner)
                        return nil
                    } catch { return error }
                }
                if let failure = await cleanup.value { throw failure }
            }
            throw error
        }
    }

    private func press(_ key: ItemKey, owner: MenuBarApp) async throws(ItemEngineError) -> Set<CGWindowID> {
        guard system.hasAccessibility() else { throw .needsAccessibility }
        guard let child = cache[owner]?.first(where: { $0.record.key(for: owner) == key }) else {
            throw .itemNotFound(key)
        }
        let clock = ContinuousClock()
        let deadline = clock.now + openTimeout
        let centre = CGPoint(x: child.record.frame.midX, y: child.record.frame.midY)
        let hosts = previousInput?.windows.filter { $0.layer == 25 && $0.frame.contains(centre) }.map(\.pid) ?? []
        let pids = Set(hosts + [owner.pid])
        func menuIDs() -> Set<CGWindowID> {
            Set(system.menuWindows().lazy.filter { $0.isOpenedByItem && pids.contains($0.pid) }.map(\.id))
        }
        let before = menuIDs()
        guard !Task.isCancelled else { throw .timedOut }
        // AXPress can block until the menu closes. Window appearance completes the call. A press
        // that returns and is still followed by no menu after a grace period acted on the click
        // itself (Caffeine toggles): that is a completed open with no menu to wait for.
        let returned = Mutex<ContinuousClock.Instant?>(nil)
        let press = child.press
        DispatchQueue.global(qos: .userInitiated).async {
            // A rejected press is no open: it waits for a menu until the deadline like before.
            guard press() else { return }
            returned.withLock { $0 = ContinuousClock.now }
        }
        while clock.now < deadline {
            let appeared = menuIDs().subtracting(before)
            if !appeared.isEmpty { return appeared }
            if let pressed = returned.withLock({ $0 }), clock.now >= pressed + noMenuGrace {
                engineLog.notice("open \(key.description, privacy: .public): pressed, no menu appeared; on screen: \(MacMenuBarSystem.onScreenWindows(of: pids), privacy: .public)")
                return []
            }
            do { try await clock.sleep(until: min(clock.now + .milliseconds(10), deadline)) }
            catch { throw .timedOut }
        }
        throw .timedOut
    }

    private func returnAfterClose(_ key: ItemKey, owner: MenuBarApp, token: UUID) async {
        await acquireTurn()
        defer { releaseTurn() }
        do { try await parkAgain(key, owner: owner, token: token) }
        catch {
            let log = Logger(subsystem: "io.extrain.BarFlow", category: "Engine26")
            log.error("Could not return \(key.description) off-screen: \(String(describing: error))")
        }
    }

    private func parkAgain(_ key: ItemKey, owner: MenuBarApp, token: UUID? = nil) async throws(ItemEngineError) {
        if let token, temporaryParking[key] != token { return }
        await synchronize()
        // Only a completed open can yield its turn. A cancelled open owns its cleanup.
        try await waitUntilVisible(beforeMoving: token != nil)
        if let token {
            // While queued the item may have opened again or joined a different Bartop.
            guard temporaryParking[key] == token else { return }
            temporaryParking[key] = nil
        }
        guard owners[key] == owner else { return }
        let move = ItemMove(key, to: .offScreen, at: 0)
        do {
            try await relocate(move, to: MoveDestination(region: .offScreen, left: nil, right: nil))
        } catch {
            await synchronize(afterBatch: true)
            throw error
        }
        await synchronize(afterBatch: true)
    }
}

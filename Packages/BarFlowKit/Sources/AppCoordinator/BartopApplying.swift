import Arranger
import BartopStore
import Engine26
import ItemEngine
import ItemIdentity
import OSLog
import Shelf

extension BartopSnapshot {
    /// Where items physically go. It follows `arrangedBartop`, not the active Bartop, so a switch
    /// moves nothing: Bartops share the Menu bar row and differ only in what the Shelf shows.
    func arrangement(in catalog: ItemCatalog, capabilities: EngineCapabilities) -> Arrangement {
        // The Shelf prefix owns the available slots. Watching follows the
        // resulting placement and never displaces an earlier Shelf item.
        Arranger.target(for: arrangedBartop, catalog: catalog, capabilities: capabilities,
                        spacing: macState.spacing)
    }

    /// What the active Bartop shows: its Shelf and Hidden items around the shared Menu bar row.
    func shownArrangement(in catalog: ItemCatalog, capabilities: EngineCapabilities) -> Arrangement {
        Arranger.target(for: activeBartop, catalog: catalog, capabilities: capabilities,
                        spacing: macState.spacing)
    }
}

/// Engines with a physical notch zone can measure it before resolving
/// insertion indices, and remember a failed placement on the restored row.
protocol NotchFitting: ItemEngine {
    func prepareNotch(overflow: [ItemMove], shelf: Set<ItemKey>, menuBar: [ItemKey],
                      in catalog: ItemCatalog) async throws(ItemEngineError) -> ItemCatalog
    func rememberOpenGap(shelf: Set<ItemKey>, menuBar: [ItemKey], in catalog: ItemCatalog) async -> ItemCatalog
}

extension Engine26: NotchFitting {}

@MainActor
public protocol BartopApplying {
    var isApplying: Bool { get }
    var lastApplyEnded: ContinuousClock.Instant? { get }
    var heldReason: String? { get }
    /// Reports the current hold, then each transition into or out of it.
    func observeHeld(_ changed: @escaping @MainActor (Bool) -> Void)
    func resumeHeld()
    func apply(_ snapshot: BartopSnapshot, catalog: ItemCatalog, capabilities: EngineCapabilities)
    func invalidate()
    func menuBarChanged(from previous: ItemCatalog, to current: ItemCatalog)
    /// While true, requests and retries wait instead of masking and moving.
    func deferApplies(_ deferring: Bool)
}

extension BartopApplying {
    public var isApplying: Bool { false }
    public var lastApplyEnded: ContinuousClock.Instant? { nil }
    public var heldReason: String? { nil }
    public func observeHeld(_ changed: @escaping @MainActor (Bool) -> Void) { changed(false) }
    public func resumeHeld() {}
    public func menuBarChanged(from previous: ItemCatalog, to current: ItemCatalog) {}
    public func deferApplies(_ deferring: Bool) {}
}

private struct NoMoveMask: MoveMasking {
    func show(over geometry: MenuBarGeometry) async -> Bool { true }
    func hide() {}
}

@MainActor
final class EngineBartopApplier: BartopApplying {
    private struct Request {
        let snapshot: BartopSnapshot
        let catalog: ItemCatalog
        let capabilities: EngineCapabilities
    }

    private struct Target: Equatable {
        let arrangement: Arrangement
        // The dividers also need aligning when a different display fits the same items.
        let geometry: MenuBarGeometry
    }

    private let engine: any ItemEngine
    private let masking: any MoveMasking
    private var deferring = false
    private let beginApply: @MainActor () -> () -> Void
    private let didPerform: @MainActor () async -> Void
    private var onHeldChange: (@MainActor (Bool) -> Void)?
    private var lastApplied: Target?
    private var lastRequest: Request?
    private var pending: Request?
    private var worker: Task<Void, Never>?
    var isIdle: Bool { worker == nil }
    private let clock = ContinuousClock()
    private(set) var isApplying = false
    private(set) var lastApplyEnded: ContinuousClock.Instant?
    private var retry: Task<Void, Never>?
    private let retryDelay: Duration
    private let driftDelay: Duration

    // A drag can change the catalog, the next move list, and even the parking fallback.
    // Charge them all to the same Bartop until a successful apply actually settles.
    static let maxChurn = 3
    private struct Budget {
        let bartop: Bartop
        let spacing: SpacingPreset
        let geometry: MenuBarGeometry
        var batches = 0
        var retryAt: ContinuousClock.Instant?
        var affected: [ItemKey: Int32] = [:]

        func matches(_ request: Request, catalog: ItemCatalog) -> Bool {
            guard bartop == request.snapshot.arrangedBartop, spacing == request.snapshot.macState.spacing,
                  geometry == catalog.geometry else { return false }
            // An absent item alone is inconclusive. Wait for its new owner.
            return !affected.contains { key, pid in
                guard let current = catalog[key]?.ownerPID else { return false }
                return current != pid
            }
        }
    }

    private var budget: Budget?
    private(set) var heldReason: String? {
        didSet {
            if (heldReason == nil) != (oldValue == nil) { onHeldChange?(heldReason != nil) }
        }
    }

    init(engine: any ItemEngine, driftDelay: Duration = .seconds(10), retryDelay: Duration = .seconds(5),
         masking: any MoveMasking = NoMoveMask(),
         beginApply: @escaping @MainActor () -> () -> Void = beginApplyInterval,
         didPerform: @escaping @MainActor () async -> Void) {
        self.masking = masking
        self.beginApply = beginApply
        self.engine = engine
        self.didPerform = didPerform
        self.driftDelay = driftDelay
        self.retryDelay = retryDelay
    }

    func apply(_ snapshot: BartopSnapshot, catalog: ItemCatalog, capabilities: EngineCapabilities) {
        retry?.cancel()
        retry = nil
        let request = Request(snapshot: snapshot, catalog: catalog, capabilities: capabilities)
        lastRequest = request
        pending = request
        startIfNeeded()
    }

    func observeHeld(_ changed: @escaping @MainActor (Bool) -> Void) {
        onHeldChange = changed
        changed(heldReason != nil)
    }

    func resumeHeld() {
        guard heldReason != nil else { return }
        resetBudget()
        if let request = lastRequest {
            apply(request.snapshot, catalog: request.catalog, capabilities: request.capabilities)
        }
    }

    // Cancellation (including auto-hide or loss of access) cannot grant more attempts.
    func invalidate() {
        pending = nil
        lastRequest = nil
        lastApplied = nil
        retry?.cancel()
        retry = nil
        worker?.cancel()
    }

    private func resetBudget() {
        budget = nil
        heldReason = nil
        lastApplied = nil
    }

    private func hold(_ reason: String) {
        retry?.cancel()
        retry = nil
        heldReason = reason
        coordinatorLog.error("Stopped applying Bartop: \(reason, privacy: .public)")
    }

    private func identify(_ keys: [ItemKey], in catalog: ItemCatalog) -> String {
        let items = keys.compactMap { catalog[$0] }
        var names: [String] = []
        for item in items {
            budget?.affected[item.key] = item.ownerPID
            if !names.contains(item.appName) { names.append(item.appName) }
        }
        if names.isEmpty { return "Menu bar items" }
        let first = names.prefix(2).joined(separator: ", ")
        return names.count > 2 ? "\(first) and \(names.count - 2) more" : first
    }

    private func recordFailure(_ keys: [ItemKey], in catalog: ItemCatalog) {
        lastApplied = nil
        guard !Task.isCancelled, let count = budget?.batches else { return }
        let names = identify(keys, in: catalog)
        guard count < Self.maxChurn else {
            hold("Couldn’t arrange \(names)")
            return
        }
        let delay = retryDelay * (1 << (count - 1))
        budget?.retryAt = clock.now + delay
        coordinatorLog.notice("Retrying this Bartop in \(delay) (attempt \(count + 1))")
    }

    /// A new request replaces this wait. The next pass checks the deadline again.
    private func scheduleRetry(at instant: ContinuousClock.Instant) {
        retry?.cancel()
        retry = Task { [weak self, clock] in
            do { try await clock.sleep(until: instant) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.retry = nil
            self.pending = self.lastRequest
            self.startIfNeeded()
        }
    }

    func menuBarChanged(from previous: ItemCatalog, to current: ItemCatalog) {
        guard current.menuBarHidden || previous.geometry?.screenFrame != current.geometry?.screenFrame
                || previous.geometry?.menuBarHeight != current.geometry?.menuBarHeight else { return }
        invalidate()
        masking.hideImmediately()
    }

    func deferApplies(_ deferring: Bool) {
        self.deferring = deferring
        if !deferring { startIfNeeded() }
    }

    private func startIfNeeded() {
        guard worker == nil, pending != nil, !deferring else { return }
        worker = Task { await drain() }
    }

    private func canContinue(_ request: Request, in catalog: ItemCatalog, geometry: MenuBarGeometry) -> Bool {
        !Task.isCancelled && catalog.geometry == geometry && catalog.hasAccessibility && !catalog.menuBarHidden
            && (pending == nil || pending?.snapshot.arrangedBartop == request.snapshot.arrangedBartop)
    }

    /// The failed drag can leave the row only partly applied. Return the
    /// restored catalog so the fallback also finishes any Menu bar joins.
    private func perform(_ moves: [ItemMove], for request: Request, target: Arrangement,
                         geometry: MenuBarGeometry) async throws(ItemEngineError) -> ItemCatalog {
        do {
            try await engine.perform(moves)
            return await engine.currentCatalog()
        } catch {
            guard case .moveFailed(let move, let cause) = error, move.region == .notchZone,
                  case .paused = cause, let notch = geometry.notch,
                  let fitting = engine as? any NotchFitting else { throw error }
            let row = await engine.currentCatalog()
            guard canContinue(request, in: row, geometry: geometry), let item = row[move.key] else { throw error }
            // A pause alone is inconclusive. The engine can also have seen
            // the exposed frame just before restoring the far divider.
            let exposed = item.side == .shelf && item.zone != .offScreen
                && item.frame.maxX > notch.upperBound + MenuBarGeometry.notchTolerance
            guard cause == .openNotchGap || exposed else { throw error }
            let shelf = Set(target.layout.shelf)
            let restored = await fitting.rememberOpenGap(shelf: shelf, menuBar: target.layout.menuBar, in: row)
            guard restored.notchOverflow?.keys == shelf else { throw error }
            return restored
        }
    }

    /// One masked apply, including parking after a failed fit or join.
    /// A superseding Bartop or display gets a fresh plan from the queue.
    private func execute(_ plan: Arranger.MovePlan, for request: Request, from catalog: ItemCatalog,
                         to initial: Target) async throws(ItemEngineError) -> Target? {
        let geometry = initial.geometry
        let layout = initial.arrangement.layout
        var target = initial
        var moves = plan.moves
        if plan.needsNotchFit {
            guard let fitting = engine as? any NotchFitting else {
                throw .unsupported("The engine cannot fit the notch zone.")
            }
            let row = try await fitting.prepareNotch(overflow: moves, shelf: Set(layout.shelf),
                                                     menuBar: layout.menuBar, in: catalog)
            guard canContinue(request, in: row, geometry: geometry) else { return nil }
            let prepared = request.snapshot.arrangement(in: row, capabilities: request.capabilities)
            guard prepared.layout == layout else { return nil }
            target = Target(arrangement: prepared, geometry: geometry)
            moves = Arranger.moves(from: row, to: prepared)
            coordinatorLog.notice("After notch fit: \(String(describing: moves), privacy: .public)")
        }
        let row = try await perform(moves, for: request, target: target.arrangement, geometry: geometry)
        guard let overflow = row.notchOverflow, canContinue(request, in: row, geometry: geometry) else { return target }
        let fallback = request.snapshot.arrangement(in: row, capabilities: request.capabilities)
        guard fallback.layout == layout, fallback.notchKeys.isEmpty else { return target }
        // A remembered failure or a verified preflight rollback already
        // sent the off-screen plan. Only a later failure needs more moves.
        if fallback != target.arrangement {
            let parking = Arranger.moves(from: row, to: fallback)
            if !parking.isEmpty { try await engine.perform(parking) }
        }
        let parked = await engine.currentCatalog().parkedOffScreenOverflow
        coordinatorLog.notice("gap \(overflow.gap) pt can't be closed: \(parked.count) Shelf items parked off-screen")
        return Target(arrangement: fallback, geometry: geometry)
    }

    private func drain() async {
        defer {
            worker = nil
            startIfNeeded()
        }
        while pending != nil, !deferring, !Task.isCancelled {
            // A completed batch can publish fresh positions before the catalog subscriber runs.
            let latest = await engine.currentCatalog()
            // An open may have started while reading: its request stays pending for afterwards.
            guard let request = pending, !Task.isCancelled, !deferring else { return }
            pending = nil
            let catalog = latest.takenAt > request.catalog.takenAt ? latest : request.catalog
            guard catalog.hasAccessibility, !catalog.menuBarHidden, let geometry = catalog.geometry else { continue }
            if let budget, !budget.matches(request, catalog: catalog) { resetBudget() }
            guard heldReason == nil else { continue }
            if let retryAt = budget?.retryAt, clock.now < retryAt {
                scheduleRetry(at: retryAt)
                continue
            }
            let arrangement = request.snapshot.arrangement(in: catalog, capabilities: request.capabilities)
            let target = Target(arrangement: arrangement, geometry: geometry)
            let plan = Arranger.plan(from: catalog, to: arrangement)
            if target == lastApplied {
                if plan.isEmpty {
                    budget = nil
                    continue
                }
                if let ended = lastApplyEnded, clock.now < ended + driftDelay {
                    scheduleRetry(at: ended + driftDelay)
                    continue
                }
            }

            if budget == nil {
                budget = Budget(bartop: request.snapshot.arrangedBartop, spacing: request.snapshot.macState.spacing,
                                geometry: geometry)
            }
            let keys: [ItemKey]
            if plan.needsNotchFit { keys = arrangement.layout.shelf }
            else if plan.isEmpty { keys = catalog.items.filter { !$0.isLocked }.map(\.key) }
            else { keys = plan.moves.map(\.key) }
            guard (budget?.batches ?? 0) < Self.maxChurn else {
                hold("Couldn’t keep \(identify(keys, in: catalog)) in place")
                continue
            }
            budget?.batches += 1
            budget?.retryAt = nil
            isApplying = true
            let endApply = beginApply()
            defer {
                isApplying = false
                endApply()
                lastApplyEnded = clock.now
            }
            coordinatorLog.notice("Applying \(request.snapshot.activeBartop.name, privacy: .public): \(String(describing: plan.moves), privacy: .public)")
            do {
                defer { masking.hide() }
                // The mask is cosmetic: a display it can't cover still gets its moves, unmasked.
                // (A hidden Menu bar never gets here; its moves wait above.)
                let bartop = request.snapshot.activeBartop
                if await !masking.show(over: geometry, label: MoveMaskLabel(name: bartop.name, icon: bartop.icon)) {
                    coordinatorLog.notice("Moving without the mask: it can't cover this display")
                }
                guard !Task.isCancelled else { return }
                if deferring {
                    // A Shelf item started opening during the mask's fade-in. Moving now would
                    // drag items under its menu; keep the request for when the open ends.
                    if pending == nil { pending = request }
                    budget?.batches -= 1
                    return
                }
                let applied = try await execute(plan, for: request, from: catalog, to: target)
                if !Task.isCancelled { lastApplied = applied }
            } catch .unsupported(let reason) {
                lastApplied = nil
                if !Task.isCancelled {
                    _ = identify(keys, in: catalog)
                    hold(reason)
                }
            } catch .moveFailed(let move, let cause) {
                recordFailure([move.key], in: catalog)
                coordinatorLog.error("Applying Bartop \(request.snapshot.activeBartop.name): moving \(String(describing: move), privacy: .public) failed: \(String(describing: cause), privacy: .public)")
            } catch {
                recordFailure(keys, in: catalog)
                coordinatorLog.error("Applying Bartop \(request.snapshot.activeBartop.name): \(String(describing: error), privacy: .public), batch \(String(describing: plan.moves), privacy: .public)")
            }
            await didPerform()
            // Check the latest publication, including on a still bar with no further updates.
            if !Task.isCancelled, heldReason == nil, pending == nil { pending = request }
        }
    }
}

let coordinatorLog = Logger(subsystem: "io.extrain.BarFlow", category: "AppCoordinator")

private let performanceSignposter = OSSignposter(subsystem: "io.extrain.BarFlow", category: "Performance")

private func beginApplyInterval() -> () -> Void {
    let interval = performanceSignposter.beginInterval("apply", id: performanceSignposter.makeSignpostID())
    return { performanceSignposter.endInterval("apply", interval) }
}

import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import OSLog
import Synchronization

/// Reads, moves and opens Menu bar items on macOS 26.
public actor Engine26: ItemEngine {
    let signposter = OSSignposter(subsystem: "io.extrain.BarFlow", category: "Performance")
    let system: any MenuBarSystem
    let openTimeout: Duration
    /// After AXPress returns, how long a menu may still take to appear before the item counts
    /// as one that acts on a click (Caffeine toggles) rather than showing a menu.
    let noMenuGrace: Duration
    private let publication = CatalogPublication()
    private var observations: MenuBarObservations?
    private(set) var cache: [MenuBarApp: [ReadChild]] = [:]
    private(set) var owners: [ItemKey: MenuBarApp] = [:]
    private(set) var previousInput: CatalogInput?
    private struct Retry {
        let delay: Duration
        let due: ContinuousClock.Instant
    }
    private var retry: [MenuBarApp: Retry] = [:]
    private let now: @Sendable () -> ContinuousClock.Instant
    private var nextSweep: ContinuousClock.Instant?
    private(set) var cadence = BackstopCadence()
    private struct Refresh {
        var activity = false
        var discovery = false
        var invalidateAll = false
        var operation = false
        var batchSnapshot = false
    }
    private var pending: Refresh?
    let dividers: any MenuBarDividers
    let drag: MenuBarDrag
    private var operating = false
    private var waitingForTurn: [CheckedContinuation<Void, Never>] = []
    private var refreshWaiters: [CheckedContinuation<Void, Never>] = []
    private var latestBatch: UInt64 = 0
    private let fitStore: NotchFitStore?
    private var failedNotchFits: [FailedNotchFit]
    var temporaryParking: [ItemKey: UUID] = [:]
    /// Set while a batch keeps the far divider short for several items leaving its stack.
    var heldFar: HeldFar?
    /// Set while a batch parks items directly; they are checked behind the far divider once, at its end.
    var deferredParking: [ItemKey]?
    private var refreshing = false
    private var farOrderChanged = false

    public init() {
        now = { .now }
        let store = NotchFitStore.local
        fitStore = store
        failedNotchFits = store.load()
        let dividers = MacMenuBarDividers()
        self.dividers = dividers
        system = MacMenuBarSystem(dividers: dividers)
        drag = MenuBarDrag(mouse: MacMenuBarMouse(), cursor: MacMenuBarCursor())
        openTimeout = .milliseconds(1500)
        noMenuGrace = .seconds(1)
        Task { [weak self] in await self?.startObserving() }
    }

    init(system: any MenuBarSystem, dividers: any MenuBarDividers, drag: MenuBarDrag,
         openTimeout: Duration = .milliseconds(1500), noMenuGrace: Duration = .seconds(1),
         fitStore: NotchFitStore? = nil,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        self.fitStore = fitStore
        failedNotchFits = fitStore?.load() ?? []
        self.system = system
        self.dividers = dividers
        self.drag = drag
        self.openTimeout = openTimeout
        self.noMenuGrace = noMenuGrace
    }

    private func startObserving() async {
        observations = await MenuBarObservations { [weak self] event in
            Task { await self?.refresh(event) }
        }
        if await observations?.isPaused == false { await refresh(.discovery) }
    }

    public nonisolated var capabilities: EngineCapabilities {
        EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true,
                           menuBarReserve: Self.menuBarReserve)
    }

    /// Even a zero-length divider has a window. Allow for its spacing and
    /// the square icon omitted from our catalog, at the widest spacing preset.
    nonisolated static let menuBarReserve: CGFloat = 16 + ownIconAllowance
    nonisolated static let ownIconAllowance: CGFloat = 22 + 16

    public func currentCatalog() -> ItemCatalog { publication.current }

    public func refreshNow() async -> ItemCatalog {
        while !Task.isCancelled {
            let resting = await settledInput(deadline: nil)
            guard !Task.isCancelled else { break }
            await synchronize(afterBatch: true)
            // A concurrent refresh can join this read. Check the input actually used for the
            // catalog, and retry if a known item's owner supplied only its cached AX bounds.
            if hasFreshPositions(for: resting) { return currentCatalog() }
        }
        return .empty
    }

    func hasFreshPositions(for resting: CatalogInput) -> Bool {
        guard let previousInput, resting.hasSamePositions(as: previousInput) else { return false }
        return !retry.keys.contains(where: { cache[$0]?.isEmpty == false })
    }

    func hasFreshPosition(for key: ItemKey) -> Bool {
        guard let owner = owners[key] else { return false }
        return retry[owner] == nil
    }

    public nonisolated func catalogUpdates() -> AsyncStream<ItemCatalog> { publication.updates() }

    func refresh(_ event: MenuBarEvent = .backstop) async {
        var request = pending ?? Refresh()
        request.activity = request.activity || event != .backstop
        request.discovery = request.discovery || event == .discovery
        request.invalidateAll = request.invalidateAll || event == .invalidateAll
        pending = request
        guard !refreshing else { return }
        refreshing = true
        while let request = pending {
            pending = nil
            await update(request)
        }
        refreshing = false
        let waiters = refreshWaiters
        refreshWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// Observations coalesce without waiting. Operations join the resulting publication.
    func synchronize(afterBatch: Bool = false) async {
        var request = pending ?? Refresh()
        request.operation = true
        request.batchSnapshot = request.batchSnapshot || afterBatch
        pending = request
        if refreshing {
            await withCheckedContinuation { refreshWaiters.append($0) }
        } else {
            await refresh()
        }
    }

    /// WindowServer slides items after launch, drops and divider resizes. Compare by ID
    /// and frame since list order and on-screen flags can change without moving an item.
    func settledInput(deadline: ContinuousClock.Instant? = .now + .milliseconds(1200)) async -> CatalogInput {
        let clock = ContinuousClock()
        var input = await system.input()
        while deadline.map({ clock.now < $0 }) ?? true {
            let nextPoll = clock.now + .milliseconds(100)
            do { try await clock.sleep(until: min(deadline ?? nextPoll, nextPoll)) }
            catch { break }
            let next = await system.input()
            if input.hasSamePositions(as: next) { return next }
            input = next
        }
        return input
    }

    /// Pair resting window bounds with a fresh AX catalog. If the bar hid during the
    /// read, wait for it to show and measure again before choosing a drag point.
    func dragInput(batch: UInt64?) async throws(ItemEngineError) -> CatalogInput {
        while true {
            try await waitUntilVisible(batch: batch)
            let input = await settledInput()
            await synchronize(afterBatch: true)
            guard input.trusted && system.hasAccessibility() else { throw .needsAccessibility }
            if farOrderChanged {
                farOrderChanged = false
                throw .paused(reason: "The Menu bar order changed while setting the far divider length.")
            }
            guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
            if !currentCatalog().menuBarHidden { return input }
        }
    }

    private func updateCadence(at time: ContinuousClock.Instant, activity: Bool) async {
        let intervalBefore = cadence.seconds
        cadence.update(at: time, activity: activity)
        if cadence.seconds != intervalBefore { await observations?.setInterval(cadence.seconds) }
    }

    private func trackedInput() -> CatalogInput? {
        guard let previousInput, let nextSweep, now() < nextSweep,
              previousInput.trusted == system.hasAccessibility() else { return nil }
        let ids = previousInput.sampledWindows.map(\.id)
        guard !ids.isEmpty else { return previousInput }
        let windows = system.windows(withIDs: ids)
        if windows == previousInput.sampledWindows { return previousInput }
        // Missing or unreadable IDs require rediscovery in the same tick.
        guard windows.count == ids.count else { return nil }
        return CatalogInput(apps: previousInput.apps, screens: previousInput.screens, windows: windows,
                            trusted: previousInput.trusted, dividerIDs: previousInput.dividerIDs,
                            dividerInset: previousInput.dividerWindows?.inset ?? 0)
    }

    /// Measuring unmatched dividers can enumerate the desktop. Limit that to discovery
    /// and the first visible row, and pick up newly created windows on the next tick.
    private func prepareDividers(for input: CatalogInput, catalog: ItemCatalog, fullRead: Bool) async {
        guard input.dividerWindows == nil, catalog.hasAccessibility, !catalog.menuBarHidden,
              let geometry = catalog.geometry else { return }
        let prior = publication.current
        let firstVisible = prior.takenAt == .distantPast || prior.menuBarHidden || !prior.hasAccessibility
        guard fullRead || firstVisible else { return }
        let frames = await dividers.frames(fitting: geometry, near: .keep,
                                          sample: fullRead ? input.sampledWindows : nil)
        // AppKit may not have laid out the proxies yet. Retry once after creation,
        // then let discovery or an operation retry if the windows remain unavailable.
        if frames?.windows.count == 2 || (frames == nil && firstVisible) { nextSweep = nil }
    }

    /// Once the real windows match, use their actual spacing and the empty
    /// row limit. Do this before reading AX so the catalog uses the new row.
    private func configureFar(in input: CatalogInput) async -> CatalogInput {
        guard input.trusted, let pair = input.dividerWindows, pair.far.width >= FarDivider.length,
              let screen = input.screens.first(where: { $0.frame.contains(CGPoint(x: pair.near.midX, y: pair.near.midY)) }),
              let current = await dividers.farLength,
              current == FarDivider.legacyLength || current == FarDivider.length else { return input }
        let geometry = screen.geometry(children: [])
        let spacing = current == FarDivider.length ? pair.far.width - current : pair.inset * 2
        guard (0...24).contains(spacing) else { return input } // Pending resize.
        let desired = FarDivider.restingLength(on: geometry, near: pair.near, spacing: spacing,
                                               leftmostX: input.leftmostX(on: geometry))
        if current == desired {
            if desired == FarDivider.length, previousInput?.dividerWindows == nil, !farOrderChanged {
                await dividers.didVerifyFixedLength()
            }
            return input
        }
        guard await dividers.setFar(length: desired) else { return input }
        let settled = await settledFar(length: desired)
        guard let settled, settled.menuBarOrder == input.menuBarOrder,
              let far = settled.dividerWindows?.far, far.minX < settled.leftmostX(on: geometry) else {
            farOrderChanged = true
            engineLog.error("Could not verify the Menu bar order after setting the far divider length.")
            return await system.input()
        }
        if desired == FarDivider.length { await dividers.didVerifyFixedLength() }
        return settled
    }

    func settledFar(length: CGFloat) async -> CatalogInput? {
        let deadline = ContinuousClock.now + .milliseconds(1200)
        repeat {
            let input = await settledInput(deadline: deadline)
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            guard let pair = input.dividerWindows else { return nil }
            if length > FarDivider.length {
                // The system can cap a 10000 pt request at 5000.
                if pair.far.width > FarDivider.length + 24 { return input }
            } else if (4...24).contains(pair.far.width - length) { return input }
        } while ContinuousClock.now < deadline
        return nil
    }

    private func update(_ request: Refresh) async {
        var input: CatalogInput
        let fullRead: Bool
        if !request.operation, !request.invalidateAll, !request.discovery,
           let tracked = trackedInput() {
            input = tracked
            fullRead = false
        } else {
            input = await system.input()
            nextSweep = now() + .seconds(60)
            fullRead = true
        }
        if input.dividerWindows != nil, input.dividerIDs?.far != previousInput?.dividerIDs?.far
            || input.screens != previousInput?.screens || input.trusted != previousInput?.trusted
            || input.dividerWindows?.near.maxX != previousInput?.dividerWindows?.near.maxX
            || input.dividerWindows?.near.minY != previousInput?.dividerWindows?.near.minY
            || input.dividerWindows?.inset != previousInput?.dividerWindows?.inset {
            input = await configureFar(in: input)
        }
        let sampled = now()
        let changed = previousInput != input
        await updateCadence(at: sampled, activity: changed || request.invalidateAll || request.operation || request.activity)

        let due = retry.compactMap { $0.value.due <= sampled ? $0.key : nil }
        guard request.operation || request.invalidateAll || changed || !due.isEmpty else {
            if fullRead {
                // A replacement divider can have the same bounds but a different ID.
                previousInput = input
                await prepareDividers(for: input, catalog: publication.current, fullRead: true)
            }
            return
        }
        let interval = signposter.beginInterval("refresh", id: signposter.makeSignpostID())
        defer { signposter.endInterval("refresh", interval) }
        if previousInput?.trusted != input.trusted {
            engineLog.notice("Catalog Accessibility=\(input.trusted, privacy: .public)")
        }
        let running = input.trusted ? Set(input.apps) : []
        var nextCache = cache.filter { running.contains($0.key) }
        retry = retry.filter { running.contains($0.key) }

        if input.trusted {
            let changes = WindowChanges(apps: input.apps, cached: cache.mapValues { $0.map(\.record) },
                                        previous: previousInput?.itemWindows ?? [:], current: input.itemWindows)
            for app in changes.changedOwners {
                if changes.resized[app] != nil, !changes.dirty.contains(app), retry[app] != nil {
                    // A width delta alone cannot repair an earlier failed AX read.
                    retry[app] = Retry(delay: .seconds(3), due: sampled + .seconds(3))
                } else {
                    retry[app] = nil
                }
            }
            // Discovery scans include uncached apps. A failure without a first
            // successful reply must still respect its own deadline.
            var dirty = changes.dirty.subtracting(retry.keys).union(due).intersection(running)
            if request.invalidateAll || previousInput?.screens != input.screens { dirty = running }
            let barChanged = Set(previousInput?.windows.filter { $0.layer == 24 } ?? [])
                != Set(input.windows.filter { $0.layer == 24 })
            if request.operation || barChanged {
                dirty.formUnion(nextCache.filter { !$0.value.isEmpty }.keys)
            }
            for (app, frames) in changes.resized {
                guard var children = nextCache[app] else { continue }
                for index in children.indices {
                    if let frame = frames[children[index].record.index] { children[index].record.frame = frame }
                }
                nextCache[app] = children
            }
            await withTaskGroup(of: (MenuBarApp, [ReadChild]?).self) { group in
                for app in dirty {
                    group.addTask { [system] in (app, await system.children(of: app)) }
                }
                for await (app, children) in group {
                    if let children {
                        nextCache[app] = children
                        retry[app] = nil
                    } else {
                        let delay = min(.seconds(60), retry[app].map { $0.delay * 2 } ?? .seconds(3))
                        retry[app] = Retry(delay: delay, due: now() + delay)
                    }
                }
            }
        }
        previousInput = input
        cache = nextCache

        let next = input.catalog(records: cache.mapValues { $0.map(\.record) }, takenAt: .now)
        owners = next.owners
        var value = next.catalog
        value.notchOverflow = failedNotchFits.last { $0.matches(value, input: input) }?.overflow
        let catalog = publication.current
        await prepareDividers(for: input, catalog: value, fullRead: fullRead)
        guard request.batchSnapshot || catalog.takenAt == .distantPast || catalog.items != value.items || catalog.geometry != value.geometry
                || catalog.hasAccessibility != value.hasAccessibility || catalog.menuBarHidden != value.menuBarHidden
                || catalog.unnamedNotchZoneCount != value.unnamedNotchZoneCount
                || catalog.farDividerMaxX != value.farDividerMaxX || catalog.nearDividerMinX != value.nearDividerMinX
                || catalog.notchOverflow != value.notchOverflow else { return }
        publication.publish(value)
        // A timed-out app can recover without any WindowServer change.
        if !changed && !due.isEmpty { await updateCadence(at: now(), activity: true) }
    }

    func remember(_ failure: FailedNotchFit) {
        // Keep recent geometries across Bartop switches without retaining every
        // width ever published by a changing Menu bar item.
        if failedNotchFits.count == NotchFitStore.capacity { failedNotchFits.removeFirst() }
        failedNotchFits.append(failure)
        fitStore?.save(failedNotchFits)
        var catalog = currentCatalog()
        catalog.notchOverflow = failure.overflow
        publication.publish(catalog)
    }

    func acquireTurn() async {
        if operating { await withCheckedContinuation { waitingForTurn.append($0) } }
        operating = true
    }

    func releaseTurn() {
        if waitingForTurn.isEmpty { operating = false }
        else { waitingForTurn.removeFirst().resume() }
    }

    /// Before starting a move, give up the turn while hidden so an in-place Shelf press
    /// can run in full screen. Once a drag sequence has started (possibly with a shortened
    /// far divider), keep it exclusive through cleanup.
    func waitUntilVisible(batch: UInt64? = nil, beforeMoving: Bool = false) async throws(ItemEngineError) {
        let wasHidden = currentCatalog().menuBarHidden
        if wasHidden { engineLog.notice("waiting for the Menu bar to show") }
        while currentCatalog().menuBarHidden {
            guard system.hasAccessibility() else { throw .needsAccessibility }
            guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
            if let batch, batch != latestBatch { throw .paused(reason: "A newer batch replaced the queued moves.") }
            // Re-read rather than only wait for a wake: on device one snapshot taken while items
            // slid after a drop said "hidden", and nothing else refreshed it, so the engine stalled.
            if beforeMoving { releaseTurn() }
            try? await Task.sleep(for: .milliseconds(500))
            if beforeMoving { await acquireTurn() }
            await refresh(.discovery)
        }
        guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
        if wasHidden, let batch, batch != latestBatch { throw .paused(reason: "A newer batch replaced the queued moves.") }
        guard system.hasAccessibility() else { throw .needsAccessibility }
    }

    public func perform(_ moves: [ItemMove]) async throws(ItemEngineError) {
        let interval = signposter.beginInterval("perform", id: signposter.makeSignpostID())
        defer { signposter.endInterval("perform", interval) }
        latestBatch &+= 1
        let batch = latestBatch
        let submittedWhileHidden = currentCatalog().menuBarHidden
        await acquireTurn()
        defer { releaseTurn() }
        await synchronize()
        if submittedWhileHidden && batch != latestBatch { throw .paused(reason: "A newer batch replaced the queued moves.") }
        if moves.isEmpty && (currentCatalog().menuBarHidden || !currentCatalog().hasAccessibility) { return }
        try await waitUntilVisible(batch: batch, beforeMoving: true)
        do throws(ItemEngineError) {
            // Alignment itself can displace an unmoved Menu bar item across the notch.
            var order = MoveOrder(currentCatalog())
            try await alignDividers(batch: batch, plannedMoves: Set(moves.map(\.key)))
            // Each item leaving the far divider's stack used to shorten and regrow it on its own,
            // reflowing the whole Menu bar per item. Several of them share one shortening.
            let leaving = await keysLeavingTheStack(moves)
            // Parking can displace items already behind the far divider: check them with the batch.
            let leavingSet = Set(moves.filter { $0.region != .offScreen }.map(\.key))
            let hiddenBefore = currentCatalog().items
                .filter { $0.side == .offScreen && $0.zone == .offScreen && !leavingSet.contains($0.key) }.map(\.key)
            let holding = leaving.count > 1 ? try await holdFar(exposing: leaving) : false
            var failure: ItemEngineError?
            deferredParking = moves.count > 1 ? [] : nil
            defer { deferredParking = nil }
            for move in moves {
                do {
                    try await waitUntilVisible(batch: batch)
                    // Drop on the measured window. A speculative resize can change
                    // the very neighbours the move is targeting.
                    let destination = try order.insert(move)
                    try await relocate(move, to: destination, batch: batch)
                } catch {
                    failure = ItemEngineError.moveFailed(move, cause: error)
                    break
                }
                temporaryParking[move.key] = nil
            }
            if holding {
                // Cancellation must not strand the stack on screen.
                let expected = failure == nil ? leaving : []
                let cleanup = Task { () -> ItemEngineError? in
                    do throws(ItemEngineError) {
                        try await self.releaseFar(expectingVisible: expected)
                        return nil
                    } catch { return error }
                }
                if let error = await cleanup.value, failure == nil { failure = error }
            }
            if failure == nil, let parked = deferredParking, !parked.isEmpty {
                deferredParking = nil
                do { try await checkParking(hiddenBefore.filter { !parked.contains($0) } + parked) }
                catch { failure = error }
            }
            if let failure { throw failure }
            try await fitNearDivider(order: order, batch: batch)
        } catch {
            await synchronize(afterBatch: true)
            throw error
        }
    }
}

/// The seam allows synchronous subscription from any executor. Register and deliver the
/// initial value together so a refresh between subscription and first iteration cannot be lost.
private final class CatalogPublication: Sendable {
    private struct State {
        var current = ItemCatalog.empty
        var subscribers: [UUID: AsyncStream<ItemCatalog>.Continuation] = [:]
    }

    private let state = Mutex(State())
    var current: ItemCatalog { state.withLock { $0.current } }

    func updates() -> AsyncStream<ItemCatalog> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
            }
            state.withLock {
                $0.subscribers[id] = continuation
                continuation.yield($0.current)
            }
        }
    }

    func publish(_ value: ItemCatalog) {
        let subscribers = state.withLock {
            $0.current = value
            return $0.subscribers.values
        }
        for subscriber in subscribers { subscriber.yield(value) }
    }

    deinit {
        let subscribers = state.withLock { $0.subscribers.values }
        for subscriber in subscribers { subscriber.finish() }
    }
}

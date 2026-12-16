import AppShell
import Arranger
import BartopStore
import CoreGraphics
import Engine26
import Engine27
import Foundation
import ItemEngine
import ItemIdentity
import ItemImages
import Observation
import OSLog
import SettingsWindow
import Shelf
import Switcher

@MainActor
public final class AppCoordinator {
    typealias OpenStore = @MainActor ([ItemKey], [ItemKey]) async throws -> BartopStore
    typealias MakeSwitcher = @MainActor (@escaping (UUID) -> Void) -> any SwitcherPresenting
    typealias MakeSettings = @MainActor (BartopStore, SpacingPreset, @escaping () -> ItemCatalog) -> any SettingsPresenting

    lazy var reveal = RevealPresentation(shelf: shelf, menu: menu)
    public var onItemChanged: ((ItemKey) -> Void)?
    let bartopEditor: ActiveBartopEditor
    private let alerts: any CoordinatorAlerts
    private var offeredRecovery = false
    private let watchedItems: (any ItemWatching)?
    private let makeSettings: MakeSettings
    private var settingsWindow: (any SettingsPresenting)?
    private var settingsRequested = false
    private var shortcuts = HotkeySettings()
    private var environment = WatchEnvironment()
    /// What the active Bartop shows, for the Shelf, the editor and edits.
    private var arrangement: Arrangement?
    /// Where items physically go, for drift and applies.
    private var arrangedTarget: Arrangement?
    private var arrangementGeometry: MenuBarGeometry?
    private var newItems: Set<ItemKey> = []
    private let engine: any ItemEngine
    private let images: any ItemImageProvider
    private let shelf: any ShelfPresenting
    private let menu: any MenuPresenting
    private let events: any AppEvents
    private let userMoves: UserMoves
    private let notch: NotchTrigger?
    private var openingItems = 0
    /// An item the engine moved out to open. Its menu may still be up; the engine parks it again
    /// once the menu closes. Until then it is not drift, and arranging must leave it alone.
    private var openedOutside: [ItemKey: ContinuousClock.Instant] = [:]
    private var openHoldExpiry: Task<Void, Never>?
    /// A menu left open, or a park that failed, must not block arranging forever.
    var openHoldCap: Duration = .seconds(60)
    private var holdingForOpen: Bool { openingItems > 0 || !openedOutside.isEmpty }

    /// Ends the hold for items parked again (`offScreen`), gone, or past the cap.
    private func endOpenHolds(in catalog: ItemCatalog) {
        guard !openedOutside.isEmpty else { return }
        let now = ContinuousClock.now
        let before = openedOutside.count
        let held = Set(openedOutside.keys)
        openedOutside = openedOutside.filter { key, until in
            now < until && catalog[key].map { $0.zone != .offScreen } ?? false
        }
        for key in held.subtracting(openedOutside.keys) { shelf.itemOpenDidEnd(key) }
        if openedOutside.isEmpty {
            openHoldExpiry?.cancel()
            openHoldExpiry = nil
        }
        if openedOutside.count != before { releaseOpenHold() }
    }

    private func holdOpened(_ key: ItemKey) {
        let until = ContinuousClock.now + openHoldCap
        openedOutside[key] = until
        openHoldExpiry?.cancel()
        // A static Menu bar publishes no catalog, so the cap needs its own clock.
        let latest = openedOutside.values.max() ?? until
        openHoldExpiry = Task { [weak self] in
            try? await Task.sleep(until: latest)
            guard !Task.isCancelled, let self else { return }
            self.endOpenHolds(in: self.catalog)
        }
    }

    /// Set when the arrangement changed while an open held applies back.
    private var changedDuringOpenHold = false

    private func releaseOpenHold() {
        guard !holdingForOpen else { return }
        // Submit the latest arrangement first: a retry queued earlier must not run a stale one.
        let force = changedDuringOpenHold
        changedDuringOpenHold = false
        applier.deferApplies(false)
        // Catch up on anything that changed while applies waited for the open.
        refreshArrangement(force: force)
    }
    private let applier: any BartopApplying
    private let openStore: OpenStore
    private let makeSwitcher: MakeSwitcher
    private let signposter = OSSignposter(logger: coordinatorLog)

    private var store: BartopStore?
    private var snapshot: BartopSnapshot?
    private var catalog = ItemCatalog.empty
    lazy var coexistence = MenuBarManagerMonitor(observeRunningApps: false) { [weak self] in self?.managerChanged($0) }
    private var manager = ManagerState.resumed
    private var bartopHeld = false
    private var askingForAccessibility = true {
        didSet { if oldValue != askingForAccessibility { updateMenu() } }
    }
    private var watchingPermission = false
    private var showShelfAfterGrant = false
    private var switcher: (any SwitcherPresenting)?
    private var lastSwitcherStep: ContinuousClock.Instant?
    private var switcherPreview: SwitcherPreview?
    private var switcherImages: [ItemKey: CGImage] = [:]
    private var switcherImageTask: Task<Void, Never>?
    private var listener: (any SwitcherInputListening)?
    private var switcherModifiersHeld = false
    private var arrowAwaitingModifierEvent = false
    private var modifierTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var storeTask: Task<Void, Never>?
    let bartopActivations = BartopActivations()
    lazy var shortcutContext = { [unowned self] in (snapshot: self.snapshot, store: self.askingForAccessibility ? nil : self.store) }
    lazy var flashShortcutPill = { [unowned self] (id: UUID) in
        self.endSwitcherPreview()
        self.switcher?.handle(.automaticSwitch(id))
    }
    lazy var toggleShortcutShelf = { [unowned self] in self.handle(.toggleShelf) }

    public convenience init(checkForUpdates: (@MainActor () -> Void)? = nil) {
        let engine: any ItemEngine = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? Engine27() : Engine26()
        let images = CaptureImageProvider { await engine.currentCatalog() }
        let watchedItems = WatchedItems(capture: images)
        let editor = ActiveBartopEditor(applicationURL: ActiveBartopEditor.installedApplication)
        let notch = NotchTrigger()
        let mask = MoveMaskController(onBatchStart: notch.cancelPending)
        let shelfPreview = ShelfPreviewHook()
        let events = SystemAppEvents(engineName: String(describing: type(of: engine)))
        self.init(engine: engine, shelf: ShelfController(imageProvider: images, onOpen: { _ in }, onAllowAccessibility: {}),
                  menu: OwnIcon(), events: events,
                  applier: EngineBartopApplier(engine: engine, masking: mask, didPerform: { await watchedItems.suppress() }),
                  bartopEditor: editor, watchedItems: watchedItems, images: images,
                  makeDragObserver: { try MenuBarDragObserver() }, notch: notch,
                  alerts: AppKitCoordinatorAlerts(), checkForUpdates: checkForUpdates,
                  makeSettings: { store, spacing, catalog in
                      let settings = CoordinatorSettings(store: store, registry: events.hotkeyRegistry, spacing: spacing,
                                                         catalog: catalog, editor: editor, images: images)
                      settings.onPreviewShelf = { shelfPreview.show?() }
                      return SettingsWindowController(environment: settings)
                  },
                  openStore: { try await BartopStore.open(visible: $0, behindNotch: $1) },
                  makeSwitcher: { SwitcherController(bartops: [], activeID: nil, onCommit: $0) })
        shelfPreview.show = { [weak self] in self?.previewShelf() }
    }

    init(engine: any ItemEngine, shelf: any ShelfPresenting, menu: any MenuPresenting, events: any AppEvents,
         applier: any BartopApplying, applicationURL: @escaping ActiveBartopEditor.ApplicationURL = { _ in nil },
         bartopEditor: ActiveBartopEditor? = nil, watchedItems: (any ItemWatching)? = nil,
         images: any ItemImageProvider = AppIconProvider(),
         makeDragObserver: UserMoves.MakeObserver? = nil, notch: NotchTrigger? = nil, alerts: any CoordinatorAlerts,
         checkForUpdates: (@MainActor () -> Void)? = nil, makeSettings: @escaping MakeSettings,
         openStore: @escaping OpenStore, makeSwitcher: @escaping MakeSwitcher) {
        self.bartopEditor = bartopEditor ?? ActiveBartopEditor(applicationURL: applicationURL)
        self.alerts = alerts
        menu.checkForUpdates = checkForUpdates
        self.watchedItems = watchedItems
        self.makeSettings = makeSettings
        self.engine = engine
        self.images = images
        self.shelf = shelf
        self.menu = menu
        self.events = events
        self.userMoves = UserMoves(engine: engine, makeObserver: makeDragObserver, invalidate: applier.invalidate)
        self.notch = notch
        self.applier = applier
        self.openStore = openStore
        self.makeSwitcher = makeSwitcher
    }

    public func start() {
        guard catalogTask == nil else { return }
        notch?.suppressed = { [weak self] in
            guard let self else { return true }
            return catalog.menuBarHidden || userMoves.isEditing || openingItems > 0 || applier.suppressesNotch(at: .now)
        }
        notch?.island = { [weak shelf] in
            guard let shelf, shelf.isVisible else { return .closed }
            guard let target = shelf.hoverTarget else { return .protected }
            return .visible(id: target.id, frame: target.frame)
        }
        notch?.open = { [weak self] in self?.showShelf(on: $0) }
        notch?.close = { [weak shelf] in shelf?.dismissAfterHover() }
        userMoves.resumeApplying = { [weak self] in self?.refreshArrangement(force: true) }
        watchedItems?.onItemChanged = { [weak self] key in self?.watchedItemChanged(key) }
        shelf.onEdit = { [weak self] key, placement, index in
            self?.edit(BartopEdit(key, to: placement, at: index))
        }
        shelf.onToggleWatching = { [weak self] key in self?.toggleWatching(key) }
        applier.observeHeld { [weak self] held in
            guard let self, bartopHeld != held else { return }
            bartopHeld = held
            updateMenu()
        }
        menu.onResume = { [weak self] in
            guard let self else { return }
            if manager == .pausedForOrderChanges { coexistence.resumeAfterOrderChanges() }
            if manager == .resumed { applier.resumeHeld() }
        }
        menu.onShowSettings = { [weak self] in self?.showSettings() }
        shelf.onOpen = { [weak self] item in Task { await self?.open(item) } }
        shelf.onAllowAccessibility = { [weak self] in self?.allowAccessibility() }
        menu.onShowShelf = { [weak self] in self?.showShelf() }
        menu.onEditBartop = { [weak self] in self?.editBartop() }
        menu.onSelectBartop = { [weak self] id in self?.activate(id) }
        switcher = makeSwitcher { [weak self] id in
            self?.endSwitcherPreview()
            self?.activate(id)
        }
        updateMenu()
        events.start(hotkey: { [weak self] in self?.handle($0) },
                     managerChanged: { [weak self] in self?.coexistence.updateManagerState($0) },
                     accessibilityChanged: { [weak self] in self?.permissionChanged($0) },
                     environmentChanged: { [weak self] environment in
                         guard let self else { return }
                         self.environment = environment
                         self.environment.menuBarHidden = catalog.menuBarHidden
                         updateWatcher()
                     })
        let updates = engine.catalogUpdates()
        catalogTask = Task { [weak self] in
            for await value in updates {
                guard !Task.isCancelled else { return }
                await self?.receive(value)
            }
        }
    }

    isolated deinit {
        notch?.setMode(.hotkeyOnly)
        userMoves.stop()
        applier.invalidate()
        catalogTask?.cancel()
        storeTask?.cancel()
        modifierTask?.cancel()
        switcherImageTask?.cancel()
        listener?.stop()
    }

    private func receive(_ value: ItemCatalog) async {
        // Both engines can publish .empty before they have measured the Menu bar.
        guard value != .empty else { return }
        let regainedAccess = askingForAccessibility && value.hasAccessibility
        let becameVisible = catalog.menuBarHidden && !value.menuBarHidden
        applier.menuBarChanged(from: catalog, to: value)
        observeOrder(in: value, snapshot: snapshot, capabilities: engine.capabilities, applier: applier, editing: userMoves.isEditing)
        catalog = value
        endOpenHolds(in: value)
        if value.menuBarHidden { notch?.cancelPending() }
        reveal.update(value)
        environment.menuBarHidden = value.menuBarHidden
        askingForAccessibility = !value.hasAccessibility
        updateWatcher()
        updateListener()
        updateSwitcherCatalog()
        if askingForAccessibility {
            applier.invalidate()
            refreshArrangement()
            if !events.hasCompletedFirstLaunch, value.geometry != nil {
                showShelf()
                events.hasCompletedFirstLaunch = true
            }
            return
        }

        if !events.hasCompletedFirstLaunch { events.hasCompletedFirstLaunch = true }
        endPermissionWatch()
        if store == nil {
            let running = value.items.filter(\.isRunning)
            do {
                let store = try await openStore(running.filter { $0.zone == .visible }.map(\.key),
                                                running.filter { $0.zone != .visible }.map(\.key))
                self.store = store
                let changes = await store.changes()
                storeTask = Task { [weak self] in
                    for await snapshot in changes {
                        guard !Task.isCancelled else { return }
                        await self?.receive(snapshot)
                    }
                }
            } catch {
                coordinatorLog.error("Opening BartopStore: \(String(describing: error))")
            }
        } else {
            await reconcileItems(force: regainedAccess || becameVisible)
        }
    }

    private func receive(_ snapshot: BartopSnapshot) async {
        let previous = self.snapshot
        self.snapshot = snapshot
        await userMoves.received(snapshot, in: store)
        let bindings = HotkeySettings(settings: snapshot.settings)
        if bindings != shortcuts {
            if bindings.switcherModifiers != shortcuts.switcherModifiers {
                switcher?.handle(.escape)
                modifiersChanged(held: false)
            }
            shortcuts = bindings
            events.updateHotkeys(bindings)
        }
        let preferences = ShelfPreferences(settings: snapshot.settings)
        notch?.setMode(preferences.opening)
        shelf.settings = ShelfSettings(isPinned: preferences.isPinned,
                                      staysVisibleWhileMenuOpen: preferences.staysVisibleWhileMenuOpen,
                                      openingAnimation: IslandMotion(rawValue: preferences.openingAnimation) ?? .liquid)
        updateMenu()
        if previous?.activeBartop.id != snapshot.activeBartop.id ||
            previous?.settings.bartops.map(\.id) != snapshot.settings.bartops.map(\.id) {
            endSwitcherPreview()
        }
        refreshSwitcherImages()
        updateSwitcher()
        let watched = snapshot.watchedItems
        reveal.update(snapshot, watched: watched)
        shelf.watchedItems = watched
        if previous?.watchedItems.isEmpty != watched.isEmpty {
            events.watchScreenRecording(!watched.isEmpty) { [weak self] in self?.updateWatcher() }
        }
        updateWatcher()
        if let id = snapshot.recoveryID {
            applier.invalidate()
            // A newer BarFlow's file stays read-only: it is synced, and replacing it here would
            // overwrite the settings of the Mac that wrote it. Offer recovery for damaged files only.
            if !offeredRecovery, let store, case .unreadable = snapshot.fileStatus {
                await offerRecovery(in: store, id: id, status: snapshot.fileStatus)
            }
        } else {
            offeredRecovery = false
        }
        await reconcileItems(force: previous?.arrangedBartop != snapshot.arrangedBartop || previous?.fileStatus != snapshot.fileStatus)
        if settingsRequested { showSettings() }
    }

    private func offerRecovery(in store: BartopStore, id: UUID, status: SettingsFileStatus) async {
        let latest: SettingsBackup?
        do { latest = try await store.backups().first(where: \.canRestore) }
        catch {
            coordinatorLog.error("Reading settings backups: \(String(describing: error))")
            latest = nil
        }
        guard await store.snapshot.recoveryID == id else { return }
        offeredRecovery = true
        do {
            switch alerts.recoveryChoice(for: status, latest: latest) {
            case .restoreLatest:
                if let latest { try await store.restore(latest) }
            case .startFresh:
                let running = catalog.items.filter(\.isRunning)
                try await store.startFresh(recovering: id, visible: running.filter { $0.zone == .visible }.map(\.key),
                                           behindNotch: running.filter { $0.zone != .visible }.map(\.key))
            case .quit:
                alerts.quit()
            }
        } catch { alerts.recoveryFailed(error) }
    }

    private func reconcileItems(force: Bool) async {
        guard let snapshot, !askingForAccessibility else { refreshArrangement(); return }
        let running = catalog.items.filter(\.isRunning).map(\.key)
        newItems.formIntersection(running)
        let known = snapshot.settings.bartops.map { Set($0.menuBar + $0.shelf + $0.hidden) }
        let missing = running.filter { key in known.contains { !$0.contains(key) } }
        newItems.formUnion(missing.filter { key in !key.isLocked && !known.contains { $0.contains(key) } })
        if !missing.isEmpty, snapshot.fileStatus == .writable, let store {
            do {
                try await store.discover(missing)
                // Apply the published snapshot. Discovery can change the vote of Linked items.
                return
            } catch { coordinatorLog.error("Discovering Menu bar items: \(String(describing: error))") }
        }
        refreshArrangement(force: force)
    }

    private func refreshArrangement(force: Bool = false) {
        guard let snapshot, !askingForAccessibility else {
            bartopEditor.clear()
            shelf.updateEditor(nil)
            arrangement = nil
            arrangedTarget = nil
            let count = catalog.hasAccessibility ? catalog.items.filter { $0.zone == .notchZone }.count : catalog.unnamedNotchZoneCount
            let anonymous = ItemCatalog(items: [], takenAt: catalog.takenAt, menuBarHidden: catalog.menuBarHidden,
                                        geometry: catalog.geometry, hasAccessibility: !askingForAccessibility,
                                        unnamedNotchZoneCount: count)
            shelf.update(anonymous, menuBar: [], shelf: [], hidden: [], doesntFit: [], newItems: [])
            return
        }
        let target = snapshot.arrangement(in: catalog, capabilities: engine.capabilities)
        let shown = snapshot.shownArrangement(in: catalog, capabilities: engine.capabilities)
        let changed = arrangedTarget != target || arrangementGeometry != catalog.geometry
        arrangementGeometry = catalog.geometry
        arrangedTarget = target
        arrangement = shown
        bartopEditor.update(snapshot, catalog: catalog, arrangement: shown, store: store)
        shelf.updateEditor(bartopEditor.islandEditor)
        shelf.update(catalog, menuBar: shown.layout.menuBar, shelf: shown.layout.shelf, hidden: shown.layout.hidden,
                     doesntFit: shown.doesntFit, newItems: newItems)
        if showShelfAfterGrant {
            showShelfAfterGrant = false
            showShelf()
        }
        // An open of an off-screen item exposes the whole stack for a moment. That frame is the
        // open's own doing, not drift: re-parking it masked the Menu bar mid-open (Caffeine).
        if holdingForOpen, changed || force { changedDuringOpenHold = true }
        guard !userMoves.isEditing, !holdingForOpen else { return }
        // A drifted bar goes to the applier too; it waits before re-applying (see `driftDelay`).
        let drifted = !changed && !force && !Arranger.plan(from: catalog, to: target).isEmpty
        if snapshot.fileStatus == .writable, manager == .resumed, !catalog.menuBarHidden, changed || force || drifted || bartopHeld {
            applier.apply(snapshot, catalog: catalog, capabilities: engine.capabilities)
        }
    }

    private func updateWatcher() {
        let watched = snapshot?.watchedItems ?? []
        let keys: Set<ItemKey>
        if !askingForAccessibility, !watched.isEmpty, events.screenRecording {
            keys = watched.filter { key in
                guard let item = catalog[key] else { return false }
                return item.isRunning && item.zone == .notchZone
            }
        } else {
            keys = []
        }
        watchedItems?.update(keys: keys, environment: environment)
    }

    private func toggleWatching(_ key: ItemKey) {
        guard let store, let snapshot, snapshot.fileStatus == .writable, !askingForAccessibility,
              catalog[key]?.isRunning == true else { return }
        guard events.screenRecording else {
            alerts.explainScreenRecording()
            return
        }
        Task {
            do { try await store.toggleWatching(key, in: snapshot.activeBartop.id) }
            catch { coordinatorLog.error("Watching Menu bar item: \(String(describing: error))") }
        }
    }

    private func managerChanged(_ state: ManagerState) {
        guard manager != state else { return }
        manager = state
        userMoves.observe(catalog, enabled: !askingForAccessibility && manager == .resumed && engine.capabilities.canReorder)
        updateMenu()
        if state == .resumed { refreshArrangement(force: true) }
        else { applier.invalidate() }
    }

    /// Returns true when BarFlow handled the reopen by showing Settings.
    @discardableResult
    public func handleReopen() -> Bool { reveal.handleReopen(openSettings: showSettings) }

    private func showSettings() {
        guard let store, let snapshot else {
            settingsRequested = true
            showShelf()
            return
        }
        settingsRequested = false
        if settingsWindow == nil {
            settingsWindow = makeSettings(store, snapshot.macState.spacing, { [weak self] in self?.catalog ?? .empty })
        }
        settingsWindow?.show()
    }

    private func edit(_ edit: BartopEdit) {
        guard let store, let arrangement, let bartop = snapshot?.activeBartop,
              !askingForAccessibility, catalog[edit.key]?.isRunning == true, !edit.key.isLocked || edit.placement == .menuBar
        else { return }
        // The editor indexes displayed rows. Overflow and Linked items can be displayed in a
        // different row from their saved placement, and absent items retain their positions.
        let row = edit.placement == .menuBar ? arrangement.layout.menuBar : arrangement.layout.shelf
        let saved = Set(edit.placement == .menuBar ? bartop.menuBar : bartop.shelf)
        let remaining = row.filter { $0 != edit.key }
        let index = remaining.prefix(max(0, edit.index)).filter(saved.contains).count
        let present = Set(remaining).intersection(saved)
        Task {
            do { try await store.move(edit, in: bartop.id, at: index, present: present) }
            catch { coordinatorLog.error("Editing Bartop (\(edit.description)): \(String(describing: error))") }
        }
    }

    private func updateMenu() {
        menu.update(bartops: snapshot?.settings.bartops ?? [], activeID: snapshot?.activeBartop.id,
                    manager: manager, heldReason: applier.heldReason, needsAccessibility: askingForAccessibility, shortcuts: shortcuts)
    }

    private func updateSwitcher() {
        switcher?.update(bartops: snapshot?.settings.bartops ?? [], activeID: snapshot?.activeBartop.id,
                         itemImages: switcherImages)
    }

    private func updateSwitcherCatalog() {
        if askingForAccessibility { endSwitcherPreview() }
        let previousCount = switcherImages.count
        refreshSwitcherImages()
        // Remove stopped items immediately, even while the next pictures are loading.
        if previousCount != switcherImages.count { updateSwitcher() }
    }

    private func endSwitcherPreview() {
        lastSwitcherStep = nil
        switcherPreview = nil
        switcherImageTask?.cancel()
        switcherImageTask = nil
    }

    private func expireTimedPreview() {
        // A step without a modifier event uses SwitcherSession's 700 ms fallback.
        if let step = lastSwitcherStep, !switcherModifiersHeld, .now >= step + .milliseconds(700) {
            endSwitcherPreview()
        }
    }

    private func refreshSwitcherImages() {
        expireTimedPreview()
        guard lastSwitcherStep != nil || !switcherImages.isEmpty else { return }
        let preview = SwitcherPreview(bartops: snapshot?.settings.bartops ?? [],
                                      catalog: askingForAccessibility ? .empty : catalog)
        guard preview != switcherPreview else { return }
        switcherImages = switcherImages.filter { preview.items[$0.key] != nil }
        guard lastSwitcherStep != nil else { return }
        // Only a completed batch describes the pictures currently in the cache.
        let previous = switcherImageTask == nil ? switcherPreview : nil
        switcherImageTask?.cancel()
        switcherImageTask = nil
        switcherPreview = preview
        guard !preview.items.isEmpty else { return }
        switcherImageTask = Task { [weak self, images, switcherImages] in
            guard !Task.isCancelled else { return }
            let pictures = await preview.load(from: images, previous: previous, cached: switcherImages)
            guard !Task.isCancelled, let self else { return }
            self.switcherImages = pictures
            switcherImageTask = nil
            updateSwitcher()
        }
    }

    private func activate(_ id: UUID) {
        guard !askingForAccessibility, let store else {
            showShelf()
            return
        }
        let activation = bartopActivations.submit(.bartop(id), to: store)
        Task { [weak self] in
            do { try await activation.value }
            catch {
                coordinatorLog.error("Activating Bartop: \(String(describing: error))")
                self?.updateSwitcher()
            }
        }
    }

    private func editBartop() {
        guard let geometry = catalog.geometry else { return }
        shelf.showEditing(on: geometry)
    }

    /// Plays the opening animation on the real Shelf, closing it first if it is open.
    func previewShelf() {
        guard shelf.isVisible else { return showShelf() }
        shelf.hide()
        Task { @MainActor [weak self] in
            // Let the closing animation finish so the opening starts from nothing.
            try? await Task.sleep(for: .milliseconds(350))
            self?.showShelf()
        }
    }

    private func showShelf(on display: MenuBarGeometry? = nil) {
        reveal.dismissPeek()
        guard !shelf.isVisible, let geometry = display ?? catalog.geometry else { return }
        let interval = signposter.beginInterval("Shelf open", id: signposter.makeSignpostID())
        shelf.show(on: geometry)
        signposter.endInterval("Shelf open", interval)
    }

    private func open(_ item: MenuBarItem) async {
        guard allowShelfOpen(catalog[item.key] ?? item, paused: manager != .resumed || bartopHeld,
                             shelf: shelf) else { return }
        let interval = signposter.beginInterval("item open", id: signposter.makeSignpostID())
        openingItems += 1
        applier.deferApplies(true)
        defer {
            openingItems -= 1
            signposter.endInterval("item open", interval)
            releaseOpenHold()
        }
        do {
            let result = try await engine.open(item.key)
            if result.path == .movedFirst { holdOpened(item.key) } else { shelf.itemOpenDidEnd(item.key) }
            itemDidOpen(item.key)
        } catch .needsAccessibility {
            permissionChanged(false)
            showShelf()
        } catch {
            coordinatorLog.error("Opening Menu bar item \(item.key.description, privacy: .public): \(String(describing: error), privacy: .public)")
            shelf.itemMenuDidClose()
        }
    }

    private func handle(_ action: HotkeyAction) {
        switch action {
        case .toggleShelf:
            reveal.dismissPeek()
            if shelf.isVisible {
                shelf.hide()
                endPermissionWatch()
            } else {
                showShelf()
            }
        case .previousBartop, .nextBartop:
            guard !askingForAccessibility else {
                showShelf()
                return
            }
            let direction: SwitcherSession.Direction = action == .previousBartop ? .previous : .next
            // Carbon and the tap deliver independently. A step before the first flags event uses
            // the timed fallback. An arriving hold takes it over and a release commits as usual.
            arrowAwaitingModifierEvent = !switcherModifiersHeld && listener != nil
            switcher?.handle(switcherModifiersHeld ? .arrow(direction) : .swipe(direction))
            expireTimedPreview()
            lastSwitcherStep = .now
            refreshSwitcherImages()
        case .switchToBartop(let number):
            guard !askingForAccessibility else {
                showShelf()
                return
            }
            // The registered shortcut itself confirms the chord for this immediate selection.
            endSwitcherPreview()
            if !switcherModifiersHeld { switcher?.handle(.modifiersChanged(held: true)) }
            bartopActivations.select(number, using: switcher, settings: snapshot?.settings, activate: activate)
            if !switcherModifiersHeld { switcher?.handle(.modifiersChanged(held: false)) }
        }
    }

    private func modifiersChanged(held: Bool) {
        // The first event after the shortcut can already be the release (e.g. the tap
        // started mid-chord). End that confirmed hold even if its key-down was missed.
        if arrowAwaitingModifierEvent && !held { switcher?.handle(.modifiersChanged(held: true)) }
        arrowAwaitingModifierEvent = false
        expireTimedPreview()
        switcherModifiersHeld = held
        if !held { endSwitcherPreview() }
        switcher?.handle(.modifiersChanged(held: held))
    }

    private func updateListener() {
        userMoves.observe(catalog, enabled: !askingForAccessibility && manager == .resumed && engine.capabilities.canReorder)
        if askingForAccessibility {
            guard listener != nil else { return }
            modifierTask?.cancel()
            listener?.stop()
            listener = nil
            switcher?.handle(.escape)
            modifiersChanged(held: false)
        } else if listener == nil {
            do {
                let listener = try events.modifierListener()
                self.listener = listener
                modifierTask = Task { [weak self, events = listener.events] in
                    for await event in events {
                        guard !Task.isCancelled else { return }
                        guard let self else { return }
                        modifiersChanged(held: event.holds(shortcuts.switcherModifiers))
                    }
                }
            } catch {
                coordinatorLog.error("Listening for Bartop switcher modifiers: \(String(describing: error))")
            }
        }
    }

    private func allowAccessibility() {
        guard askingForAccessibility, shelf.isVisible else { return }
        showShelfAfterGrant = true
        events.requestAccessibility()
        guard !watchingPermission else { return }
        watchingPermission = true
        events.watchPermission(true)
        observePermissionCard()
    }

    private func observePermissionCard() {
        guard watchingPermission else { return }
        // Escape, outside clicks and Space changes can dismiss the Shelf without a coordinator action.
        let visible = withObservationTracking { shelf.isVisible } onChange: { [weak self] in
            Task { @MainActor in self?.observePermissionCard() }
        }
        if !visible { endPermissionWatch() }
    }

    private func endPermissionWatch() {
        guard watchingPermission else { return }
        watchingPermission = false
        events.watchPermission(false)
    }

    private func permissionChanged(_ granted: Bool) {
        guard catalog != .empty else { return }
        if granted { endPermissionWatch() }
        // Only a named engine snapshot can seed Main. A probe cannot supply item identity or geometry.
        if !granted { applier.invalidate() }
        askingForAccessibility = !granted || !catalog.hasAccessibility
        updateWatcher()
        updateListener()
        updateSwitcherCatalog()
        refreshArrangement()
    }
}

private extension BartopStore {
    func move(_ edit: BartopEdit, in bartopID: UUID, at index: Int, present: Set<ItemKey>) throws {
        // A switch or external reload may have replaced the editor's Bartop.
        guard snapshot.activeBartop.id == bartopID else { return }
        try move(edit.key, to: edit.placement, at: index, present: present)
    }
}

private extension BartopSnapshot {
    var watchedItems: Set<ItemKey> { fileStatus == .writable ? activeBartop.watchedItems : [] }
}

extension BartopApplying {
    /// Includes unmasked batches and the tail of the final synthesized drag.
    func suppressesNotch(at now: ContinuousClock.Instant) -> Bool {
        isApplying || lastApplyEnded.map { now - $0 < .milliseconds(250) } == true
    }
}

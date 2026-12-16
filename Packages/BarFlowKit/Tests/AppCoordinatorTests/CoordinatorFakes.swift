import AppShell
import BartopStore
import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import Observation
import Shelf
import Switcher
import Synchronization
import Testing
@testable import AppCoordinator

final class FakeEngine: NotchFitting {
    @MainActor var onPrepare: (@MainActor ([ItemMove], Set<ItemKey>, [ItemKey], ItemCatalog) -> ItemCatalog)?
    @MainActor private(set) var remembered: NotchOverflow?

    @MainActor func prepareNotch(overflow: [ItemMove], shelf: Set<ItemKey>, menuBar: [ItemKey],
                                 in catalog: ItemCatalog) async throws(ItemEngineError) -> ItemCatalog {
        onPrepare?(overflow, shelf, menuBar, catalog) ?? catalog
    }

    @MainActor func rememberOpenGap(shelf: Set<ItemKey>, menuBar: [ItemKey], in catalog: ItemCatalog) async -> ItemCatalog {
        var row = catalog
        remembered = NotchOverflow(gap: 118, keys: shelf, menuBar: menuBar)
        row.notchOverflow = remembered
        publish(row)
        return row
    }

    let capabilities = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true)
    let updates = AsyncStream<ItemCatalog>.makeStream()
    let opened = Mutex<[ItemKey]>([])
    let openError = Mutex<ItemEngineError?>(nil)
    func catalogUpdates() -> AsyncStream<ItemCatalog> { updates.stream }
    let latest = Mutex(ItemCatalog.empty)
    func publish(_ catalog: ItemCatalog) {
        latest.withLock { $0 = catalog }
        updates.continuation.yield(catalog)
    }
    func currentCatalog() async -> ItemCatalog { latest.withLock { $0 } }
    @MainActor var onRefresh: (@MainActor () async -> ItemCatalog)?
    @MainActor func refreshNow() async -> ItemCatalog {
        if let onRefresh { return await onRefresh() }
        return await currentCatalog()
    }
    /// Runs inside `open`, like Engine26 exposing the off-screen stack while it opens an item.
    let duringOpen = Mutex<(@Sendable () async -> Void)?>(nil)
    let openPath = Mutex(OpenResult.Path.inPlace)
    func open(_ key: ItemKey) async throws(ItemEngineError) -> OpenResult {
        let error = openError.withLock { $0 }
        opened.withLock { $0.append(key) }
        if let duringOpen = duringOpen.withLock({ $0 }) { await duringOpen() }
        if let error { throw error }
        return OpenResult(path: openPath.withLock { $0 }, duration: .zero)
    }
    @MainActor var batches: [[ItemMove]] = []
    @MainActor var batchError: ItemEngineError?
    @MainActor var onPerform: (@MainActor () -> Void)?
    @MainActor var holdNextBatch = false
    @MainActor private(set) var releaseBatch: CheckedContinuation<Void, Never>?
    @MainActor func perform(_ moves: [ItemMove]) async throws(ItemEngineError) {
        #expect(releaseBatch == nil)
        onPerform?()
        batches.append(moves)
        if holdNextBatch {
            holdNextBatch = false
            await withCheckedContinuation { releaseBatch = $0 }
            releaseBatch = nil
        }
        if let batchError { throw batchError }
    }
}

@MainActor @Observable
final class FakeShelf: ShelfPresenting {
    var revealed: Set<ItemKey> = []
    var peekKey: ItemKey?
    var peekPresentations: [ItemKey] = []
    var onShelfOpened: (() -> Void)?
    func showPeek(for item: MenuBarItem, on geometry: MenuBarGeometry) {
        peekKey = item.key
        isVisible = true
        peekPresentations.append(item.key)
    }
    var watchedItems: Set<ItemKey> = []
    var onToggleWatching: ((ItemKey) -> Void)?
    var onOpen: (MenuBarItem) -> Void = { _ in }
    var onAllowAccessibility: () -> Void = {}
    var isVisible = false
    var failedOpens = 0
    var presentations = 0
    var catalog = ItemCatalog.empty
    var settings = ShelfSettings()
    var onEdit: ((ItemKey, Placement, Int) -> Void)?
    var menuBar: [ItemKey] = []
    var keys: [ItemKey] = []
    var hidden: Set<ItemKey> = []
    var doesntFit: Set<ItemKey> = []
    var newItems: Set<ItemKey> = []
    var items: [MenuBarItem] { keys.compactMap { catalog[$0] } }
    func update(_ catalog: ItemCatalog, menuBar: [ItemKey], shelf: [ItemKey], hidden: Set<ItemKey>,
                doesntFit: Set<ItemKey>, newItems: Set<ItemKey>) {
        self.catalog = catalog
        self.menuBar = menuBar
        keys = shelf
        self.hidden = hidden
        self.doesntFit = doesntFit
        self.newItems = newItems
    }
    func show(on geometry: MenuBarGeometry) {
        isVisible = true
        presentations += 1
        peekKey = nil
        onShelfOpened?()
    }
    var editor: IslandEditor?
    func updateEditor(_ editor: IslandEditor?) { self.editor = editor }
    var editingPresentations = 0
    func showEditing(on geometry: MenuBarGeometry) {
        isVisible = true
        editingPresentations += 1
        peekKey = nil
        onShelfOpened?()
    }
    func hide() {
        isVisible = false
        peekKey = nil
    }
    func itemMenuDidClose() { failedOpens += 1 }
    var endedOpens: [ItemKey] = []
    func itemOpenDidEnd(_ key: ItemKey) { endedOpens.append(key) }
}

@MainActor
final class FakeMenu: MenuPresenting {
    var checkForUpdates: (@MainActor () -> Void)?
    var onResume: () -> Void = {}
    var onShowSettings: () -> Void = {}
    var onShowShelf: () -> Void = {}
    var onEditBartop: () -> Void = {}
    var onSelectBartop: (UUID) -> Void = { _ in }
    var iconVisible = true
    var badgeCount = 0
    func updateIcon(isVisible: Bool, badgeCount: Int) {
        iconVisible = isVisible
        self.badgeCount = isVisible ? badgeCount : 0
    }
    var manager = ManagerState.resumed
    var activeID: UUID?
    var needsAccessibility = false
    func update(bartops: [Bartop], activeID: UUID?, manager: ManagerState, heldReason: String?, needsAccessibility: Bool, shortcuts: HotkeySettings) {
        self.activeID = activeID
        self.manager = manager
        self.needsAccessibility = needsAccessibility
    }
}

final class FakeListener: SwitcherInputListening {
    let input = AsyncStream<SwitcherInputEvent>.makeStream()
    var events: AsyncStream<SwitcherInputEvent> { input.stream }
    func stop() { input.continuation.finish() }
}

@MainActor
final class FakeEvents: AppEvents {
    var screenRecording = false
    var recordingChanged: (@MainActor () -> Void)?
    var environmentChanged: (@MainActor (ItemWatchEnvironment) -> Void)?
    func watchScreenRecording(_ watching: Bool, changed: @escaping @MainActor () -> Void) {
        recordingChanged = watching ? changed : nil
    }
    var bindings: [HotkeySettings] = []
    func updateHotkeys(_ settings: HotkeySettings) { bindings.append(settings) }
    var hasCompletedFirstLaunch = false
    var pressed: @MainActor (HotkeyAction) -> Void = { _ in }
    var manager: @MainActor (ManagerState) -> Void = { _ in }
    var grant: @MainActor (Bool) -> Void = { _ in }
    var requests = 0
    var watchChanges: [Bool] = []
    var listeners: [FakeListener] = []
    func start(hotkey: @escaping @MainActor (HotkeyAction) -> Void, managerChanged: @escaping @MainActor (ManagerState) -> Void,
               accessibilityChanged: @escaping @MainActor (Bool) -> Void,
               environmentChanged: @escaping @MainActor (ItemWatchEnvironment) -> Void) {
        self.environmentChanged = environmentChanged
        pressed = hotkey
        manager = managerChanged
        grant = accessibilityChanged
    }
    func requestAccessibility() { requests += 1 }
    func watchPermission(_ watching: Bool) { watchChanges.append(watching) }
    func modifierListener() throws -> any SwitcherInputListening {
        let listener = FakeListener()
        listeners.append(listener)
        return listener
    }
}

@MainActor
final class FakeSwitcherImages: SwitcherImageProvider {
    private(set) var requests: [MenuBarItem] = []
    let picture = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    var holdNext = false
    private(set) var release: CheckedContinuation<Void, Never>?
    private(set) var cancelled: [ItemKey] = []

    func image(for item: MenuBarItem) async -> SwitcherItemImage? {
        requests.append(item)
        if holdNext {
            holdNext = false
            await withCheckedContinuation { release = $0 }
            release = nil
        }
        if Task.isCancelled { cancelled.append(item.key) }
        return SwitcherItemImage(image: picture, source: .appIcon)
    }
}

@MainActor
final class WindowlessSwitcher: SwitcherPresenting {
    var commit: (UUID) -> Void = { _ in }
    var session = SwitcherSession(bartopIDs: [], activeID: nil)
    var effects: [SwitcherSession.Effect] = []
    var chordHeld = false
    private(set) var itemImages: [ItemKey: CGImage] = [:]
    func update(bartops: [Bartop], activeID: UUID?, itemImages: [ItemKey: CGImage]) {
        self.itemImages = itemImages
        effects += session.update(bartopIDs: bartops.map(\.id), activeID: activeID)
    }
    func handle(_ input: SwitcherSession.Input) {
        if case .modifiersChanged(let held) = input { chordHeld = held }
        let result = session.handle(input, at: .now)
        effects += result
        for case .commit(let id) in result { commit(id) }
    }
}

@MainActor
final class RecordingApplier: BartopApplying {
    private(set) var invalidations = 0
    func invalidate() { invalidations += 1 }
    var snapshots: [BartopSnapshot] = []
    func apply(_ snapshot: BartopSnapshot, catalog: ItemCatalog, capabilities: EngineCapabilities) {
        snapshots.append(snapshot)
    }
}

final class MemoryFiles: BartopFiles {
    let directory = URL(filePath: "/in-memory/BarFlow", directoryHint: .isDirectory)
    private let data = Mutex<[URL: Data]>([:])
    private let changed = Mutex<(@Sendable () -> Void)?>(nil)
    func read(_ url: URL) throws -> Data? { data.withLock { $0[url] } }
    func writeMacState(_ bytes: Data, to url: URL) throws { data.withLock { $0[url] = bytes } }
    func readBackup(_ url: URL) throws -> BackupContents? {
        try read(url).map { BackupContents(data: $0, date: Date(timeIntervalSince1970: 0)) }
    }
    func replaceSettings(at url: URL, expecting previous: Data?, with bytes: Data, backupDate: Date) throws {
        try data.withLock {
            guard $0[url] == previous else { throw BartopFileError.changedOnDisk }
            $0[url] = bytes
        }
    }
    func moveSettings(from source: URL, to destination: URL) throws { Issue.record("Unexpected settings move") }
    func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) throws -> @Sendable () -> Void {
        changed.withLock { $0 = onChange }
        return { [weak self] in self?.changed.withLock { $0 = nil } }
    }
    func externalEdit(_ settings: SettingsFile) throws {
        let bytes = try settings.encoded()
        data.withLock { $0[directory.appending(path: "Settings.json")] = bytes }
        changed.withLock { $0 }?()
    }
}


@MainActor
final class WindowlessSettings: SettingsPresenting {
    var presentations = 0
    func show() { presentations += 1 }
}

@MainActor
final class FakeWatcher: ItemWatching {
    var onItemChanged: (ItemKey) -> Void = { _ in }
    var keys: Set<ItemKey> = []
    var environment = ItemWatchEnvironment()
    var suppressions = 0

    func update(keys: Set<ItemKey>, environment: ItemWatchEnvironment) {
        self.keys = keys
        self.environment = environment
    }
    func suppress() async { suppressions += 1 }
}

@MainActor
final class FakeAlerts: CoordinatorAlerts {
    var choice = RecoveryChoice.quit
    var offered: [SettingsFileStatus] = []
    var latest: SettingsBackup?
    var errors: [any Error] = []
    var quits = 0
    var explanations = 0

    func recoveryChoice(for status: SettingsFileStatus, latest: SettingsBackup?) -> RecoveryChoice {
        offered.append(status)
        self.latest = latest
        return choice
    }

    func recoveryFailed(_ error: any Error) { errors.append(error) }
    func explainScreenRecording() { explanations += 1 }
    func quit() { quits += 1 }
}

@MainActor
final class FakeDragObserver: MenuBarDragObserving {
    private let input = AsyncStream<MenuBarDragEvent>.makeStream()
    var events: AsyncStream<MenuBarDragEvent> { input.stream }
    private(set) var stopped = false

    func send(_ event: MenuBarDragEvent) { input.continuation.yield(event) }
    func stop() { stopped = true; input.continuation.finish() }
}

@MainActor
final class DragRecordingApplier: BartopApplying {
    private(set) var invalidations = 0
    private(set) var applied: [Bartop] = []

    func invalidate() { invalidations += 1 }
    func apply(_ snapshot: BartopSnapshot, catalog: ItemCatalog, capabilities: EngineCapabilities) {
        applied.append(snapshot.activeBartop)
    }
}

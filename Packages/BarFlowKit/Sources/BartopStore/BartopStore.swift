import Foundation
import ItemIdentity

public enum SettingsFileStatus: Equatable, Sendable {
    case writable
    case newerSchema(Int)
    case unreadable(String)
}

public enum BartopStoreError: Error, Equatable {
    case lastBartop
    case unknownBartop(UUID)
    case lockedItem(ItemKey)
    case readOnly(SettingsFileStatus)
    case saveFailed(String)
}

/// A coherent view for the Bartop switcher, Settings, and the app that applies the active Bartop.
public struct BartopSnapshot: Equatable, Sendable {
    public let settings: SettingsFile
    public let macState: MacState
    public let settingsURL: URL
    public let fileStatus: SettingsFileStatus
    public let saveError: String?
    /// Identifies the unreadable file for a recovery decision made outside the store actor.
    public let recoveryID: UUID?

    public var activeBartop: Bartop {
        settings.bartops.first { $0.id == macState.activeBartopID } ?? settings.bartops[0]
    }

    /// The Bartop the Menu bar is physically arranged by. All Bartops share its Menu bar row, and
    /// its Shelf order decides what waits behind the notch, so switching Bartops moves nothing.
    public var arrangedBartop: Bartop { settings.bartops[0] }
}

/// A selected backup retains its decoded contents even if a later save rotates its slot.
public struct SettingsBackup: Identifiable, Sendable {
    public let number: Int
    public let date: Date
    public let settings: Result<SettingsFile, any Error>
    fileprivate let source: URL
    fileprivate let recoveryID: UUID?
    public var id: Int { number }
    public var canRestore: Bool {
        if case .success = settings { return true }
        return false
    }
}

/// Serializes edits, file events, and the debounced writer off the main actor.
public actor BartopStore {
    private var recoveryID: UUID?
    private let now: @Sendable () -> Date
    private let files: any BartopFiles
    private let macURL: URL
    private var settingsURL: URL
    private var settings: SettingsFile
    private var mac: MacState
    private var status = SettingsFileStatus.writable
    private var saveError: String?
    private var diskBytes: Data?
    private var pendingSave: Task<Void, Never>?
    private var cancelWatch: (@Sendable () -> Void)?
    private var observers: [UUID: AsyncStream<BartopSnapshot>.Continuation] = [:]

    public static var applicationSupport: URL {
        URL.applicationSupportDirectory.appending(path: "io.extrain.BarFlow", directoryHint: .isDirectory)
    }

    /// Open after Accessibility is granted. Seed a missing file from the Menu bar, or register
    /// newly observed items in each saved Bartop.
    /// Pass a settings directory to open an existing shared file on another Mac.
    public static func open(visible: [ItemKey], behindNotch: [ItemKey],
                            applicationSupport: URL = BartopStore.applicationSupport,
                            settingsDirectory: URL? = nil,
                            files: any BartopFiles = LocalBartopFiles(),
                            now: @escaping @Sendable () -> Date = { .now }) async throws -> BartopStore {
        let macURL = applicationSupport.appending(path: "MacState.json")
        let mac = try files.read(macURL).map { try JSONDecoder().decode(MacState.self, from: $0) } ?? MacState()
        let url = settingsDirectory?.appending(path: "Settings.json") ?? mac.settingsURL
            ?? applicationSupport.appending(path: "Settings.json")
        guard url.isFileURL, url.lastPathComponent == "Settings.json" else { throw BartopFileError.destinationInUse }
        let store = BartopStore(files: files, now: now, macURL: macURL, settingsURL: url, mac: mac,
                                main: .main(visible: visible, behindNotch: behindNotch, id: UUID()))
        try await store.start(observed: visible + behindNotch)
        return store
    }

    private init(files: any BartopFiles, now: @escaping @Sendable () -> Date, macURL: URL, settingsURL: URL, mac: MacState, main: Bartop) {
        self.now = now
        self.files = files
        self.macURL = macURL
        self.settingsURL = settingsURL
        self.mac = mac
        self.settings = SettingsFile(bartops: [main])
    }

    deinit {
        cancelWatch?()
        for observer in observers.values { observer.finish() }
    }

    public var snapshot: BartopSnapshot {
        BartopSnapshot(settings: settings, macState: mac, settingsURL: settingsURL, fileStatus: status,
                       saveError: saveError, recoveryID: recoveryID)
    }

    /// Sends the current state on subscription and the latest complete state after each change.
    public func changes() -> AsyncStream<BartopSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<BartopSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        observers[id] = continuation
        continuation.yield(snapshot)
        return stream
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }

    private func publish() {
        let value = snapshot
        for observer in observers.values { observer.yield(value) }
    }

    private func watch(_ url: URL) throws -> @Sendable () -> Void {
        try files.watch(url) { [weak self] in Task { await self?.fileChanged(at: url) } }
    }

    private func start(observed: [ItemKey]) throws {
        cancelWatch = try watch(settingsURL)
        reload(createIfMissing: true)
        var local = mac
        local.settingsURL = localSettingsURL(for: settingsURL)
        try persist(local)
        if status == .writable { try discover(observed) }
    }

    private func localSettingsURL(for url: URL) -> URL? {
        let defaultURL = macURL.deletingLastPathComponent().appending(path: "Settings.json")
        return url.standardizedFileURL == defaultURL.standardizedFileURL ? nil : url
    }

    private func fileChanged(at url: URL) {
        if url == settingsURL { reload() }
    }

    private func reload(createIfMissing: Bool = false) {
        let before = snapshot
        let previous = diskBytes
        do {
            if let bytes = try files.read(settingsURL) {
                guard bytes != diskBytes else { return }
                acceptDisk(bytes)
            } else if createIfMissing {
                let bytes = try settings.encoded()
                try files.replaceSettings(at: settingsURL, expecting: nil, with: bytes, backupDate: now())
                acceptDisk(bytes)
            } else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        } catch BartopFileError.changedOnDisk {
            reload()
        } catch {
            cancelSave()
            if diskBytes != nil || recoveryID == nil { recoveryID = UUID() }
            diskBytes = nil
            status = .unreadable(error.localizedDescription)
        }
        if diskBytes != previous || snapshot != before { publish() }
    }

    private func acceptDisk(_ bytes: Data) {
        cancelSave()
        diskBytes = bytes
        saveError = nil
        do {
            settings = try SettingsFile.decode(bytes).sharingMenuBar()
            status = .writable
            recoveryID = nil
        } catch SettingsFile.LoadError.newerSchema(let version) {
            recoveryID = UUID()
            status = .newerSchema(version)
            // Future formats may have changed required fields. Keep the last usable view in that case.
            guard let preview = try? JSONDecoder().decode(SettingsFile.self, from: bytes) else { return }
            settings = preview
            return
        } catch {
            recoveryID = UUID()
            status = .unreadable(error.localizedDescription)
            return
        }
        do { try persist(activeMac(for: settings)) }
        catch { saveError = error.localizedDescription }
    }

    private func activeMac(for settings: SettingsFile) -> MacState {
        var local = mac
        if !settings.bartops.contains(where: { $0.id == local.activeBartopID }) {
            local.activeBartopID = settings.bartops[0].id
        }
        return local
    }

    private func persist(_ local: MacState) throws {
        guard local != mac else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try files.writeMacState(encoder.encode(local), to: macURL)
        mac = local
    }

    private func cancelSave() {
        pendingSave?.cancel()
        pendingSave = nil
    }

    private func requireWritable() throws {
        guard status == .writable else { throw BartopStoreError.readOnly(status) }
    }

    private func scheduleSave() {
        cancelSave()
        pendingSave = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        pendingSave = nil
        do {
            let bytes = try settings.encoded()
            guard bytes != diskBytes else { return }
            try files.replaceSettings(at: settingsURL, expecting: diskBytes, with: bytes, backupDate: now())
            diskBytes = bytes
        } catch BartopFileError.changedOnDisk {
            let previous = diskBytes
            reload()
            // The outside writer may have already restored the version we originally read.
            if status == .writable && previous == diskBytes { scheduleSave() }
        } catch {
            saveError = error.localizedDescription
            publish()
        }
    }

    /// Await durability (for instance at termination) without bypassing the one-second debounce.
    public func waitForPendingSave() async throws {
        while let task = pendingSave { await task.value }
        try requireWritable()
        if let saveError { throw BartopStoreError.saveFailed(saveError) }
    }

    /// Retry after a transient write failure, keeping the same debounce as an ordinary edit.
    public func retrySave() throws {
        try requireWritable()
        try persist(activeMac(for: settings))
        saveError = nil
        scheduleSave()
        publish()
    }

    private func edit(_ body: (inout SettingsFile, inout UUID) throws -> Void) throws {
        try requireWritable()
        var next = settings
        var active = snapshot.activeBartop.id
        let row = snapshot.activeBartop.menuBar
        try body(&next, &active)
        // A Menu bar edit in the active Bartop is an edit of the shared row.
        if let index = next.bartops.firstIndex(where: { $0.id == active }), next.bartops[index].menuBar != row {
            next = next.sharingMenuBar(from: index)
        } else {
            next = next.sharingMenuBar()
        }
        guard next != settings else { return }
        var local = mac
        local.activeBartopID = active
        try persist(local)
        settings = next
        saveError = nil
        scheduleSave()
        publish()
    }

    public func activate(_ id: UUID) throws {
        guard settings.bartops.contains(where: { $0.id == id }) else { throw BartopStoreError.unknownBartop(id) }
        var local = mac
        local.activeBartopID = id
        try updateMac(local)
    }

    /// A new Bartop starts with the active Bartop's items and becomes active for subsequent edits.
    @discardableResult
    public func create(name: String, icon: String = "menubar.rectangle") throws -> UUID {
        let id = UUID()
        var copy = snapshot.activeBartop
        copy.id = id
        copy.name = name
        copy.icon = icon
        try edit { file, active in
            file.bartops.append(copy)
            active = id
        }
        return id
    }

    private var activeIndex: Int { settings.bartops.firstIndex { $0.id == mac.activeBartopID } ?? 0 }

    public func renameActive(to name: String) throws {
        try edit { file, _ in file.bartops[activeIndex].name = name }
    }

    public func setActiveIcon(_ icon: String) throws {
        try edit { file, _ in file.bartops[activeIndex].icon = icon }
    }

    public func reorder(_ id: UUID, to index: Int) throws {
        try edit { file, _ in
            guard let old = file.bartops.firstIndex(where: { $0.id == id }) else { throw BartopStoreError.unknownBartop(id) }
            let bartop = file.bartops.remove(at: old)
            file.bartops.insert(bartop, at: min(max(0, index), file.bartops.count))
        }
    }

    public func delete(_ id: UUID) throws {
        try edit { file, active in
            guard let index = file.bartops.firstIndex(where: { $0.id == id }) else { throw BartopStoreError.unknownBartop(id) }
            guard file.bartops.count > 1 else { throw BartopStoreError.lastBartop }
            file.bartops.remove(at: index)
            if active == id { active = file.bartops[min(index, file.bartops.count - 1)].id }
        }
    }

    public func discover(_ keys: [ItemKey]) throws {
        try edit { file, _ in
            for i in file.bartops.indices { file.bartops[i].discover(keys) }
        }
    }

    /// Remove an item and its watch from the Bartop that was being edited.
    public func remove(_ key: ItemKey, in bartopID: UUID? = nil) throws {
        try edit { file, active in
            guard bartopID == nil || bartopID == active else { return }
            let index = activeIndex
            file.bartops[index].menuBar.removeAll { $0 == key }
            file.bartops[index].shelf.removeAll { $0 == key }
            file.bartops[index].hidden.removeAll { $0 == key }
            file.bartops[index].watchedItems.remove(key)
        }
    }

    /// The index is the final position after removing the item. Omit it to append.
    /// For a ⌘-drag, pass the currently present keys to interpret the index in the displayed Menu bar.
    public func move(_ key: ItemKey, to place: Placement, at index: Int? = nil, present: Set<ItemKey>? = nil) throws {
        try edit { file, _ in
            guard !key.isLocked || place == .menuBar else { throw BartopStoreError.lockedItem(key) }
            // Only a key no Bartop knows is new, and new items land on every Bartop's Shelf.
            // A known key stays out of the Bartops it was removed from.
            if !file.bartops.contains(where: { $0.contains(key) }) {
                for i in file.bartops.indices { file.bartops[i].discover([key]) }
            }
            file.bartops[activeIndex].move(key, to: place, at: index, present: present)
        }
    }

    public func setShelfSettings(_ values: [String: String]) throws {
        try edit { file, _ in file.shelfSettings = values }
    }

    public func setShortcuts(_ bindings: [String: String]) throws {
        try edit { file, _ in file.shortcuts = bindings }
    }

    public func setWatchedItems(_ keys: [ItemKey]) throws {
        try edit { file, _ in
            file.bartops[activeIndex].watchedItems = Set(keys)
            for i in file.bartops.indices { file.bartops[i].discover(keys) }
        }
    }

    /// Ignore actions from a Shelf that has since switched to another Bartop.
    public func toggleWatching(_ key: ItemKey, in bartopID: UUID) throws {
        guard snapshot.activeBartop.id == bartopID else { return }
        var keys = snapshot.activeBartop.watchedItems
        if !keys.insert(key).inserted { keys.remove(key) }
        try setWatchedItems(Array(keys))
    }

    private func updateMac(_ local: MacState) throws {
        guard local != mac else { return }
        try persist(local)
        publish()
    }

    public func setSpacing(_ spacing: SpacingPreset) throws {
        var local = mac
        local.spacing = spacing
        try updateMac(local)
    }

    public func setMeasurements(_ measurements: [String: Double]) throws {
        var local = mac
        local.measurements = measurements
        try updateMac(local)
    }

    /// Newest first. A damaged or newer backup can be listed but cannot be restored.
    public func backups() throws -> [SettingsBackup] {
        try (1...5).compactMap { number in
            guard let backup = try files.readBackup(settingsURL.appendingPathExtension(String(number))) else { return nil }
            return SettingsBackup(number: number, date: backup.date, settings: Result { try SettingsFile.decode(backup.data) },
                                  source: settingsURL, recoveryID: recoveryID)
        }
    }

    public func restore(_ backup: SettingsBackup) throws {
        guard backup.source == settingsURL, backup.recoveryID == recoveryID else { throw BartopFileError.changedOnDisk }
        try replaceWithRecoveredSettings(backup.settings.get())
    }

    public func startFresh(recovering id: UUID, visible: [ItemKey], behindNotch: [ItemKey]) throws {
        guard id == recoveryID else { throw BartopFileError.changedOnDisk }
        try replaceWithRecoveredSettings(SettingsFile(bartops: [.main(visible: visible, behindNotch: behindNotch, id: UUID())]))
    }

    private func replaceWithRecoveredSettings(_ replacement: SettingsFile) throws {
        let bytes = try replacement.encoded()
        do {
            try files.replaceSettings(at: settingsURL, expecting: diskBytes, with: bytes, backupDate: now())
        } catch BartopFileError.changedOnDisk {
            reload()
            throw BartopFileError.changedOnDisk
        }
        acceptDisk(bytes)
        publish()
    }

    public func importSettings(from url: URL) throws {
        try requireWritable()
        guard let data = try files.read(url) else { throw CocoaError(.fileReadNoSuchFile) }
        // A whole file is not a Menu bar edit of the active Bartop: its first Bartop owns the row.
        let imported = try SettingsFile.decode(data).sharingMenuBar()
        try edit { file, active in
            file = imported
            if !file.bartops.contains(where: { $0.id == active }) { active = file.bartops[0].id }
        }
    }

    public func exportSettings(to url: URL) throws {
        let reserved = [settingsURL, macURL] + (1...5).map { settingsURL.appendingPathExtension(String($0)) }
        guard !reserved.contains(where: { $0.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) else {
            throw BartopFileError.destinationInUse
        }
        let previous = try files.read(url)
        if let previous { _ = try SettingsFile.decode(previous) }
        let bytes: Data
        if case .newerSchema = status, let diskBytes { bytes = diskBytes }
        else { bytes = try settings.encoded() }
        try files.replaceSettings(at: url, expecting: previous, with: bytes, backupDate: now())
    }

    /// Move the file and its five backups, and remember the new folder on this Mac.
    public func moveSettings(to directory: URL) throws {
        try requireWritable()
        let target = directory.appending(path: "Settings.json")
        guard target.resolvingSymlinksInPath() != settingsURL.resolvingSymlinksInPath() else { return }
        let newWatch = try watch(target)
        do {
            try files.moveSettings(from: settingsURL, to: target)
            var local = mac
            local.settingsURL = localSettingsURL(for: target)
            do { try persist(local) }
            catch {
                try files.moveSettings(from: target, to: settingsURL)
                throw error
            }
        } catch {
            newWatch()
            throw error
        }
        cancelWatch?()
        cancelWatch = newWatch
        settingsURL = target
        reload()
        publish()
    }
}

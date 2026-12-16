import Foundation
import ItemIdentity
import Testing
import Synchronization
@testable import BartopStore

private enum ObservationError: Error { case timedOut, streamEnded }

/// A bounded wait on real notifications, including when a regression stops delivery altogether.
private func nextSnapshot(in stream: AsyncStream<BartopSnapshot>,
                          matching predicate: @escaping @Sendable (BartopSnapshot) -> Bool) async throws -> BartopSnapshot {
    try await withThrowingTaskGroup(of: BartopSnapshot.self) { group in
        group.addTask {
            for await snapshot in stream where predicate(snapshot) { return snapshot }
            throw ObservationError.streamEnded
        }
        group.addTask {
            try await Task.sleep(for: .seconds(5))
            throw ObservationError.timedOut
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

@Suite struct SettingsPersistenceTests {
    @Test func debounceCoalescesEditsAndRestartsAfterTheLastEdit() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        let original = try Data(contentsOf: dir.settings)
        try await store.renameActive(to: "First edit")
        try await Task.sleep(for: .milliseconds(600))
        try await store.renameActive(to: "Last edit")
        try await Task.sleep(for: .milliseconds(550))
        #expect(try Data(contentsOf: dir.settings) == original)
        try await store.waitForPendingSave()
        #expect(try SettingsFile.decode(Data(contentsOf: dir.settings)).bartops[0].name == "Last edit")
        #expect(try Data(contentsOf: dir.settings.appendingPathExtension("1")) == original)
        #expect(!FileManager.default.fileExists(atPath: dir.settings.appendingPathExtension("2").path))
    }

    @Test func rotationKeepsExactlyFivePreviousWholeFiles() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let time = Mutex(Date(timeIntervalSince1970: 0))
        let store = try await BartopStore.open(visible: [], behindNotch: [], applicationSupport: dir.support,
                                              now: { time.withLock { $0 } })
        for version in 1...7 {
            time.withLock { $0 = Date(timeIntervalSince1970: Double(version)) }
            try await store.renameActive(to: "Version \(version)")
            try await store.waitForPendingSave()
        }
        let versions = try await store.backups()
        #expect(versions.map(\.number) == [1, 2, 3, 4, 5])
        #expect(versions.map { $0.date.timeIntervalSince1970 } == [7, 6, 5, 4, 3])
        for i in 1...5 {
            let backup = dir.settings.appendingPathExtension(String(i))
            #expect(try SettingsFile.decode(Data(contentsOf: backup)).bartops[0].name == "Version \(7 - i)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.support.path)
        #expect(names.filter { $0.hasPrefix("Settings.json.") }.count == 5)
    }

    @Test func watchesAtomicReplacementsAndSubsequentInPlaceEdits() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [.app("local")])
        try await store.renameActive(to: "Pending local edit")
        let first = Bartop(name: "Other Mac")
        let shared = SettingsFile(bartops: [first], shelfSettings: ["color": "blue"])
        let changes = await store.changes()
        try shared.encoded().write(to: dir.settings, options: .atomic)
        let received = try await nextSnapshot(in: changes) { $0.activeBartop.id == first.id }
        #expect(received.settings == shared)
        #expect(received.macState.activeBartopID == first.id)

        var next = shared
        next.shortcuts = ["shelf": "F8"]
        let updated = await store.changes()
        let handle = try FileHandle(forWritingTo: dir.settings)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: next.encoded())
        try handle.close()
        let reread = try await nextSnapshot(in: updated) { $0.settings.shortcuts["shelf"] == "F8" }
        #expect(reread.settings == next)
        try await store.waitForPendingSave()
        #expect(try SettingsFile.decode(Data(contentsOf: dir.settings)) == next)
        #expect(!FileManager.default.fileExists(atPath: dir.settings.appendingPathExtension("1").path))
    }

    @Test func ownWriteDoesNotNotifyObserversAgain() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        try await store.renameActive(to: "Local edit")
        let stream = await store.changes()
        let snapshots = Task {
            var names: [String] = []
            for await snapshot in stream {
                names.append(snapshot.activeBartop.name)
            }
            return names
        }
        try await store.waitForPendingSave()
        try await Task.sleep(for: .milliseconds(150))
        snapshots.cancel()
        #expect(await snapshots.value == ["Local edit"])
    }

    @Test func unreadableFileRetainsLastViewAndRecoversWhenRepaired() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        try await store.renameActive(to: "Pending edit")
        let before = await store.snapshot
        let stream = await store.changes()
        let broken = Data("{".utf8)
        try broken.write(to: dir.settings, options: .atomic)
        let failed = try await nextSnapshot(in: stream) {
            if case .unreadable = $0.fileStatus { return true }
            return false
        }
        #expect(failed.settings == before.settings)
        #expect(failed.macState == before.macState)
        await #expect(throws: BartopStoreError.readOnly(failed.fileStatus)) { try await store.renameActive(to: "Edit") }
        let reopened = try await dir.open()
        #expect(await reopened.snapshot.fileStatus == failed.fileStatus)
        #expect(try Data(contentsOf: dir.settings) == broken)
        let recovered = await store.changes()
        let repaired = SettingsFile(bartops: [Bartop(name: "Repaired")])
        try repaired.encoded().write(to: dir.settings, options: .atomic)
        let state = try await nextSnapshot(in: recovered) { $0.fileStatus == .writable }
        #expect(state.settings == repaired)
        try await store.renameActive(to: "Editable again")
        try await store.waitForPendingSave()
    }

    @Test func newerFileOpensReadOnlyAndExportsOriginalBytes() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        try FileManager.default.createDirectory(at: dir.support, withIntermediateDirectories: true)
        let version = SettingsFile.currentSchemaVersion + 1
        let future = SettingsFile(schemaVersion: version, bartops: [Bartop(name: "Future")])
        var json = try #require(JSONSerialization.jsonObject(with: future.encoded()) as? [String: Any])
        json["futureFeature"] = ["v2": true]
        let bytes = try JSONSerialization.data(withJSONObject: json)
        try bytes.write(to: dir.settings)
        let store = try await dir.open()
        #expect(await store.snapshot.fileStatus == .newerSchema(version))
        #expect(await store.snapshot.settings == future)
        await #expect(throws: BartopStoreError.readOnly(.newerSchema(version))) { try await store.create(name: "Oops") }
        await #expect(throws: BartopStoreError.readOnly(.newerSchema(version))) { try await store.importSettings(from: dir.settings) }
        try await store.setSpacing(.compact)
        let export = dir.root.appending(path: "Export.json")
        try await store.exportSettings(to: export)
        #expect(try Data(contentsOf: export) == bytes)
        #expect(try Data(contentsOf: dir.settings) == bytes)
    }

    @Test func exportImportUsesSettingsFormatAndKeepsMacPreferences() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [.app("a")])
        try await store.setSpacing(.compact)
        try await store.setMeasurements(["width": 20])
        try await store.create(name: "Work")
        try await store.setShortcuts(["shelf": "F8"])
        let original = await store.snapshot
        let export = dir.root.appending(path: "Export.json")
        try await store.exportSettings(to: export)
        #expect(try SettingsFile.decode(Data(contentsOf: export)) == original.settings)

        try await store.delete(original.activeBartop.id)
        try await store.renameActive(to: "Changed")
        try await store.importSettings(from: export)
        #expect(await store.snapshot.settings == original.settings)
        let replacement = SettingsFile(bartops: [Bartop(name: "Imported")])
        try replacement.encoded().write(to: export, options: .atomic)
        try await store.importSettings(from: export)
        #expect(await store.snapshot.activeBartop == replacement.bartops[0])
        #expect(await store.snapshot.macState.measurements == ["width": 20])
        #expect(await store.snapshot.macState.spacing == .compact)
        let newer = Data(#"{"schemaVersion":8,"unknown":true}"#.utf8)
        try newer.write(to: export, options: .atomic)
        await #expect(throws: SettingsFile.LoadError.newerSchema(8)) { try await store.exportSettings(to: export) }
        await #expect(throws: SettingsFile.LoadError.newerSchema(8)) { try await store.importSettings(from: export) }
        #expect(try Data(contentsOf: export) == newer)
        try await store.waitForPendingSave()
        #expect(try SettingsFile.decode(Data(contentsOf: dir.settings)) == replacement)
    }

    @Test func moveCarriesHistoryRemembersLocationAndWatchesNewFile() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        let folder = dir.root.appending(path: "Shared")
        let target = folder.appending(path: "Settings.json")
        try await store.renameActive(to: "Before move")
        try await store.waitForPendingSave()
        let backup = try Data(contentsOf: dir.settings.appendingPathExtension("1"))
        try await store.renameActive(to: "Moved")
        try await store.moveSettings(to: folder)
        try await store.waitForPendingSave()
        #expect(!FileManager.default.fileExists(atPath: dir.settings.path))
        #expect(try Data(contentsOf: target.appendingPathExtension("2")) == backup)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "MacState.json").path))
        let reopened = try await dir.open()
        #expect(await reopened.snapshot.settingsURL == target)
        #expect(await reopened.snapshot.activeBartop.name == "Moved")
        let stream = await store.changes()
        let outside = Bartop(name: "Remote")
        try SettingsFile(bartops: [outside]).encoded().write(to: target, options: .atomic)
        let state = try await nextSnapshot(in: stream) { $0.activeBartop.id == outside.id }
        #expect(state.settingsURL == target)
    }
    @Test func pendingSaveProtectsFutureSchemaEvenBeforeWatcherDelivery() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(files: DelayedFileEvents())
        try await store.renameActive(to: "Unsaved")
        let bytes = Data(#"{"schemaVersion":99,"bartops":"a future representation"}"#.utf8)
        try bytes.write(to: dir.settings, options: .atomic)
        await #expect(throws: BartopStoreError.readOnly(.newerSchema(99))) { try await store.waitForPendingSave() }
        #expect(await store.snapshot.activeBartop.name == "Unsaved")
        #expect(try Data(contentsOf: dir.settings) == bytes)
        #expect(!FileManager.default.fileExists(atPath: dir.settings.appendingPathExtension("1").path))
    }

    @Test func aFailedMoveLeavesTheOriginalStoreAndDestinationIntact() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        try await store.renameActive(to: "Local edit")
        try await store.waitForPendingSave()
        let folder = dir.root.appending(path: "In use")
        let other = folder.appending(path: "Settings.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = Data(#"{"schemaVersion":6}"#.utf8)
        try bytes.write(to: other)
        await #expect(throws: BartopFileError.destinationInUse) { try await store.moveSettings(to: folder) }
        #expect(await store.snapshot.settingsURL == dir.settings)
        #expect(try Data(contentsOf: other) == bytes)
        #expect(try SettingsFile.decode(Data(contentsOf: dir.settings.appendingPathExtension("1"))).bartops[0].name == "Main")
        #expect(!FileManager.default.fileExists(atPath: other.appendingPathExtension("1").path))
    }
    @Test func aFailedWriteKeepsTheEditsAndCanRetryWithoutLosingHistory() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open()
        let main = try Data(contentsOf: dir.settings)
        try await store.renameActive(to: "Saved")
        try await store.waitForPendingSave()
        let saved = try Data(contentsOf: dir.settings)
        let backup = dir.settings.appendingPathExtension("2")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        try await store.renameActive(to: "Retry me")
        await #expect(throws: BartopStoreError.self) { try await store.waitForPendingSave() }
        let failed = await store.snapshot
        #expect(failed.saveError != nil)
        #expect(failed.activeBartop.name == "Retry me")
        #expect(try Data(contentsOf: dir.settings) == saved)
        #expect(try Data(contentsOf: dir.settings.appendingPathExtension("1")) == main)
        try FileManager.default.removeItem(at: backup)
        try await store.retrySave()
        try await store.waitForPendingSave()
        #expect(try SettingsFile.decode(Data(contentsOf: dir.settings)).bartops[0].name == "Retry me")
        #expect(try Data(contentsOf: dir.settings.appendingPathExtension("1")) == saved)
        #expect(try Data(contentsOf: backup) == main)
    }
}

/// Holds back file events to exercise the save-time check independently of Dispatch delivery.
private struct DelayedFileEvents: BartopFiles {
    let disk = LocalBartopFiles()
    func read(_ url: URL) throws -> Data? { try disk.read(url) }
    func writeMacState(_ data: Data, to url: URL) throws { try disk.writeMacState(data, to: url) }
    func readBackup(_ url: URL) throws -> BackupContents? { try disk.readBackup(url) }
    func replaceSettings(at url: URL, expecting previous: Data?, with data: Data, backupDate: Date) throws {
        try disk.replaceSettings(at: url, expecting: previous, with: data, backupDate: backupDate)
    }
    func moveSettings(from source: URL, to destination: URL) throws {
        try disk.moveSettings(from: source, to: destination)
    }
    func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) throws -> @Sendable () -> Void { {} }
}

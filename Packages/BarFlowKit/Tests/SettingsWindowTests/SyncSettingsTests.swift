import BartopStore
import Foundation
import Testing
@testable import SettingsWindow

@MainActor @Suite struct SyncSettingsTests {
    @Test func folderExportImportAndCancelledPanelsUseTheStore() async throws {
        let env = try await TestSettingsEnvironment()
        let folder = URL(filePath: "/memory/iCloud", directoryHint: .isDirectory)
        let export = URL(filePath: "/memory/export.json")
        var dialogs: [SettingsDialog] = []
        let model = SyncSettingsModel(store: env.store) { dialog, _ in
            dialogs.append(dialog)
            guard dialogs.count > 1 else { return nil }
            return dialog == .folder ? folder : export
        }
        let original = await env.store.snapshot
        try await model.select(.folder)
        #expect(await env.store.snapshot == original)
        try await model.select(.folder)
        let target = folder.appending(path: "Settings.json")
        #expect(await env.store.snapshot.settingsURL == target)
        try await model.select(.exportFile)
        let exported = try #require(try env.files.read(export))
        #expect(try SettingsFile.decode(exported) == original.settings)
        try await env.store.renameActive(to: "Changed")
        try await env.store.setSpacing(.compact)
        try await model.select(.importFile)
        let restored = await env.store.snapshot
        #expect(restored.activeBartop == original.activeBartop)
        #expect(restored.macState.spacing == .compact && restored.settingsURL == target)
        #expect(dialogs == [.folder, .folder, .exportFile, .importFile])
    }

    @Test func historyShowsFiveSlotsAndRestoresTheVersionActuallySelected() async throws {
        let env = try await TestSettingsEnvironment()
        let model = SyncSettingsModel(store: env.store) { _, _ in nil }
        let snapshot = await env.store.snapshot
        let url = snapshot.settingsURL
        for number in 1...6 {
            var file = snapshot.settings
            file.bartops[0].name = "Earlier \(number)"
            try env.files.writeMacState(file.encoded(), to: url.appendingPathExtension(String(number)))
        }
        await model.refresh()
        #expect(model.versions.map(\.number) == [1, 2, 3, 4, 5])
        let selected = try #require(model.versions.last)
        #expect(selected.summary == "Earlier 5")
        try env.files.writeMacState(snapshot.settings.encoded(), to: url.appendingPathExtension("5"))
        try await model.restore(selected)
        #expect(await env.store.snapshot.activeBartop.name == "Earlier 5")
        await model.refresh()
        #expect(model.versions.first?.summary == snapshot.activeBartop.name)
    }

    @Test func damagedBackupIsIdentifiedAndOlderValidVersionsRemainAvailable() async throws {
        let env = try await TestSettingsEnvironment()
        let model = SyncSettingsModel(store: env.store) { _, _ in nil }
        let snapshot = await env.store.snapshot
        try env.files.writeMacState(Data("broken".utf8), to: snapshot.settingsURL.appendingPathExtension("1"))
        try env.files.writeMacState(snapshot.settings.encoded(), to: snapshot.settingsURL.appendingPathExtension("2"))
        await model.refresh()
        #expect(model.versions.map(\.canRestore) == [false, true])
        #expect(model.versions.first?.summary.contains("can’t read") == true)
    }

    @Test func currentUnreadableAndFutureFilesHaveDistinctNoticesAndStayProtected() async throws {
        let future = Data(#"{"schemaVersion":999,"unknown":"keep"}"#.utf8)
        let corrupt = Data("broken".utf8)
        for bytes in [future, corrupt] {
            let env = try await TestSettingsEnvironment(bytes: bytes)
            let snapshot = await env.store.snapshot
            let notice = try #require(snapshot.fileStatus.notice)
            if bytes == future {
                #expect(notice.contains("newer BarFlow") && notice.contains("read-only"))
            } else {
                #expect(notice.contains("can’t read") && notice.contains("resume saving"))
            }
            let model = BartopsSettingsModel(store: env.store, documents: env.files)
            await #expect(throws: BartopStoreError.readOnly(snapshot.fileStatus)) {
                try await model.edit(snapshot.activeBartop.id, .name("Change"))
            }
            #expect(try env.files.read(snapshot.settingsURL) == bytes)
            let export = URL(filePath: "/memory/export.json")
            let sync = SyncSettingsModel(store: env.store) { _, _ in export }
            if bytes == future {
                try await sync.select(.exportFile)
                #expect(try env.files.read(export) == bytes)
            }
        }
    }

    @Test func recoveryRejectsASelectionAfterAnExternalRepair() async throws {
        let env = try await TestSettingsEnvironment(bytes: Data("damaged".utf8))
        let model = SyncSettingsModel(store: env.store)
        let snapshot = await env.store.snapshot
        let recoveryID = try #require(snapshot.recoveryID)
        let earlier = SettingsFile(bartops: [Bartop(name: "Earlier")])
        try env.files.writeMacState(earlier.encoded(), to: snapshot.settingsURL.appendingPathExtension("1"))
        await model.refresh()
        let selected = try #require(model.versions.first)
        let repaired = SettingsFile(bartops: [Bartop(name: "Repaired")])
        try env.files.writeMacState(repaired.encoded(), to: snapshot.settingsURL)
        await #expect(throws: BartopFileError.changedOnDisk) { try await model.restore(selected) }
        #expect(await env.store.snapshot.settings == repaired)
        await #expect(throws: BartopFileError.changedOnDisk) {
            try await env.store.startFresh(recovering: recoveryID, visible: [], behindNotch: [])
        }
        let bytes = try #require(try env.files.read(snapshot.settingsURL))
        #expect(try SettingsFile.decode(bytes) == repaired)
    }

    @Test func failedImportReportsTheSelectedFilesProblemAndKeepsSettings() async throws {
        let env = try await TestSettingsEnvironment()
        let file = URL(filePath: "/memory/import.json")
        let model = SyncSettingsModel(store: env.store) { _, _ in file }
        let initial = await env.store.snapshot
        for (contents, expected) in [("damaged", "can’t read"), (#"{"schemaVersion":999}"#, "newer BarFlow")] {
            try env.files.writeMacState(Data(contents.utf8), to: file)
            do {
                try await model.select(.importFile)
                Issue.record("Invalid import succeeded")
            } catch {
                #expect(settingsErrorMessage(error).contains(expected))
            }
            #expect(await env.store.snapshot == initial)
        }
    }
}

extension SyncSettingsTests {
    @Test func emptyHistoryAppearsOnlyAfterLoading() async throws {
        let env = try await TestSettingsEnvironment()
        let model = SyncSettingsModel(store: env.store)
        #expect(model.loadingHistory)
        await model.refresh()
        #expect(!model.loadingHistory)
        #expect(model.historyError == nil && model.versions.isEmpty)
    }
}

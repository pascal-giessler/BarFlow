import AppKit
import BartopStore
import Observation
import UniformTypeIdentifiers

enum SettingsDialog {
    case folder, exportFile, importFile

    @MainActor func choose(at current: URL) async -> URL? {
        let panel: NSSavePanel
        switch self {
        case .folder, .importFile:
            let open = NSOpenPanel()
            open.canChooseDirectories = self == .folder
            open.canChooseFiles = self == .importFile
            open.canCreateDirectories = self == .folder
            open.allowsMultipleSelection = false
            if self == .importFile { open.allowedContentTypes = [.json] }
            open.prompt = self == .folder ? "Choose Folder" : "Import"
            panel = open
        case .exportFile:
            let save = NSSavePanel()
            save.nameFieldStringValue = "BarFlow Settings.json"
            save.allowedContentTypes = [.json]
            save.prompt = "Export"
            panel = save
        }
        panel.directoryURL = current.deletingLastPathComponent()
        let result: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            result = await panel.beginSheetModal(for: window)
        } else {
            result = await panel.begin()
        }
        return result == .OK ? panel.url : nil
    }
}

extension SettingsBackup {
    var summary: String {
        switch settings {
        case .success(let file): file.bartops.map(\.name).joined(separator: ", ")
        case .failure(let error): settingsErrorMessage(error)
        }
    }
}

@MainActor @Observable
final class SyncSettingsModel {
    let store: BartopStore
    let choose: @MainActor (SettingsDialog, URL) async -> URL?
    private(set) var versions: [SettingsBackup] = []
    private(set) var historyError: String?
    private(set) var loadingHistory = true
    var pendingRestore: SettingsBackup?

    init(store: BartopStore,
         choose: @escaping @MainActor (SettingsDialog, URL) async -> URL? = { await $0.choose(at: $1) }) {
        self.store = store
        self.choose = choose
    }

    func refresh() async {
        loadingHistory = true
        defer { if !Task.isCancelled { loadingHistory = false } }
        do {
            // The store publishes edits immediately and rotates backups when its debounced save lands.
            _ = try? await store.waitForPendingSave()
            try Task.checkCancellation()
            let versions = try await store.backups()
            try Task.checkCancellation()
            self.versions = versions
            historyError = nil
        } catch {
            guard !Task.isCancelled else { return }
            versions = []
            historyError = "Couldn’t load previous versions. \(settingsErrorMessage(error))"
        }
    }

    func select(_ dialog: SettingsDialog) async throws {
        let snapshot = await store.snapshot
        guard let url = await choose(dialog, snapshot.settingsURL) else { return }
        try await store.perform(dialog, with: url, for: snapshot.settingsURL)
    }

    func restore(_ version: SettingsBackup) async throws {
        try await store.restore(version)
    }
}

extension BartopStore {
    fileprivate func perform(_ dialog: SettingsDialog, with url: URL, for source: URL) throws {
        guard snapshot.settingsURL == source else { throw BartopFileError.changedOnDisk }
        switch dialog {
        case .folder: try moveSettings(to: url)
        case .exportFile: try exportSettings(to: url)
        case .importFile: try importSettings(from: url)
        }
    }
}

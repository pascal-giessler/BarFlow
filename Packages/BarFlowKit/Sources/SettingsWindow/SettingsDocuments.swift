import BartopStore
import Foundation

/// Supplies a temporary import file for edits made in Settings.
protocol SettingsDocuments: Sendable {
    func withImportFile(_ bytes: Data, perform: (URL) throws -> Void) throws
}

struct LocalSettingsDocuments: SettingsDocuments {
    func withImportFile(_ bytes: Data, perform: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let url = folder.appending(path: "Settings.json")
        try bytes.write(to: url)
        try perform(url)
    }
}

extension SettingsFileStatus {
    var notice: String? {
        switch self {
        case .writable: nil
        case .newerSchema(let version):
            "This file was saved by a newer BarFlow (format \(version)). It is read-only. Update BarFlow to edit this format or restore a previous version in Sync."
        case .unreadable(let reason):
            "BarFlow can’t read the settings file. Your last available settings are shown. Repair the file or restore a previous version in Sync to resume saving. \(reason)"
        }
    }
}

func settingsErrorMessage(_ error: any Error) -> String {
    switch error {
    case SettingsFile.LoadError.newerSchema(let version):
        "This file was saved by a newer BarFlow (format \(version)). Update BarFlow to import it."
    case is DecodingError, is SettingsFile.LoadError:
        "BarFlow can’t read this file. Choose a valid BarFlow settings file."
    case BartopStoreError.readOnly(let status):
        status.notice ?? error.localizedDescription
    case BartopStoreError.saveFailed(let reason): reason
    case BartopFileError.changedOnDisk: "The settings file changed. Review the current file and try again."
    case BartopFileError.destinationInUse: "A settings file already uses this location. Choose another destination."
    case BartopStoreError.unknownBartop: "This Bartop no longer exists."
    case BartopStoreError.lastBartop: "Keep at least one Bartop."
    default: error.localizedDescription
    }
}

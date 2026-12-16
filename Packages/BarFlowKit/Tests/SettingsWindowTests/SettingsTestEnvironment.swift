import AppShell
import BartopStore
import Foundation
import ServiceManagement
import Synchronization
@testable import SettingsWindow

final class MemorySettingsFiles: BartopFiles, SettingsDocuments {
    let contents = Mutex<[URL: Data]>([:])

    func read(_ url: URL) throws -> Data? { contents.withLock { $0[url] } }

    func writeMacState(_ data: Data, to url: URL) throws { contents.withLock { $0[url] = data } }

    func readBackup(_ url: URL) throws -> BackupContents? {
        try read(url).map { BackupContents(data: $0, date: Date(timeIntervalSince1970: 0)) }
    }
    func replaceSettings(at url: URL, expecting previous: Data?, with data: Data, backupDate: Date) throws {
        try contents.withLock { files in
            guard files[url] == previous else { throw BartopFileError.changedOnDisk }
            if previous != nil {
                for slot in (2...5).reversed() {
                    files[url.appendingPathExtension(String(slot))] = files[url.appendingPathExtension(String(slot - 1))]
                }
                files[url.appendingPathExtension("1")] = previous
            }
            files[url] = data
        }
    }

    func moveSettings(from source: URL, to destination: URL) throws {
        try contents.withLock { files in
            guard files[destination] == nil else { throw BartopFileError.destinationInUse }
            files[destination] = files.removeValue(forKey: source)
            for slot in 1...5 {
                files[destination.appendingPathExtension(String(slot))] =
                    files.removeValue(forKey: source.appendingPathExtension(String(slot)))
            }
        }
    }

    func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) throws -> @Sendable () -> Void { {} }

    func withImportFile(_ bytes: Data, perform: (URL) throws -> Void) throws {
        let url = URL(filePath: "/memory/\(UUID()).json")
        contents.withLock { $0[url] = bytes }
        defer { contents.withLock { $0[url] = nil } }
        try perform(url)
    }
}

@MainActor final class FakeLoginItem: LaunchAtLoginControlling {
    var status = SMAppService.Status.notRegistered
    var needsApproval = false
    var fails = false
    func register() throws {
        if fails { throw CocoaError(.fileWriteNoPermission) }
        status = needsApproval ? .requiresApproval : .enabled
    }
    func unregister() async throws { status = .notRegistered }
}

@MainActor final class FakeSettingsRegistrar: HotkeyRegistering {
    var blocked: Set<Shortcut> = []
    private(set) var registrations: [UInt32: Shortcut] = [:]
    private var nextToken: UInt32 = 0

    func register(_ shortcut: Shortcut, pressed: @escaping @MainActor () -> Void) throws -> UInt32 {
        if blocked.contains(shortcut) { throw HotkeyError.duplicateShortcut }
        nextToken += 1
        registrations[nextToken] = shortcut
        return nextToken
    }
    func unregister(_ token: UInt32) throws { registrations[token] = nil }
}

@MainActor final class TestSettingsEnvironment: SettingsEnvironment {
    let files = MemorySettingsFiles()
    let store: BartopStore
    let fakeLogin = FakeLoginItem()
    var loginItem: any LaunchAtLoginControlling { fakeLogin }
    let registrar = FakeSettingsRegistrar()
    let hotkeyRegistry: HotkeyRegistry
    var appsToRelaunch: [SettingsApp] = []
    var canPreviewShelf = false
    private(set) var shelfPreviews = 0
    func previewShelf() { shelfPreviews += 1 }
    private(set) var spacingChanges: [SpacingPreset] = []
    private(set) var relaunched: [[SettingsApp]] = []
    static let directory = URL(filePath: "/memory/BarFlow", directoryHint: .isDirectory)

    init(bytes: Data? = nil) async throws {
        if let bytes {
            try files.writeMacState(bytes, to: Self.directory.appending(path: "Settings.json"))
        }
        store = try await BartopStore.open(visible: [.app("example.Clock")], behindNotch: [.app("example.Mail")],
                                           applicationSupport: Self.directory, files: files)
        hotkeyRegistry = HotkeyRegistry(registrar: registrar) { _ in }
    }

    func applySpacing(_ preset: SpacingPreset) { spacingChanges.append(preset) }
    func relaunch(_ apps: [SettingsApp]) { relaunched.append(apps) }
}

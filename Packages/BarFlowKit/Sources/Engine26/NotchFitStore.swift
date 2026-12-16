import Foundation

/// Local to this Mac, alongside MacState.json even when the Bartops live elsewhere.
/// An unreadable or older cache is safe to discard. Only verified rollbacks are saved.
struct NotchFitStore: Sendable {
    let read: @Sendable () throws -> Data
    let write: @Sendable (Data) throws -> Void

    static var local: Self {
        let directory = URL.applicationSupportDirectory.appending(path: "io.extrain.BarFlow", directoryHint: .isDirectory)
        let file = directory.appending(path: "NotchFits.json")
        return Self(read: { try Data(contentsOf: file) }, write: { data in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        })
    }

    func load() -> [FailedNotchFit] {
        guard let fits = try? JSONDecoder().decode([FailedNotchFit].self, from: read()) else { return [] }
        return Array(fits.suffix(Self.capacity))
    }

    static let capacity = 16

    func save(_ fits: [FailedNotchFit]) {
        do { try write(JSONEncoder().encode(fits)) }
        catch { engineLog.error("Could not save Menu bar notch fits: \(error)") }
    }
}

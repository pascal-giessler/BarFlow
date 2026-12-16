import Foundation

public struct BackupContents: Equatable, Sendable {
    public let data: Data
    public let date: Date

    public init(data: Data, date: Date) {
        self.data = data
        self.date = date
    }
}

/// A read distinguishes an absent file from an inaccessible one. Settings replacements compare
/// the complete previous bytes under coordination so a queued save cannot clobber an unseen edit.
public protocol BartopFiles: Sendable {
    func read(_ url: URL) throws -> Data?
    func readBackup(_ url: URL) throws -> BackupContents?
    func writeMacState(_ data: Data, to url: URL) throws
    func replaceSettings(at url: URL, expecting previous: Data?, with data: Data, backupDate: Date) throws
    func moveSettings(from source: URL, to destination: URL) throws
    func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) throws -> @Sendable () -> Void
}

public enum BartopFileError: Error, Equatable {
    case changedOnDisk
    case destinationInUse
}

public struct LocalBartopFiles: BartopFiles {
    public init() {}

    public func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    public func readBackup(_ url: URL) throws -> BackupContents? {
        try Self.writes.withLock { try backupContents(at: url) }
    }

    private func backupContents(at url: URL) throws -> BackupContents? {
        guard let data = try read(url) else { return nil }
        let attributes = try url.resourceValues(forKeys: [.contentModificationDateKey])
        guard let date = attributes.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
        return BackupContents(data: data, date: date)
    }

    private func prepareDirectory(for url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    public func writeMacState(_ data: Data, to url: URL) throws {
        try prepareDirectory(for: url)
        try data.write(to: url, options: .atomic)
    }

    private static let writes = NSLock()

    public func replaceSettings(at url: URL, expecting previous: Data?, with data: Data, backupDate: Date) throws {
        try prepareDirectory(for: url)
        try Self.writes.withLock {
            let folder = url.deletingLastPathComponent()
            if FileManager.default.isUbiquitousItem(at: folder) || FileManager.default.isUbiquitousItem(at: url) {
                var coordinationError: NSError?
                var result: Result<Void, any Error> = .failure(CocoaError(.fileWriteUnknown))
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
                    result = Result { try replace(at: target, previous: previous, data: data, backupDate: backupDate) }
                }
                if let coordinationError { throw coordinationError }
                try result.get()
            } else {
                try replace(at: url, previous: previous, data: data, backupDate: backupDate)
            }
        }
    }

    private func replace(at url: URL, previous: Data?, data: Data, backupDate: Date) throws {
        guard try read(url) == previous else { throw BartopFileError.changedOnDisk }
        guard let previous else {
            try data.write(to: url, options: .atomic)
            return
        }

        let backups = (1...5).map { url.appendingPathExtension(String($0)) }
        let old = try backups.map(backupContents)
        let next = [BackupContents(data: previous, date: backupDate)] + old.dropLast()
        var changed: [Int] = []
        do {
            for i in backups.indices where old[i] != next[i] {
                changed.append(i)
                try setBackup(next[i], at: backups[i])
            }
            guard try read(url) == previous else { throw BartopFileError.changedOnDisk }
            try data.write(to: url, options: .atomic)
        } catch {
            // Leave a retry with the previous history if a backup or the final replacement failed.
            for i in changed.reversed() { try? setBackup(old[i], at: backups[i]) }
            throw error
        }
    }

    private func setBackup(_ backup: BackupContents?, at url: URL) throws {
        if let backup {
            try backup.data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: backup.date], ofItemAtPath: url.path)
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func moveSettings(from source: URL, to destination: URL) throws {
        try prepareDirectory(for: destination)
        try Self.writes.withLock {
            let fm = FileManager.default
            var moved: [(from: URL, to: URL)] = []
            do {
                for i in 1...5 {
                    let backup = source.appendingPathExtension(String(i))
                    let target = destination.appendingPathExtension(String(i))
                    guard !fm.fileExists(atPath: target.path) else { throw BartopFileError.destinationInUse }
                    if fm.fileExists(atPath: backup.path) {
                        try fm.moveItem(at: backup, to: target)
                        moved.append((backup, target))
                    }
                }
                guard !fm.fileExists(atPath: destination.path) else { throw BartopFileError.destinationInUse }
                try fm.moveItem(at: source, to: destination)
            } catch {
                for file in moved.reversed() { try? fm.moveItem(at: file.to, to: file.from) }
                throw error
            }
        }
    }

    public func watch(_ url: URL, onChange: @escaping @Sendable () -> Void) throws -> @Sendable () -> Void {
        try prepareDirectory(for: url)
        let watch = try SettingsWatch(url: url, onChange: onChange)
        return { watch.cancel() }
    }
}

/// Directory events follow atomic replacements. The file source also sees in-place edits.
/// Source installation, replacement and cancellation are confined to the serial queue.
private final class SettingsWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.extrain.BarFlow.SettingsWatch")
    private let url: URL
    private let onChange: @Sendable () -> Void
    private var directory: (any DispatchSourceFileSystemObject)?
    private var file: (any DispatchSourceFileSystemObject)?

    init(url: URL, onChange: @escaping @Sendable () -> Void) throws {
        self.url = url
        self.onChange = onChange
        try queue.sync {
            let folder = url.deletingLastPathComponent()
            directory = try source(at: folder) { [weak self] in
                self?.watchFile()
                self?.onChange()
            }
            watchFile()
        }
    }

    private func source(at url: URL, handler: @escaping @Sendable () -> Void) throws -> any DispatchSourceFileSystemObject {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke], queue: queue)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.activate()
        return source
    }

    private func watchFile() {
        guard directory != nil else { return }
        file?.cancel()
        file = try? source(at: url, handler: onChange)
    }

    func cancel() {
        queue.sync {
            directory?.cancel()
            directory = nil
            file?.cancel()
            file = nil
        }
    }
}

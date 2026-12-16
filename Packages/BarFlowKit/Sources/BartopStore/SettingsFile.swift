import Foundation
import ItemIdentity

/// Everything that syncs between Macs through the settings file. One readable JSON file,
/// whole-file last writer wins. Per-Mac state lives in `MacState` and never goes into this file.
public struct SettingsFile: Codable, Equatable, Sendable {
    /// Bumped on every format change; a file from a newer BarFlow opens read-only.
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    /// In Settings order, which also sets the ⌃⌥1–9 shortcuts. At least one always exists.
    public var bartops: [Bartop]

    /// Shelf preferences and shortcut bindings, keyed by preference or action name.
    public var shelfSettings: [String: String]
    public var shortcuts: [String: String]

    /// Every Bartop shows the same Menu bar row; Bartops differ only in their Shelf and Hidden
    /// items. Rearranging the Menu bar costs about 0.6 s per moved item, so switching Bartops
    /// must not move anything. Items another Bartop had on the row go to the front of its Shelf.
    public func sharingMenuBar(from source: Int = 0) -> SettingsFile {
        guard bartops.indices.contains(source) else { return self }
        let row = bartops[source].menuBar
        let onRow = Set(row)
        var file = self
        for index in file.bartops.indices where index != source && file.bartops[index].menuBar != row {
            var bartop = file.bartops[index]
            let leaving = bartop.menuBar.filter { !onRow.contains($0) }
            bartop.shelf.removeAll(where: onRow.contains)
            bartop.hidden.removeAll(where: onRow.contains)
            bartop.shelf.insert(contentsOf: leaving.filter { !bartop.shelf.contains($0) && !bartop.hidden.contains($0) }, at: 0)
            bartop.menuBar = row
            file.bartops[index] = bartop
        }
        return file
    }

    public init(schemaVersion: Int = SettingsFile.currentSchemaVersion, bartops: [Bartop],
                shelfSettings: [String: String] = [:], shortcuts: [String: String] = [:]) {
        self.schemaVersion = schemaVersion
        self.bartops = bartops
        self.shelfSettings = shelfSettings
        self.shortcuts = shortcuts
    }

    /// The first nine cards have a ⌃⌥ digit shortcut in their current order.
    public func bartop(forShortcut digit: Int) -> Bartop? {
        guard (1...9).contains(digit), digit <= bartops.count else { return nil }
        return bartops[digit - 1]
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        bartops = try c.decode([Bartop].self, forKey: .bartops)
        guard !bartops.isEmpty else { throw LoadError.noBartops }
        guard Set(bartops.map(\.id)).count == bartops.count else { throw LoadError.duplicateBartopID }
        if schemaVersion == 1 {
            enum LegacyKeys: CodingKey { case watchedItems }
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let watched = try legacy.decode(Set<ItemKey>.self, forKey: .watchedItems)
            for i in bartops.indices { bartops[i].watchedItems = watched }
            schemaVersion = Self.currentSchemaVersion
        }
        shelfSettings = try c.decodeIfPresent([String: String].self, forKey: .shelfSettings) ?? [:]
        shortcuts = try c.decodeIfPresent([String: String].self, forKey: .shortcuts) ?? [:]

        // An older or hand-edited file can mention an item in only one Bartop.
        var seen = Set<ItemKey>()
        let placements = bartops.flatMap { $0.menuBar + $0.shelf + $0.hidden }
        let watched = bartops.flatMap(\.watchedItems).sorted { $0.description < $1.description }
        let keys = (placements + watched).filter { seen.insert($0).inserted }
        for i in bartops.indices { bartops[i].discover(keys) }
    }

    public enum LoadError: Error, Equatable {
        /// Requires an explicit recovery choice before this version of BarFlow can replace the file.
        case newerSchema(Int)
        case noBartops
        case duplicateBartopID
    }

    public static func decode(_ data: Data) throws -> SettingsFile {
        struct Header: Decodable { let schemaVersion: Int }
        let version = try JSONDecoder().decode(Header.self, from: data).schemaVersion
        guard version <= currentSchemaVersion else { throw LoadError.newerSchema(version) }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// State that belongs to this Mac only and never syncs.
public struct MacState: Codable, Equatable, Sendable {
    public var activeBartopID: UUID?
    public var spacing: SpacingPreset

    /// Local measurements in points, keyed by the name of the measurement.
    public var measurements: [String: Double]
    /// Nil uses Settings.json in this Mac's Application Support directory.
    public var settingsURL: URL?

    public init(activeBartopID: UUID? = nil, spacing: SpacingPreset = .default,
                measurements: [String: Double] = [:], settingsURL: URL? = nil) {
        self.activeBartopID = activeBartopID
        self.spacing = spacing
        self.measurements = measurements
        self.settingsURL = settingsURL
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        activeBartopID = try c.decodeIfPresent(UUID.self, forKey: .activeBartopID)
        spacing = try c.decode(SpacingPreset.self, forKey: .spacing)
        measurements = try c.decodeIfPresent([String: Double].self, forKey: .measurements) ?? [:]
        settingsURL = try c.decodeIfPresent(URL.self, forKey: .settingsURL)
    }
}

/// Item spacing presets. Values picked on the build Mac in build-start check 5.
public enum SpacingPreset: String, Codable, Sendable, CaseIterable {
    case `default`, compact, tight

    /// `NSStatusItemSpacing`. An item's width is its content plus this.
    public var spacing: Int {
        switch self {
        case .default: 16
        case .compact: 12
        case .tight: 4
        }
    }

    /// `NSStatusItemSelectionPadding`. Affects the highlight only, not the width.
    public var selectionPadding: Int {
        switch self {
        case .default: 16
        case .compact: 10
        case .tight: 4
        }
    }
}

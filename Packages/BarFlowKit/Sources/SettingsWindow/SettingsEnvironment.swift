import AppShell
import BartopStore
import Foundation

/// Supply the same store and registry used by the running app.
@MainActor
public protocol SettingsEnvironment {
    var store: BartopStore { get }
    var loginItem: any LaunchAtLoginControlling { get }
    var hotkeyRegistry: HotkeyRegistry { get }
    var appsToRelaunch: [SettingsApp] { get }
    var openingAnimations: [OpeningAnimationOption] { get }
    /// Whether `previewShelf()` can open the real Shelf, so the chosen animation can be seen there.
    var canPreviewShelf: Bool { get }
    func previewShelf()

    func arrangeSettings(for bartopID: UUID) -> ArrangeSettingsContent?

    /// Update BarFlow's own items and the spacing other apps will read on launch.
    func applySpacing(_ preset: SpacingPreset)
    func relaunch(_ apps: [SettingsApp])
}

extension SettingsEnvironment {
    public var openingAnimations: [OpeningAnimationOption] { [] }
    public var canPreviewShelf: Bool { false }
    public func previewShelf() {}
    public func arrangeSettings(for bartopID: UUID) -> ArrangeSettingsContent? { nil }
}

public struct SettingsApp: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.id = bundleID
        self.name = name
    }
}

public typealias ShelfOpening = AppShell.ShelfOpening

extension ShelfOpening {
    var title: String {
        switch self {
        case .hover: "Hover over the notch"
        case .click: "Click the notch"
        case .hotkeyOnly: "Shortcut only"
        }
    }
}

/// Typed projection of the synced settings for both Settings and its host.
public struct ShelfPreferences: Equatable, Sendable {
    public let opening: ShelfOpening
    public let openingAnimation: String
    public let isPinned: Bool
    public let staysVisibleWhileMenuOpen: Bool

    public init(settings: SettingsFile) {
        openingAnimation = settings.shelfSettings["openingAnimation"] ?? "liquid"
        opening = settings.shelfSettings["opening"].flatMap(ShelfOpening.init) ?? .hover
        isPinned = settings.shelfSettings["isPinned"] == "true"
        staysVisibleWhileMenuOpen = settings.shelfSettings["staysVisibleWhileMenuOpen"] == "true"
    }
}

extension HotkeySettings {
    public init(settings: SettingsFile) {
        self.init()
        if let value = settings.shortcuts["shelf"],
           let shortcut = try? JSONDecoder().decode(Shortcut.self, from: Data(value.utf8)) {
            shelfShortcut = shortcut
        }
        if let raw = settings.shortcuts["switcherModifiers"].flatMap(UInt32.init) {
            switcherModifiers = Shortcut.Modifiers(rawValue: raw)
        }
    }
}

enum ShelfChange {
    case opening(ShelfOpening), openingAnimation(String), pinned(Bool), staysVisibleWhileMenuOpen(Bool)
}

enum ShortcutChange: Equatable {
    case shelf(Shortcut), switcher(Shortcut.Modifiers)
}

extension BartopStore {
    // Read/modify/write in a single actor turn so concurrent settings edits keep unrelated keys.
    func setPreference(_ change: ShelfChange) throws {
        var values = snapshot.settings.shelfSettings
        switch change {
        case .openingAnimation(let id): values["openingAnimation"] = id
        case .opening(let mode): values["opening"] = mode.rawValue
        case .pinned(let value): values["isPinned"] = String(value)
        case .staysVisibleWhileMenuOpen(let value): values["staysVisibleWhileMenuOpen"] = String(value)
        }
        try setShelfSettings(values)
    }

    func setBinding(_ change: ShortcutChange) throws {
        var values = snapshot.settings.shortcuts
        switch change {
        case .shelf(let shortcut):
            values["shelf"] = String(decoding: try JSONEncoder().encode(shortcut), as: UTF8.self)
        case .switcher(let modifiers):
            values["switcherModifiers"] = String(modifiers.rawValue)
        }
        try setShortcuts(values)
    }
}

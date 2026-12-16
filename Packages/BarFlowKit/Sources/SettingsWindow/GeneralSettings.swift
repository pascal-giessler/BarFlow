import AppShell
import BartopStore
import Observation
import ServiceManagement

public enum WatchedItemReveal: String, Sendable {
    case badgeAndGlow, peek
}

public struct RevealPreferences: Equatable, Sendable {
    public let mode: WatchedItemReveal
    public let showsOwnIcon: Bool

    public init(settings: SettingsFile) {
        mode = settings.shelfSettings["watchedItemReveal"].flatMap(WatchedItemReveal.init) ?? .badgeAndGlow
        showsOwnIcon = settings.shelfSettings["showsOwnIcon"] != "false"
    }
}

extension BartopStore {
    func setRevealMode(_ mode: WatchedItemReveal) throws {
        var values = snapshot.settings.shelfSettings
        values["watchedItemReveal"] = mode.rawValue
        try setShelfSettings(values)
    }

    func setOwnIconVisible(_ visible: Bool) throws {
        var values = snapshot.settings.shelfSettings
        values["showsOwnIcon"] = String(visible)
        try setShelfSettings(values)
    }
}

@MainActor @Observable
final class GeneralSettingsModel {
    let environment: any SettingsEnvironment
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    private(set) var changingLogin = false
    private(set) var conflicts: [String] = []
    private var applied: HotkeySettings?
    private var recording = false

    init(environment: any SettingsEnvironment) {
        self.environment = environment
    }

    func refreshLogin() { loginStatus = environment.loginItem.status }

    func setLogin(_ enabled: Bool) async throws {
        guard !changingLogin else { return }
        changingLogin = true
        defer {
            refreshLogin()
            changingLogin = false
        }
        if enabled { try environment.loginItem.register() }
        else { try await environment.loginItem.unregister() }
    }

    func updateBindings(_ settings: HotkeySettings, retry: Bool = false) {
        guard applied != settings || retry else { return }
        applied = settings
        if !recording { registerBindings() }
    }

    func setRecording(_ value: Bool) {
        guard recording != value else { return }
        recording = value
        if value {
            // Let the focused recorder receive combinations currently owned by this app.
            conflicts = environment.hotkeyRegistry.stop().map(Self.describe)
        } else {
            registerBindings()
        }
    }

    private func registerBindings() {
        guard let applied else { return }
        conflicts = environment.hotkeyRegistry.apply(applied).map(Self.describe)
    }

    private static func describe(_ failure: HotkeyFailure) -> String {
        let action = switch failure.action {
        case .toggleShelf: "Shelf"
        case .nextBartop: "Next Bartop"
        case .previousBartop: "Previous Bartop"
        case .switchToBartop(let number): "Bartop \(number)"
        }
        let binding = "\(action): \(failure.shortcut.displayName)"
        switch failure.error as? HotkeyError {
        case .invalidModifiers:
            return "\(binding) needs a combination of Control, Option, Shift or Command."
        case .duplicateShortcut:
            return "\(binding) is already assigned to another shortcut."
        default:
            return "\(binding) is unavailable. Try a different shortcut or release it in the other app."
        }
    }

    func setPreference(_ change: ShelfChange) async throws {
        try await environment.store.setPreference(change)
    }

    func setShortcut(_ change: ShortcutChange) async throws {
        try await environment.store.setBinding(change)
        updateBindings(HotkeySettings(settings: await environment.store.snapshot.settings), retry: true)
    }
}

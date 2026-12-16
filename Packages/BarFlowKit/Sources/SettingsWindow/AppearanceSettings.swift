import BartopStore
import Observation
import SwiftUI

/// The host supplies the actual Shelf renderer across the Settings boundary.
@MainActor
public struct OpeningAnimationOption: Identifiable {
    public let id: String
    let title: String
    let preview: (Bool) -> AnyView
    /// Seconds the preview needs to close, then to open again.
    let replay: (closing: Double, opening: Double)

    public init<Preview: View>(id: String, title: String, replay: (closing: Double, opening: Double) = (0.3, 0.6),
                               preview: @escaping (Bool) -> Preview) {
        self.id = id
        self.title = title
        self.replay = replay
        self.preview = { AnyView(preview($0)) }
    }
}

@MainActor @Observable
final class AppearanceSettingsModel {
    private let environment: any SettingsEnvironment
    var selection: SpacingPreset?
    private(set) var relaunchList: [SettingsApp]?
    private(set) var applying = false

    init(environment: any SettingsEnvironment) { self.environment = environment }

    var animations: [OpeningAnimationOption] { environment.openingAnimations }
    var canPreviewShelf: Bool { environment.canPreviewShelf }
    func previewShelf() { environment.previewShelf() }

    func setAnimation(_ id: String) async throws {
        try await environment.store.setPreference(.openingAnimation(id))
    }

    func apply(current: SpacingPreset) async throws {
        guard !applying else { return }
        applying = true
        defer { applying = false }
        let preset = selection ?? current
        try await environment.store.setSpacing(preset)
        environment.applySpacing(preset)
        selection = nil
        relaunchList = environment.appsToRelaunch
    }

    func dismissList() { relaunchList = nil }

    func relaunch() {
        guard let apps = relaunchList, !apps.isEmpty else { return }
        relaunchList = nil
        environment.relaunch(apps)
    }
}

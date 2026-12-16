import Foundation
import Sparkle

@MainActor
final class Updater {
    private let controller: SPUStandardUpdaterController?

    init() {
        let bundle = Bundle.main
        let configured = ["SUFeedURL", "SUPublicEDKey"].allSatisfy { key in
            guard let value = bundle.object(forInfoDictionaryKey: key) as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        controller = configured
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
    }

    var checkForUpdates: (@MainActor () -> Void)? {
        guard let controller else { return nil }
        return { controller.checkForUpdates(nil) }
    }
}

import AppCoordinator
import AppKit

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator?
    private var updater: Updater?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        updater = Updater()
        let coordinator = AppCoordinator(checkForUpdates: updater?.checkForUpdates)
        self.coordinator = coordinator
        coordinator.start()
        BarFlowShortcuts.coordinator = coordinator
    }

    /// Opening BarFlow again from Finder or Spotlight opens Settings while its Menu bar icon is
    /// hidden, so hiding the icon can never lock anyone out of Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.handleReopen() != true
    }
}

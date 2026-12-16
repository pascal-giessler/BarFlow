import AppShell
import AppKit
import ItemImages

@MainActor
protocol AppEvents: AnyObject {
    var hasCompletedFirstLaunch: Bool { get set }
    var screenRecording: Bool { get }
    func updateHotkeys(_ settings: HotkeySettings)
    func watchScreenRecording(_ watching: Bool, changed: @escaping @MainActor () -> Void)
    func start(hotkey: @escaping @MainActor (HotkeyAction) -> Void, managerChanged: @escaping @MainActor (ManagerState) -> Void,
               accessibilityChanged: @escaping @MainActor (Bool) -> Void,
               environmentChanged: @escaping @MainActor (ItemWatchEnvironment) -> Void)
    func requestAccessibility()
    func watchPermission(_ watching: Bool)
    func modifierListener() throws -> any SwitcherInputListening
}

@MainActor
final class SystemAppEvents: AppEvents {
    private var pressed: (@MainActor (HotkeyAction) -> Void)?
    private(set) lazy var hotkeyRegistry = HotkeyRegistry { [weak self] in self?.pressed?($0) }
    private var appearanceObservation: NSKeyValueObservation?
    private var notifications: [(NotificationCenter, NSObjectProtocol)] = []
    private var environment = WatchEnvironment()
    private var environmentChanged: (@MainActor (ItemWatchEnvironment) -> Void)?
    private var wallpapers: [URL?] = []
    private let scheduler = CoalescedScheduler()
    private var screenRecordingJob: UUID?
    var screenRecording: Bool { SystemPermissionProbe().grants().screenRecording }
    private var managers: MenuBarManagerMonitor?
    private var permissions: PermissionMonitor?
    private let engineName: String

    init(engineName: String) { self.engineName = engineName }

    var hasCompletedFirstLaunch: Bool {
        get { UserDefaults.standard.bool(forKey: "HasCompletedFirstLaunch") }
        set { UserDefaults.standard.set(newValue, forKey: "HasCompletedFirstLaunch") }
    }

    func start(hotkey: @escaping @MainActor (HotkeyAction) -> Void, managerChanged: @escaping @MainActor (ManagerState) -> Void,
               accessibilityChanged: @escaping @MainActor (Bool) -> Void,
               environmentChanged: @escaping @MainActor (ItemWatchEnvironment) -> Void) {
        managers = MenuBarManagerMonitor(onChange: managerChanged)
        permissions = PermissionMonitor(scheduler: scheduler) { grants in
            accessibilityChanged(grants.accessibility)
        }
        permissions?.startDiagnostics(engine: engineName)
        pressed = hotkey
        updateHotkeys(HotkeySettings())
        self.environmentChanged = environmentChanged
        environment.displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.environment.appearance.isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                environmentChanged(self.environment)
            }
        }
        observe(NSApplication.didChangeScreenParametersNotification, in: .default) { $0.appearance.displayRevision &+= 1 }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.screensDidSleepNotification, in: workspace) { $0.displayAsleep = true }
        observe(NSWorkspace.screensDidWakeNotification, in: workspace) { $0.displayAsleep = false }
    }

    private func observe(_ name: Notification.Name, in center: NotificationCenter,
                         update: @escaping @MainActor (inout WatchEnvironment) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                update(&self.environment)
                self.environmentChanged?(self.environment)
            }
        }
        notifications.append((center, token))
    }

    isolated deinit { for (center, token) in notifications { center.removeObserver(token) } }

    func updateHotkeys(_ settings: HotkeySettings) {
        for failure in hotkeyRegistry.apply(settings) {
            coordinatorLog.error("Registering \(String(describing: failure.action)): \(String(describing: failure.error))")
        }
    }

    func watchScreenRecording(_ watching: Bool, changed: @escaping @MainActor () -> Void) {
        if let screenRecordingJob { scheduler.cancel(screenRecordingJob) }
        screenRecordingJob = nil
        guard watching else { return }
        wallpapers = NSScreen.screens.map { NSWorkspace.shared.desktopImageURL(for: $0) }
        screenRecordingJob = scheduler.schedule(every: 5, cadence: .powerAdjusted) { [weak self] in
            guard let self else { return }
            let current = NSScreen.screens.map { NSWorkspace.shared.desktopImageURL(for: $0) }
            if current != wallpapers {
                wallpapers = current
                environment.appearance.wallpaperRevision &+= 1
                environmentChanged?(environment)
            }
            changed()
        }
    }

    func requestAccessibility() { SystemPermissionActions().requestAccessibility() }
    func watchPermission(_ watching: Bool) {
        if watching { permissions?.beginWatching() } else { permissions?.endWatching() }
    }
    func modifierListener() throws -> any SwitcherInputListening { try ModifierEventTap() }
}

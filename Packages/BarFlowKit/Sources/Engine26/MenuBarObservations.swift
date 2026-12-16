import AppKit

struct BackstopCadence {
    private var lastActivity: ContinuousClock.Instant?
    private(set) var seconds: TimeInterval = 3

    mutating func update(at now: ContinuousClock.Instant, activity: Bool) {
        if activity || lastActivity == nil { lastActivity = now }
        seconds = now - (lastActivity ?? now) >= .seconds(60) ? 15 : 3
    }
}

enum MenuBarEvent: Sendable {
    case backstop, interaction, discovery, invalidateAll
}

@MainActor final class MenuBarObservations {
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private(set) var backstop: Timer?
    private let refresh: @MainActor @Sendable (MenuBarEvent) -> Void

    enum Pause { case locked, displaysAsleep, inactive }
    private var pauses: Set<Pause>
    private var interval = BackstopCadence().seconds
    var isPaused: Bool { !pauses.isEmpty }

    convenience init(refresh: @escaping @MainActor @Sendable (MenuBarEvent) -> Void) {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        var pauses = Set<Pause>()
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { pauses.insert(.locked) }
        if session?[kCGSessionOnConsoleKey as String] as? Bool == false { pauses.insert(.inactive) }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { pauses.insert(.displaysAsleep) }
        self.init(workspace: NSWorkspace.shared.notificationCenter, local: .default,
                  distributed: DistributedNotificationCenter.default(), pauses: pauses, refresh: refresh)
    }

    init(workspace: NotificationCenter, local: NotificationCenter, distributed: NotificationCenter,
         pauses: Set<Pause> = [], refresh: @escaping @MainActor @Sendable (MenuBarEvent) -> Void) {
        self.refresh = refresh
        self.pauses = pauses
        setInterval(interval)
        observe(workspace, NSWorkspace.didLaunchApplicationNotification, .discovery)
        observe(workspace, NSWorkspace.didTerminateApplicationNotification, .discovery)
        observe(workspace, NSWorkspace.didWakeNotification, .invalidateAll)
        observe(local, NSApplication.didChangeScreenParametersNotification, .invalidateAll)
        observe(local, NSApplication.didBecomeActiveNotification, .interaction)
        observe(local, NSMenu.didBeginTrackingNotification, .interaction)
        observe(local, NSWindow.didBecomeKeyNotification, .interaction)
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.pause(.displaysAsleep) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.resume(.displaysAsleep) }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.pause(.inactive) }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.resume(.inactive) }
        observe(distributed, .init("com.apple.screenIsLocked")) { $0.pause(.locked) }
        observe(distributed, .init("com.apple.screenIsUnlocked")) { $0.resume(.locked) }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: MenuBarEvent) {
        observe(center, name) { if !$0.isPaused { $0.refresh(event) } }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         perform: @escaping @MainActor @Sendable (MenuBarObservations) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { perform(self) } }
        }
        observers.append((center, token))
    }

    private func pause(_ reason: Pause) {
        pauses.insert(reason)
        backstop?.invalidate()
        backstop = nil
    }

    private func resume(_ reason: Pause) {
        guard pauses.remove(reason) != nil, !isPaused else { return }
        setInterval(interval)
        refresh(.invalidateAll)
    }

    func setInterval(_ seconds: TimeInterval) {
        interval = seconds
        guard !isPaused else { return }
        backstop?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { [refresh] _ in
            MainActor.assumeIsolated { refresh(.backstop) }
        }
        timer.tolerance = seconds / 10
        RunLoop.main.add(timer, forMode: .common)
        backstop = timer
    }

    isolated deinit {
        backstop?.invalidate()
        for (center, token) in observers { center.removeObserver(token) }
    }
}

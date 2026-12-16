import AppKit
import ItemIdentity
import Observation

public enum ManagerState: Equatable, Sendable {
    case resumed
    case pausedForManager(String)
    case pausedForOrderChanges

    public var pauseReason: String? {
        switch self {
        case .resumed: nil
        case let .pausedForManager(app): "Paused because \(app) is running"
        case .pausedForOrderChanges: "Another app seems to be moving menu bar items"
        }
    }
}

public enum OrderChangeCause: Sendable { case barFlow, userCommandDrag, consistentWithBartop, unexplained }

struct RunningApp: Sendable {
    let pid: pid_t
    let bundleID: String?
    let name: String?

    var managerName: String? {
        switch bundleID?.lowercased() {
        case "com.jordanbaird.ice": "Ice"
        case let id? where id.hasPrefix("com.surteesstudios.bartender"): "Bartender"
        case "com.dwarvesv.minimalbar": "Hidden Bar"
        case "com.mortennn.dozer": "Dozer"
        case "net.matthewpalmer.vanilla": "Vanilla"
        default: name?.localizedCaseInsensitiveContains("Thaw") == true ? "Thaw" : nil
        }
    }
}

private extension RunningApp {
    init(_ app: NSRunningApplication) {
        self.init(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName)
    }
}

@MainActor
protocol RunningAppMonitoring {
    var runningApps: [RunningApp] { get }
    func observeChanges(_ changed: @escaping @MainActor () -> Void)
}

@MainActor
private final class WorkspaceApps: RunningAppMonitoring {
    private let workspace = NSWorkspace.shared
    private let observations = NotificationObservations()
    private var runningApplicationsObservation: NSKeyValueObservation?

    var runningApps: [RunningApp] {
        workspace.runningApplications.map(RunningApp.init)
    }

    func observeChanges(_ changed: @escaping @MainActor () -> Void) {
        observations.observe(NSWorkspace.didLaunchApplicationNotification, in: workspace.notificationCenter, perform: changed)
        observations.observe(NSWorkspace.didTerminateApplicationNotification, in: workspace.notificationCenter, perform: changed)
        // NSWorkspace omits LSUIElement apps from launch/terminate notifications. They do
        // appear in runningApplications, whose KVO updates arrive on the main run loop.
        runningApplicationsObservation = workspace.observe(\.runningApplications) { _, _ in
            MainActor.assumeIsolated { changed() }
        }
    }
}

@MainActor @Observable
public final class MenuBarManagerMonitor {
    public private(set) var state = ManagerState.resumed
    private let apps: (any RunningAppMonitoring)?
    private let now: () -> TimeInterval
    private let onChange: (ManagerState) -> Void
    @ObservationIgnored private var lastOrder: [ItemKey] = []
    @ObservationIgnored private var unexplainedChanges: [TimeInterval] = []

    /// Turn off workspace observation when the caller already supplies running-manager updates.
    public convenience init(observeRunningApps: Bool = true, onChange: @escaping @MainActor (ManagerState) -> Void = { _ in }) {
        self.init(apps: observeRunningApps ? WorkspaceApps() : nil, now: { ProcessInfo.processInfo.systemUptime }, onChange: onChange)
    }

    init(apps: (any RunningAppMonitoring)?, now: @escaping () -> TimeInterval,
         onChange: @escaping @MainActor (ManagerState) -> Void = { _ in }) {
        self.apps = apps
        self.now = now
        self.onChange = onChange
        apps?.observeChanges { [weak self] in self?.refreshRunningApps() }
        refreshRunningApps()
    }

    private func refreshRunningApps() {
        if let name = apps?.runningApps.compactMap(\.managerName).min() {
            updateManagerState(.pausedForManager(name))
        } else if case .pausedForManager = state {
            updateManagerState(.resumed)
        }
    }

    /// The coordinator also receives known managers through AppEvents' workspace observer.
    public func updateManagerState(_ next: ManagerState) {
        guard next != state else { return }
        unexplainedChanges.removeAll()
        state = next
        onChange(next)
    }

    /// Supply the catalog's left-to-right keys. Frame jitter and apps appearing or quitting
    /// leave the relative order of surviving Menu bar items unchanged.
    public func observeOrder(_ order: [ItemKey], cause: OrderChangeCause) {
        observeOrder(order) { _, _ in cause }
    }

    /// Classify changes using only Menu bar items identifiable in both samples.
    public func observeOrder(_ order: [ItemKey], cause: ([ItemKey], [ItemKey]) -> OrderChangeCause) {
        let previous = lastOrder
        lastOrder = order
        guard state == .resumed, order != previous else { return }
        // Two processes can currently share an ItemKey. Only compare identifiable survivors.
        let shared = uniqueKeys(in: order).intersection(uniqueKeys(in: previous))
        let before = previous.filter(shared.contains)
        let after = order.filter(shared.contains)
        guard before != after, cause(before, after) == .unexplained else { return }
        let time = now()
        unexplainedChanges.removeAll { time - $0 > 60 }
        unexplainedChanges.append(time)
        if unexplainedChanges.count >= 3 {
            updateManagerState(.pausedForOrderChanges)
        }
    }

    private func uniqueKeys(in order: [ItemKey]) -> Set<ItemKey> {
        var seen: Set<ItemKey> = []
        var ambiguous: Set<ItemKey> = []
        for key in order where !seen.insert(key).inserted { ambiguous.insert(key) }
        return seen.subtracting(ambiguous)
    }

    /// Resolve the selected manager again when the menu action runs, including multiple instances.
    public static func requestQuit(of name: String) {
        for app in NSWorkspace.shared.runningApplications where RunningApp(app).managerName == name {
            app.terminate()
        }
    }

    /// The user can retry after an unexplained pause. A running known manager still takes precedence.
    public func resumeAfterOrderChanges() {
        unexplainedChanges.removeAll()
        if state == .pausedForOrderChanges { updateManagerState(.resumed) }
    }
}

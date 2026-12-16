import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Observation
import OSLog

public struct PermissionGrants: Equatable, Sendable {
    public let accessibility: Bool
    public let screenRecording: Bool

    fileprivate var description: String {
        "Accessibility=\(accessibility) Screen Recording=\(screenRecording)"
    }

    public init(accessibility: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.screenRecording = screenRecording
    }
}

@MainActor
public protocol PermissionProbing {
    func grants() -> PermissionGrants
}

public struct SystemPermissionProbe: PermissionProbing {
    public init() {}

    public func grants() -> PermissionGrants {
        PermissionGrants(accessibility: AXIsProcessTrusted(), screenRecording: CGPreflightScreenCaptureAccess())
    }
}

/// A probe is always passive. The app invokes these actions only in response to a user gesture.
@MainActor
public protocol PermissionRequesting {
    func requestAccessibility()
    func openSettings(for permission: PrivacyPermission) -> Bool
}

public enum PrivacyPermission: String, Sendable {
    case accessibility = "Privacy_Accessibility"
    case screenRecording = "Privacy_ScreenCapture"
}

public struct SystemPermissionActions: PermissionRequesting {
    public init() {}

    public func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    public func openSettings(for permission: PrivacyPermission) -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(permission.rawValue)") else { return false }
        return NSWorkspace.shared.open(url)
    }
}

/// Check at launch and activation. Diagnostics use the shared scheduler, with faster checks during a visible ask.
@MainActor @Observable
public final class PermissionMonitor {
    public private(set) var grants: PermissionGrants
    private let probe: any PermissionProbing
    private let scheduler: any PeriodicScheduling
    private let observations = NotificationObservations()
    private let onChange: @MainActor (PermissionGrants) -> Void
    @ObservationIgnored private var polling: UUID?
    @ObservationIgnored private var notice: ((String) -> Void)?
    @ObservationIgnored private var backstop: UUID?

    public init(scheduler: any PeriodicScheduling, probe: any PermissionProbing = SystemPermissionProbe(),
                activationCenter: NotificationCenter = .default,
                onChange: @escaping @MainActor (PermissionGrants) -> Void = { _ in }) {
        self.scheduler = scheduler
        self.probe = probe
        self.grants = probe.grants()
        self.onChange = onChange
        observations.observe(NSApplication.didBecomeActiveNotification, in: activationCenter) { [weak self] in
            self?.refresh()
        }
    }

    package func startDiagnostics(engine: String) {
        let log = Logger(subsystem: "io.extrain.BarFlow", category: "Launch")
        startDiagnostics(engine: engine, info: .current()) { message in
            log.notice("\(message, privacy: .public)")
        }
    }

    func startDiagnostics(engine: String, info: LaunchInfo, notice: @escaping (String) -> Void) {
        guard backstop == nil else { return }
        self.notice = notice
        notice("Launch version=\(info.version) build=\(info.build) path=\(info.path) team=\(info.team ?? "unknown") engine=\(engine)")
        notice("Permissions at launch \(grants.description)")
        // An accessory app may never become active when the user changes System Settings.
        backstop = scheduler.schedule(every: 5, cadence: .powerAdjusted) { [weak self] in self?.refresh() }
    }

    public func beginWatching() {
        guard polling == nil else { return }
        polling = scheduler.schedule(every: 1, cadence: .visiblePermissionAsk) { [weak self] in self?.refresh() }
        refresh()
    }

    public func endWatching() {
        guard let polling else { return }
        scheduler.cancel(polling)
        self.polling = nil
    }

    private func refresh() {
        let current = probe.grants()
        guard current != grants else { return }
        grants = current
        notice?("Permissions changed \(current.description)")
        onChange(current)
    }

    isolated deinit {
        endWatching()
        if let backstop { scheduler.cancel(backstop) }
    }
}

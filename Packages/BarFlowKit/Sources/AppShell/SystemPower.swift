import AppKit
import CoreGraphics
import IOKit.ps

@MainActor
final class SchedulerPowerMonitor {
    private(set) var state = SchedulerPowerState()
    var changed: ((SchedulerPowerState) -> Void)?
    private let observations = NotificationObservations()
    private var batterySource: CFRunLoopSource?

    init() {
        let workspace = NSWorkspace.shared.notificationCenter
        observations.observe(NSWorkspace.screensDidSleepNotification, in: workspace) { [weak self] in
            self?.set(\.displayAsleep, true)
        }
        observations.observe(NSWorkspace.screensDidWakeNotification, in: workspace) { [weak self] in
            self?.set(\.displayAsleep, false)
        }
        let distributed = DistributedNotificationCenter.default()
        observations.observe(.init("com.apple.screenIsLocked"), in: distributed) { [weak self] in
            self?.set(\.screenLocked, true)
        }
        observations.observe(.init("com.apple.screenIsUnlocked"), in: distributed) { [weak self] in
            self?.set(\.screenLocked, false)
        }
        observations.observe(.NSProcessInfoPowerStateDidChange) { [weak self] in self?.refreshPower() }
        observations.observe(ProcessInfo.thermalStateDidChangeNotification) { [weak self] in self?.refreshPower() }
        batterySource = IOPSNotificationCreateRunLoopSource({ info in
            guard let info else { return }
            let monitor = Unmanaged<SchedulerPowerMonitor>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refreshPower() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let batterySource { CFRunLoopAddSource(CFRunLoopGetMain(), batterySource, .commonModes) }

        state.displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        state.screenLocked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        refreshPower()
    }

    private func refreshPower() {
        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            state.onBattery = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue
        }
        state.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        state.thermalState = ProcessInfo.processInfo.thermalState
        changed?(state)
    }

    private func set(_ key: WritableKeyPath<SchedulerPowerState, Bool>, _ value: Bool) {
        state[keyPath: key] = value
        changed?(state)
    }

    isolated deinit { if let batterySource { CFRunLoopSourceInvalidate(batterySource) } }
}

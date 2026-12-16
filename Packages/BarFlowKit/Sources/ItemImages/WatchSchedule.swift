import Foundation
import IOKit.ps

public enum WatchPowerState: Sendable {
    case externalPower, battery, constrained

    public static func current() -> Self {
        let process = ProcessInfo.processInfo
        if process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical {
            return .constrained
        }
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else {
            return .battery
        }
        return source as String == kIOPMACPowerKey ? .externalPower : .battery
    }
}

public enum WatchMode: Sendable {
    case changes, blinkDetection

    func interval(on power: WatchPowerState) -> Duration {
        switch power {
        case .constrained: .seconds(5)
        case .battery: .seconds(2)
        case .externalPower: self == .blinkDetection ? .milliseconds(250) : .seconds(1)
        }
    }
}

/// Supply current values when the shell receives workspace, display or catalog updates.
public struct WatchEnvironment: Equatable, Sendable {
    public struct Appearance: Equatable, Sendable {
        public var isDark = false
        /// Increment on wallpaper or display configuration changes, even for the same display ID.
        public var wallpaperRevision: UInt64 = 0
        public var displayRevision: UInt64 = 0
        public init() {}
    }

    public var appearance = Appearance()
    public var displayAsleep = false
    public var locked = false
    public var fullScreenSpace = false
    /// From the current ItemCatalog.
    public var menuBarHidden = false

    public init() {}

    var paused: Bool { displayAsleep || locked || fullScreenSpace || menuBarHidden }

    func requiresNewBaseline(comparedTo previous: Self) -> Bool {
        appearance != previous.appearance || paused != previous.paused
    }
}

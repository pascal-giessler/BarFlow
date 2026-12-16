import AppKit
import BartopStore

enum RecoveryChoice { case restoreLatest, startFresh, quit }

@MainActor
protocol CoordinatorAlerts {
    func recoveryChoice(for status: SettingsFileStatus, latest: SettingsBackup?) -> RecoveryChoice
    func recoveryFailed(_ error: any Error)
    func explainScreenRecording()
    func quit()
}

@MainActor
struct AppKitCoordinatorAlerts: CoordinatorAlerts {
    func recoveryChoice(for status: SettingsFileStatus, latest: SettingsBackup?) -> RecoveryChoice {
        let alert = NSAlert()
        alert.messageText = "Recover Settings.json?"
        let reason = if case .newerSchema = status {
            "A newer version of BarFlow saved this file."
        } else {
            "BarFlow can’t read this file."
        }
        let history = latest.map { "The latest usable backup is from \($0.date.formatted())." }
            ?? "No usable backup is available."
        alert.informativeText = "\(reason) \(history) Starting fresh creates a Main Bartop from your current Menu bar."
        alert.addButton(withTitle: "Restore latest backup").isEnabled = latest != nil
        let fresh = alert.addButton(withTitle: "Start fresh")
        fresh.hasDestructiveAction = true
        alert.addButton(withTitle: "Quit").keyEquivalent = "\u{1B}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .restoreLatest
        case .alertSecondButtonReturn: return .startFresh
        default: return .quit
        }
    }

    func recoveryFailed(_ error: any Error) {
        let alert = NSAlert()
        alert.messageText = "Couldn’t recover Settings.json"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    func explainScreenRecording() {
        let alert = NSAlert()
        alert.messageText = "Watching for changes needs Screen Recording"
        alert.informativeText = "Allow BarFlow in System Settings under Privacy & Security → Screen & System Audio Recording. BarFlow can watch a Menu bar item while it sits behind the notch."
        alert.runModal()
    }

    func quit() { NSApplication.shared.terminate(nil) }
}

import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppShell

@MainActor
private final class FakeWorkspace: RunningAppMonitoring {
    var runningApps: [RunningApp] = []
    var changed: (@MainActor () -> Void)?

    func observeChanges(_ changed: @escaping @MainActor () -> Void) { self.changed = changed }

    func launch(_ app: RunningApp) {
        runningApps.append(app)
        changed?()
    }

    func quit(_ pid: pid_t) {
        runningApps.removeAll { $0.pid == pid }
        changed?()
    }
}

@Suite @MainActor struct MenuBarManagerTests {
    @Test func launchSnapshotMultipleInstancesAndQuit() {
        let apps = FakeWorkspace()
        apps.runningApps = [RunningApp(pid: 1, bundleID: "com.jordanbaird.Ice", name: nil)]
        var changes: [ManagerState] = []
        let monitor = MenuBarManagerMonitor(apps: apps, now: { 0 }) { changes.append($0) }
        #expect(monitor.state == .pausedForManager("Ice"))
        apps.launch(RunningApp(pid: 2, bundleID: "example.new", name: "THAW Beta"))
        apps.launch(RunningApp(pid: 3, bundleID: "com.jordanbaird.Ice", name: "Ice"))
        apps.quit(1)
        #expect(changes == [.pausedForManager("Ice")])
        apps.quit(3)
        #expect(monitor.state == .pausedForManager("Thaw"))
        apps.quit(2)
        apps.quit(2)
        #expect(changes == [.pausedForManager("Ice"), .pausedForManager("Thaw"), .resumed])
    }

    @Test func knownBundleIdentifiers() {
        for (id, name) in [
            ("com.surteesstudios.Bartender", "Bartender"), ("com.surteesstudios.Bartender-setapp", "Bartender"),
            ("com.dwarvesv.minimalbar", "Hidden Bar"), ("com.mortennn.Dozer", "Dozer"),
            ("net.matthewpalmer.Vanilla", "Vanilla"),
        ] {
            #expect(RunningApp(pid: 42, bundleID: id, name: nil).managerName == name)
        }
        #expect(RunningApp(pid: 42, bundleID: "example.Ice", name: "Ice").managerName == nil)
    }

    @Test func bartenderFamilyPausesAndResumes() {
        let apps = FakeWorkspace()
        let monitor = MenuBarManagerMonitor(apps: apps, now: { 0 })
        apps.launch(RunningApp(pid: 6, bundleID: "com.surteesstudios.Bartender6", name: nil))
        #expect(monitor.state == .pausedForManager("Bartender"))
        apps.quit(6)
        #expect(monitor.state == .resumed)
    }

    @Test func threeUnexplainedRelativeOrderChangesWithinSixtySeconds() {
        var time: TimeInterval = 0
        let monitor = MenuBarManagerMonitor(apps: FakeWorkspace(), now: { time })
        let first = ItemKey.app("first"), second = ItemKey.app("second")
        let order = [first, second], reversed = [second, first]
        monitor.observeOrder(order, cause: .unexplained)
        monitor.observeOrder(reversed, cause: .unexplained)  // outside the final window
        time = 2
        monitor.observeOrder(order, cause: .unexplained)
        time = 61
        monitor.observeOrder(reversed, cause: .unexplained)
        #expect(monitor.state == .resumed)
        monitor.observeOrder(order, cause: .barFlow)
        monitor.observeOrder(reversed, cause: .userCommandDrag)
        #expect(monitor.state == .resumed)
        time = 62
        monitor.observeOrder(order, cause: .unexplained)
        #expect(monitor.state.pauseReason == "Another app seems to be moving menu bar items")
        monitor.resumeAfterOrderChanges()
        monitor.observeOrder(reversed, cause: .unexplained)
        #expect(monitor.state == .resumed)
    }

    @Test func redrawJitterAndMembershipChangesPreserveRelativeOrder() {
        let monitor = MenuBarManagerMonitor(apps: FakeWorkspace(), now: { 0 })
        let growth = ItemKey.app("disk-growth"), clock = ItemKey.system("clock")
        for sample in 0..<8 {
            let item = MenuBarItem(key: growth, appName: "Disk Growth", title: nil,
                                   frame: CGRect(x: sample.isMultiple(of: 2) ? 0 : 46, y: 0, width: 20, height: 33), zone: .visible)
            let fixed = MenuBarItem(key: clock, appName: "Clock", title: nil,
                                    frame: CGRect(x: 200, y: 0, width: 50, height: 33), zone: .visible)
            let catalog = ItemCatalog(items: [item, fixed])
            monitor.observeOrder(catalog.items.map(\.key), cause: .unexplained)
            monitor.observeOrder([growth, .app("temporary"), clock], cause: .unexplained)
            monitor.observeOrder([growth, growth, clock], cause: .unexplained)
        }
        #expect(monitor.state == .resumed)
    }
}

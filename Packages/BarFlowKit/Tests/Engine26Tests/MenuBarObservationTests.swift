import AppKit
import ItemIdentity
import Testing
@testable import Engine26

@MainActor @Suite struct MenuBarObservationTests {
    @Test func launchDiscoversAnItemAndTerminationRemovesIt() async throws {
        let workspace = NotificationCenter()
        let local = NotificationCenter()
        var events: [MenuBarEvent] = []
        let observations = MenuBarObservations(workspace: workspace, local: local, distributed: NotificationCenter()) {
            events.append($0)
        }
        let bar = window(1, x: 0, layer: 24)
        let system = FakeMenuBar(fixtureInput([], windows: [bar]))
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock {
            $0.snapshot = fixtureInput([editor], windows: [bar, window(2, pid: editor.pid)])
            $0.children[editor] = [child(0, x: 507)]
        }
        local.post(name: NSMenu.didBeginTrackingNotification, object: nil)
        await engine.refresh(try #require(events.last))
        #expect(system.state.withLock { $0.inputs == 1 && $0.trackedReads == 1 })
        workspace.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        await engine.refresh(try #require(events.last))
        #expect(await engine.currentCatalog()[.app(editor.bundleID)] != nil)
        system.state.withLock { $0.snapshot = fixtureInput([], windows: [bar]) }
        workspace.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        await engine.refresh(try #require(events.last))
        #expect(await engine.currentCatalog().items.isEmpty)
        #expect(system.state.withLock { $0.inputs == 3 && $0.trackedReads == 1 })
        #expect(observations.backstop?.isValid == true)
    }

    @Test func sessionInactivityPausesAndResumesWithFullRefresh() async throws {
        let system = FakeMenuBar(fixtureInput(windows: [window(1)]), children: [editor: [child(0, x: 507)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        let workspace = NotificationCenter()
        var events: [MenuBarEvent] = []
        let observations = MenuBarObservations(workspace: workspace, local: NotificationCenter(),
                                               distributed: NotificationCenter()) { events.append($0) }
        let original = observations.backstop
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(original?.isValid == false)
        observations.setInterval(15)
        #expect(observations.backstop == nil)
        workspace.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        #expect(events.isEmpty)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(events == [.invalidateAll])
        #expect(observations.backstop?.isValid == true)
        await engine.refresh(try #require(events.first))
        #expect(system.state.withLock { $0.inputs == 2 && $0.trackedReads == 0 && $0.reads[editor] == 2 })
    }

    @Test func unlockingAndWakingMustBothFinishBeforePollingResumes() {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let local = NotificationCenter()
        var events: [MenuBarEvent] = []
        let observations = MenuBarObservations(workspace: workspace, local: local, distributed: distributed) {
            events.append($0)
        }
        let original = observations.backstop
        distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
        #expect(original?.isValid == false)
        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        distributed.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        local.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(observations.backstop == nil && events.isEmpty)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(events == [.invalidateAll])
        observations.backstop?.fire()
        #expect(events == [.invalidateAll, .backstop])
    }

    @Test func startsPausedAndInvalidatesOnWakeAndScreenChange() {
        let workspace = NotificationCenter()
        let local = NotificationCenter()
        var events: [MenuBarEvent] = []
        let observations = MenuBarObservations(workspace: workspace, local: local,
                                               distributed: NotificationCenter(), pauses: [.displaysAsleep]) {
            events.append($0)
        }
        #expect(observations.backstop == nil)
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        local.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(events == [.invalidateAll, .invalidateAll, .invalidateAll])
        #expect(observations.backstop?.isValid == true)
    }
}

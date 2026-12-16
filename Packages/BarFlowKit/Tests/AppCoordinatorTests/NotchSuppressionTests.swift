import BartopStore
import Foundation
import ItemEngine
import Shelf
@testable import AppShell
import Testing
@testable import AppCoordinator

@MainActor private final class Moving: BartopApplying {
    var isApplying = true
    var lastApplyEnded: ContinuousClock.Instant?
    func invalidate() {}
    func apply(_ snapshot: BartopSnapshot, catalog: ItemCatalog, capabilities: EngineCapabilities) {}
}

@MainActor @Test func notchSuppressionCoversBatchAndGrace() {
    let applier = Moving()
    let end = ContinuousClock.now
    #expect(applier.suppressesNotch(at: end))
    applier.isApplying = false
    applier.lastApplyEnded = end
    #expect(applier.suppressesNotch(at: end + .milliseconds(249)))
    #expect(!applier.suppressesNotch(at: end + .milliseconds(250)))
}

@MainActor private final class FakePointer: NotchEvents {
    var point = CGPoint(x: 720, y: 899)
    var buttons = 0
    var handler: (@MainActor (NotchTrigger.Input) -> Void)?
    var fire: (@MainActor () -> Void)?
    func monitor(_ receive: @escaping @MainActor (NotchTrigger.Input) -> Void) -> () -> Void {
        handler = receive
        return { self.handler = nil }
    }
}

@MainActor @Test func coordinatorAppliesOpeningPreferencesLive() async throws {
    let files = MemoryFiles()
    let store = try await BartopStore.open(visible: [], behindNotch: [], applicationSupport: files.directory, files: files)
    let engine = FakeEngine()
    let shelf = FakeShelf()
    let pointer = FakePointer()
    let zone = NotchZone(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                         primaryTop: 900, notch: 640...800, barHeight: 33)
    let notch = NotchTrigger(events: pointer, hit: { zone.contains($0) ? zone : nil }) { _, fire in
        pointer.fire = fire
        return { pointer.fire = nil }
    }
    let coordinator = AppCoordinator(engine: engine, shelf: shelf, menu: FakeMenu(), events: FakeEvents(),
                                     applier: RecordingApplier(), notch: notch, alerts: FakeAlerts(),
                                     makeSettings: { _, _, _ in WindowlessSettings() }, openStore: { _, _ in store },
                                     makeSwitcher: { _ in WindowlessSwitcher() })
    func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
    coordinator.start()
    defer { withExtendedLifetime(coordinator) {} }
    engine.publish(ItemCatalog(items: [], geometry: zone.geometry))
    try await waitFor { pointer.handler != nil }
    pointer.handler?(.moved)
    try #require(pointer.fire != nil)
    try await store.setShelfSettings(["opening": "click", "openingAnimation": "spring"])
    try await waitFor { shelf.settings.openingAnimation == .spring }
    #expect(pointer.fire == nil)
    engine.publish(ItemCatalog(items: [], menuBarHidden: true, geometry: zone.geometry))
    try await waitFor { shelf.catalog.menuBarHidden }
    pointer.handler?(.leftDown)
    #expect(!shelf.isVisible)
    engine.publish(ItemCatalog(items: [], geometry: zone.geometry))
    try await waitFor { !shelf.catalog.menuBarHidden }
    pointer.handler?(.leftDown)
    #expect(shelf.presentations == 1)
    try await store.setShelfSettings(["opening": "hotkeyOnly", "openingAnimation": "unknown"])
    try await waitFor { pointer.handler == nil }
    #expect(shelf.settings.openingAnimation == .liquid)
}

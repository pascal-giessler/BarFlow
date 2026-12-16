import Foundation
import ItemEngine
import Testing
@testable import AppShell

@MainActor private final class Pointer: NotchEvents {
    var point = CGPoint(x: 720, y: 900)
    var buttons = 0
    var send: (@MainActor (NotchTrigger.Input) -> Void)?
    var installs = 0
    var hidden = false
    var suppressed = false
    var island = NotchTrigger.Island.closed
    var opens: [MenuBarGeometry] = []
    var closes = 0
    var schedules = 0
    var deadline: Duration?
    var fire: (@MainActor () -> Void)?
    let zone = NotchZone(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), primaryTop: 900,
                         notch: 640...800, barHeight: 33)
    let external = NotchZone(frame: CGRect(x: -1200, y: 200, width: 1200, height: 900), primaryTop: 900,
                             notch: nil, barHeight: 24, fallbackWidth: 160)
    func monitor(_ receive: @escaping @MainActor (NotchTrigger.Input) -> Void) -> () -> Void {
        installs += 1
        send = receive
        return { self.send = nil }
    }

    func trigger() -> NotchTrigger {
        let trigger = NotchTrigger(events: self, hit: { point in
            self.hidden ? nil : [self.zone, self.external].first { $0.contains(point) }
        }, schedule: { delay, fire in
            self.schedules += 1
            self.deadline = delay
            self.fire = fire
            return { self.deadline = nil; self.fire = nil }
        })
        trigger.suppressed = { self.suppressed }
        trigger.island = { self.island }
        trigger.open = {
            self.opens.append($0)
            self.island = .visible(id: UUID(), frame: CGRect(x: 500, y: 760, width: 440, height: 107))
        }
        trigger.close = { self.closes += 1; self.island = .closed }
        return trigger
    }
}

@MainActor @Suite struct NotchTriggerTests {
    @Test func dwellSurvivesMotionWithinZoneButNotLeavingOrChangingDisplays() {
        let p = Pointer()
        let trigger = p.trigger()
        defer { trigger.setMode(.hotkeyOnly) }
        #expect(p.send == nil)
        trigger.setMode(.hover)
        p.send?(.moved)
        #expect(p.opens.isEmpty && p.deadline == .milliseconds(120))
        let first = p.fire
        p.point.x = 802
        p.send?(.moved)
        #expect(p.schedules == 1)
        p.point.x = 820
        p.send?(.moved)
        #expect(p.fire == nil)
        first?()
        #expect(p.opens.isEmpty)
        p.point.x = 720
        p.send?(.moved)
        let stale = p.fire
        p.point = CGPoint(x: -600, y: 1099)
        p.send?(.moved)
        stale?()
        #expect(p.opens.isEmpty)
        #expect(p.external.rect.width == p.zone.rect.width)
        #expect(!p.external.contains(CGPoint(x: -690, y: 1100)))
        #expect(p.external.geometry.screenFrame.minY == -200)
        #expect(p.external.geometry.notch == nil)
        p.fire?()
        #expect(p.opens == [p.external.geometry])
    }

    @Test func moveBatchCancelsPendingDwellEvenWithoutPointerEvents() {
        let p = Pointer()
        let trigger = p.trigger()
        defer { trigger.setMode(.hotkeyOnly) }
        trigger.setMode(.hover)
        p.send?(.moved)
        let stale = p.fire
        trigger.cancelPending()
        #expect(p.fire == nil)
        stale?()
        #expect(p.opens.isEmpty)
    }

    @Test func suppressionAndButtonsAreCheckedAtBothEndsOfDwell() {
        let p = Pointer()
        let trigger = p.trigger()
        defer { trigger.setMode(.hotkeyOnly) }
        trigger.setMode(.hover)
        for block in 0...3 {
            p.send?(.moved)
            switch block {
            case 0: p.buttons = 1
            case 1: p.hidden = true
            case 2: p.suppressed = true
            default: p.send?(.interrupt)
            }
            p.fire?()
            if block != 3 { p.send?(.moved); p.fire?() }
            #expect(p.opens.isEmpty)
            p.buttons = 0
            p.hidden = false
            p.suppressed = false
        }
        p.send?(.moved)
        p.send?(.leftDown)
        #expect(p.fire == nil && p.opens.isEmpty)
    }

    @Test func changesCancelDwellAndOnlyAnUnchordedLeftDownOpensInClickMode() {
        let p = Pointer()
        let trigger = p.trigger()
        trigger.setMode(.hover)
        p.send?(.moved)
        trigger.setMode(.click)
        trigger.setMode(.click)
        #expect(p.fire == nil && p.installs == 2)
        p.send?(.moved)
        p.buttons = 3
        p.send?(.leftDown)
        p.buttons = 1
        p.suppressed = true
        p.send?(.leftDown)
        p.suppressed = false
        #expect(p.opens.isEmpty && p.fire == nil)
        p.send?(.leftDown)
        p.send?(.leftDown)
        #expect(p.opens == [p.zone.geometry])
        trigger.setMode(.hotkeyOnly)
        #expect(p.send == nil)
    }

    @Test func leavingBothRegionsClosesOnlyTheSameUnprotectedPresentation() {
        let p = Pointer()
        let trigger = p.trigger()
        defer { trigger.setMode(.hotkeyOnly) }
        trigger.setMode(.hover)
        p.send?(.moved)
        p.fire?()
        let visible = p.island
        p.point = .zero
        p.send?(.moved)
        #expect(p.deadline == .milliseconds(400))
        p.point = CGPoint(x: 710, y: 810)
        p.send?(.moved)
        #expect(p.fire == nil)
        p.point = .zero
        p.send?(.moved)
        p.island = .protected
        p.fire?()
        #expect(p.closes == 0)
        p.island = visible
        p.send?(.moved)
        p.island = .visible(id: UUID(), frame: .zero)
        p.fire?()
        #expect(p.closes == 0)
        p.island = visible
        p.send?(.moved)
        p.fire?()
        #expect(p.closes == 1)
    }
}

import CoreGraphics
import Foundation
import ItemIdentity
import Testing
@testable import Engine26

/// Facts measured on macOS 26.6.2 (build Mac, 2026-12-11).
@Suite struct DividerWindowTests {
    func window(_ id: CGWindowID, _ x: CGFloat, _ width: CGFloat, layer: Int = 25) -> MenuBarWindow {
        MenuBarWindow(id: id, pid: 806, layer: layer, frame: CGRect(x: x, y: 0, width: width, height: 33), onScreen: false)
    }

    /// The real bar at 19:07: the far proxy was 86 pt stale after neighbouring items quit.
    let live = [MenuBarWindow(id: 15758, pid: 806, layer: 25, frame: CGRect(x: -4243, y: 0, width: 5016, height: 33), onScreen: false),
                MenuBarWindow(id: 15757, pid: 806, layer: 25, frame: CGRect(x: 773, y: 0, width: 16, height: 33), onScreen: false),
                MenuBarWindow(id: 14839, pid: 806, layer: 25, frame: CGRect(x: 789, y: 0, width: 38, height: 33), onScreen: false),
                MenuBarWindow(id: 14366, pid: 806, layer: 25, frame: CGRect(x: 992, y: 0, width: 40, height: 33), onScreen: true),
                MenuBarWindow(id: 65, pid: 1, layer: 24, frame: CGRect(x: 0, y: 0, width: 1728, height: 33), onScreen: true),
                // Magnet parks an empty layer-25 window at the bottom of the screen.
                MenuBarWindow(id: 229, pid: 900, layer: 25, frame: CGRect(x: 0, y: 1117, width: 0, height: 0), onScreen: false)]

    @Test func theFarDividerIsTheOnlyVeryWideWindowEvenWithAStaleProxy() {
        let staleProxy = CGRect(x: -4321, y: 5.5, width: 5000, height: 22)
        #expect(MacMenuBarDividers.window(width: 1000...CGFloat.greatestFiniteMagnitude, near: staleProxy, in: live)?.id == 15758)
    }

    /// Launch on 2026-12-18 08:27: Magnet also keeps a full-screen layer-25 window, and before the
    /// new far divider had grown it was the only window over 1000 pt, so it became the "far divider".
    @Test func aFullScreenWindowIsNeverTakenForTheFarDivider() {
        let magnet = MenuBarWindow(id: 6797, pid: 900, layer: 25, frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), onScreen: false)
        let proxy = CGRect(x: -228, y: 5.5, width: 1500, height: 22)
        let growing = [MenuBarWindow(id: 7126, pid: 806, layer: 25, frame: CGRect(x: 1250, y: 0, width: 16, height: 33), onScreen: false), magnet]
        #expect(MacMenuBarDividers.window(width: 1000...CGFloat.greatestFiniteMagnitude, near: proxy, in: growing) == nil)
        let grown = [MenuBarWindow(id: 7126, pid: 806, layer: 25, frame: CGRect(x: -236, y: 0, width: 1516, height: 33), onScreen: false), magnet]
        #expect(MacMenuBarDividers.window(width: 1000...CGFloat.greatestFiniteMagnitude, near: proxy, in: grown)?.id == 7126)
    }

    /// What Quartz lists while Vorssaint's panel is up (2026-12-18 08:52): the panel sits at the
    /// status level like the items, so the on-screen list must keep layer 25 for a press to see it.
    @Test func aStatusLevelPanelReachesTheOpenCheckButItemsDoNot() {
        func row(_ id: Int, layer: Int, _ frame: CGRect) -> [String: Any] {
            [kCGWindowNumber as String: NSNumber(value: id), kCGWindowOwnerPID as String: NSNumber(value: 900),
             kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
        }
        let rows = [row(1, layer: 25, CGRect(x: 1237, y: 0, width: 44, height: 33)),
                    row(2, layer: 25, CGRect(x: 1080, y: 38, width: 358, height: 426)),
                    row(3, layer: 101, CGRect(x: 1200, y: 33, width: 200, height: 300)),
                    row(4, layer: 24, CGRect(x: 0, y: 0, width: 1728, height: 33)),
                    row(5, layer: 0, CGRect(x: 100, y: 100, width: 800, height: 600))]
        let opened = MacMenuBarSystem.decode(rows: rows, onScreenOnly: true).filter(\.isOpenedByItem).map(\.id)
        #expect(opened == [2, 3])
    }

    @Test func theNearDividerIsAsWideAsItsLengthPlusTheSpacing() {
        // Far window 5016 for a 5000 pt button: 8 pt spacing on each side, so a 0 pt divider is 16 wide.
        let proxy = CGRect(x: 781, y: 5.5, width: 0, height: 22)
        #expect(MacMenuBarDividers.window(width: 4...24, near: proxy, in: live, excluding: 15758)?.id == 15757)
        #expect(MacMenuBarDividers.window(width: 0...24, near: CGRect(x: 0, y: 1106, width: 0, height: 22), in: live,
                                          excluding: 15758)?.id != 229)
    }

    @Test func launchInsetTracksTheZeroLengthWindowUntilTheFirstWrite() {
        let first = MacMenuBarDividers.nearInset(windowWidth: 12, matched: 6, hasResized: false)
        let resting = MacMenuBarDividers.nearInset(windowWidth: 16, matched: first, hasResized: false)
        #expect(first == 6)
        #expect(16 - 2 * resting == 0)
        #expect(MacMenuBarDividers.nearInset(windowWidth: 20, matched: resting, hasResized: true) == 8)
    }

    @Test func aWidthTieGoesToTheWindowNearestTheProxy() {
        // Two 40 pt windows (a 24 pt grip and another item): the stale proxy is still closer to the right one.
        let windows = live + [MenuBarWindow(id: 20, pid: 806, layer: 25, frame: CGRect(x: 749, y: 0, width: 40, height: 33), onScreen: false)]
        let proxy = CGRect(x: 781, y: 5.5, width: 24, height: 22)
        #expect(MacMenuBarDividers.window(width: 38.5...41.5, near: proxy, in: windows, excluding: 15758)?.id == 20)
    }

    @Test func aDividerPressRoutesToTheFreshDividerWindowNotTheStaleSnapshot() {
        let screen = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), notch: 771...956, barHeight: 33)
        // The snapshot predates the resize: the same window ID with its resting frame.
        let input = CatalogInput(apps: [], screens: [screen], windows: [window(11, 687, 16), window(12, 703, 38)], trusted: true)
        let fresh = DividerFrames(far: CGRect(x: -4321, y: 5.5, width: 5000, height: 22),
                                  near: CGRect(x: 671, y: 5.5, width: 24, height: 22),
                                  windows: [window(13, -4329, 5016), window(11, 663, 40)])
        let route = DragRoute(from: CGPoint(x: 683, y: 16), to: CGPoint(x: 990, y: 16), input: input, dividers: fresh)
        #expect(route.sourceWindow?.id == 11)
        #expect(route.sourceWindow?.frame.minX == 663)
        #expect(!route.needsHostDelivery)
    }

    @Test func dragsLeaveTimeForMacOSToSeeAGesture() {
        #expect(MenuBarDrag(mouse: NoMouse(), cursor: NoCursor()).interval >= .milliseconds(50))
    }
}

private struct NoMouse: MenuBarMouse {
    func postCommand(_ phase: DragPhase, at point: CGPoint, route: DragRoute) -> Bool { true }
}
private struct NoCursor: MenuBarCursor {
    func position() -> CGPoint? { .zero }
    func restore(_ point: CGPoint) {}
}

@Suite struct DropPointWindowTests {
    @Test func dropPointsUseTheItemWindowNotItsOverlappingAXFrame() {
        // 26.6.2: Teams' AX frame ended at 993 while Claude's began at 991; their windows don't overlap.
        let teams = ItemKey.app("com.microsoft.teams2"), claude = ItemKey.app("com.anthropic.claudefordesktop")
        let input = CatalogInput(apps: [], screens: [], windows: [
            MenuBarWindow(id: 1, pid: 806, layer: 25, frame: CGRect(x: 948, y: 0, width: 52, height: 33), onScreen: true),
            MenuBarWindow(id: 2, pid: 806, layer: 25, frame: CGRect(x: 1000, y: 0, width: 50, height: 33), onScreen: true),
            MenuBarWindow(id: 3, pid: 806, layer: 25, frame: CGRect(x: 0, y: 1117, width: 0, height: 0), onScreen: false),
        ], trusted: true)
        let frames = input.windowFrames(for: [teams: CGRect(x: 955, y: 4, width: 38, height: 24),
                                              claude: CGRect(x: 991, y: 4, width: 42, height: 26)])
        #expect(frames[teams]?.minX == 948)
        #expect(frames[claude]?.minX == 1000)
    }
}

@Suite struct DividerDropPointTests {
    private func window(_ id: CGWindowID, _ x: CGFloat, _ width: CGFloat) -> MenuBarWindow {
        MenuBarWindow(id: id, pid: 806, layer: 25, frame: CGRect(x: x, y: 0, width: width, height: 33), onScreen: true)
    }

    /// Live run 12: near divider button 1000…1024 in window 992…1032. Teams, dropped at the
    /// button edge + 6 (1006), crossed the divider. Drops must use the divider windows: an
    /// empty notch zone is joined at the far window's right edge, the Menu bar's left end
    /// right of the near window.
    @Test func dropsNextToADividerAimAtItsWindow() {
        let dividers = DividerFrames(far: CGRect(x: -4214, y: 0, width: 5000, height: 33),
                                     near: CGRect(x: 1000, y: 0, width: 24, height: 33),
                                     windows: [window(15955, -4222, 5016), window(15954, 992, 40)])
        #expect(MoveDestination(region: .notchZone, left: nil, right: nil).point(frames: [:], dividers: dividers)
                == CGPoint(x: 788, y: 16.5))
        #expect(MoveDestination(region: .menuBar, left: nil, right: nil).point(frames: [:], dividers: dividers)
                == CGPoint(x: 1026, y: 16.5))
    }
}

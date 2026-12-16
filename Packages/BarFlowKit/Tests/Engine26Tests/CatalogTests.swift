import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct CatalogTests {
    @Test func mapsChildrenInPhysicalOrderAndPreservesAXIndices() throws {
        let clock = child(0, x: 1654, identifier: "com.apple.menuextra.clock", title: "14:20")
        let centre = child(18, x: 1608, identifier: "com.apple.menuextra.controlcenter")
        let inactive = (1...17).map { MenuBarChild(index: $0, identifier: nil, title: nil, frame: .zero) }
        let apps = [editor: [child(0, x: 956, identifier: "changing-label"), child(1, x: 634),
                             child(2, x: 900), child(3, x: -40), child(4, x: 1000, y: 35)],
                    control: [clock] + inactive + [centre]]
        let catalog = fixtureInput().catalog(records: apps, takenAt: .now).catalog
        #expect(catalog.items.map(\.key) == [.app(editor.bundleID, index: 3), .app(editor.bundleID, index: 1),
                                            .app(editor.bundleID, index: 2), .app(editor.bundleID),
                                            .app(editor.bundleID, index: 4), centre.key(for: control), clock.key(for: control)])
        #expect(catalog.items.map(\.zone) == [.offScreen, .notchZone, .notchZone, .visible, .offScreen, .visible, .visible])
        let first = try #require(catalog[.app(editor.bundleID)])
        #expect(first.appName == "Editor" && first.title == nil && first.isRunning)
        #expect(catalog[.system("com.apple.menuextra.clock")]?.title == "14:20")
        #expect(catalog.geometry?.widthRightOfNotch == 652)
        #expect(catalog.geometry?.menuBarHeight == 33)
        let fallback = fixtureInput().catalog(records: [control: [clock]], takenAt: .now).catalog
        #expect(fallback.geometry?.fixedItemsMinX == 1654)
    }

    @Test func usesNarrowestMenuBarAcrossDisplays() {
        let external = MenuBarScreen(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), notch: nil, barHeight: 24)
        let data = CatalogInput(apps: [editor], screens: [external, laptop], windows: [], trusted: true)
        let catalog = data.catalog(records: [editor: [child(0, x: -100), child(1, x: 800)]], takenAt: .now).catalog
        #expect(catalog.geometry?.screenFrame == laptop.frame)
        #expect(catalog.items.map(\.zone) == [.visible, .notchZone])
    }

    @Test func countsUnnamedItemsIncludingWindowsHiddenByTheNotch() {
        let hosted = (0..<23).map { index in window(UInt32(index), x: index < 4 ? 640 + CGFloat(index) * 40 : 970) }
        let windows = hosted + [window(23, x: -45, pid: editor.pid), window(24, y: 35, pid: editor.pid),
                                window(25, layer: 101, onScreen: true), window(26, x: 0, layer: 24)]
        let catalog = fixtureInput(windows: windows, trusted: false).catalog(records: [:], takenAt: .now).catalog
        #expect(!catalog.hasAccessibility && catalog.items.isEmpty)
        #expect(catalog.unnamedNotchZoneCount == 4)
        #expect(!catalog.menuBarHidden)
    }

    @Test func filtersOnlyTheEnginesOwnDividers() {
        let near = child(0, x: 900, identifier: "BarFlow.divider.near")
        let far = child(1, x: -10000, title: "BarFlow.divider.far")
        #expect(near.isDivider(owner: 1, enginePID: 1))
        #expect(far.isDivider(owner: 1, enginePID: 1))
        #expect(!near.isDivider(owner: 2, enginePID: 1))
        #expect(!child(2, x: 1200).isDivider(owner: 1, enginePID: 1))
    }

    @Test func detectsAutoHideFromBarOrItemFrames() {
        let hidden = window(1, x: 0, y: -33, layer: 24)
        let visible = window(2, x: 0, layer: 24, onScreen: true)
        let item = window(3, y: -33)
        let records = [editor: [child(0, x: 634, y: -28)]]
        for windows in [[hidden], []] as [[MenuBarWindow]] {
            let catalog = fixtureInput(windows: windows).catalog(records: records, takenAt: .now).catalog
            #expect(catalog.menuBarHidden)
            #expect(catalog.items.first?.zone == .notchZone)
        }
        let denied = fixtureInput(windows: [item], trusted: false).catalog(records: [:], takenAt: .now).catalog
        #expect(denied.menuBarHidden && denied.unnamedNotchZoneCount == 0)
        let shown = fixtureInput(windows: [hidden, visible]).catalog(records: [:], takenAt: .now).catalog
        #expect(!shown.menuBarHidden)
    }

    @Test func attributesChangedHostedWindowsAndDiscoversNewOwners() {
        let apps = [editor, control]
        let records = [editor: [child(0, x: 506)], control: []]
        let old = [1: window(1)] as [UInt32: MenuBarWindow]
        let moved = [1: window(1, x: 760)] as [UInt32: MenuBarWindow]
        #expect(WindowChanges(apps: apps, cached: records, previous: old, current: old).dirty.isEmpty)
        #expect(WindowChanges(apps: apps, cached: records, previous: old, current: moved).dirty == [editor])
        #expect(WindowChanges(apps: apps, cached: records, previous: [:], current: moved).dirty == Set(apps))
        let direct = [2: window(2, pid: editor.pid)] as [UInt32: MenuBarWindow]
        #expect(WindowChanges(apps: apps, cached: records, previous: [:], current: direct).dirty == [editor])
    }
}

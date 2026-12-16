import Arranger
import BartopStore
import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing

@Suite struct ArrangerTests {
    let a = ItemKey.app("a"), b = ItemKey.app("b"), c = ItemKey.app("c"), d = ItemKey.app("d")
    let clock = ItemKey.system("com.apple.menuextra.clock")
    let control = ItemKey.system("com.apple.menuextra.controlcenter")
    let perItem = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true)
    let perApp = EngineCapabilities(granularity: .perApp, opensInPlace: false, canReorder: false)

    private func item(_ key: ItemKey, axWidth: CGFloat = 26, running: Bool = true) -> MenuBarItem {
        MenuBarItem(key: key, appName: "Example", title: nil,
                    frame: CGRect(x: 0, y: 0, width: axWidth, height: 24), zone: .visible, isRunning: running)
    }

    private func geometry(bar: CGFloat, parking: CGFloat? = nil, origin: CGFloat = 0) -> MenuBarGeometry {
        let right = origin + (parking ?? 0)
        return MenuBarGeometry(screenFrame: CGRect(x: origin, y: 0, width: 1600, height: 900),
                               notch: parking.map { _ in origin...right }, menuBarHeight: 33,
                               fixedItemsMinX: right + bar)
    }

    @Test func absentItemsReturnToTheirSavedPlacesAndNewcomersKeepCatalogOrder() {
        let absent = ItemKey.app("absent")
        let bartop = Bartop(name: "Main", menuBar: [absent, a], shelf: [b], hidden: [d])
        let items = [item(c), item(b), item(.app("new")), item(a), item(d, running: false)]
        let first = Arranger.target(for: bartop, catalog: ItemCatalog(items: items), capabilities: perItem)
        #expect(first.layout == Layout(menuBar: [a], shelf: [b, c, .app("new")]))
        #expect(first.physicalTargets.count == 4)
        #expect(first.physicalTargets[b] == .offScreen)
        let returned = ItemCatalog(items: [item(d), item(absent), item(b), item(a)])
        #expect(Arranger.target(for: bartop, catalog: returned, capabilities: perItem).layout ==
                Layout(menuBar: [absent, a], shelf: [b], hidden: [d]))
    }

    @Test(arguments: [SpacingPreset.default, .compact, .tight])
    func measuredMenuBarFit(spacing: SpacingPreset) {
        let axWidths: [CGFloat] = [16,22,26,22,22,24,40,22,24,33,34,34,34,42,38,24,47,48,48,24,30]
        let rightToLeft = axWidths.enumerated().map { item(.app("item-\($0.offset)"), axWidth: $0.element) }
        let menuBar = rightToLeft.reversed().map(\.key)
        let bartop = Bartop(name: "Measured", menuBar: menuBar, shelf: [b])
        let catalog = ItemCatalog(items: rightToLeft + [item(b), item(c)], geometry: geometry(bar: 604, parking: 800))
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem, spacing: spacing)
        let fit = switch spacing {
        case .default: 14
        case .compact: 15
        case .tight: 18
        }
        let overflow = Array(menuBar.dropLast(fit))
        #expect(plan.layout.menuBar == Array(menuBar.suffix(fit)))
        #expect(plan.layout.shelf == overflow + [b, c])
        #expect(plan.doesntFit == Set(overflow))
    }

    @Test func minimumDividerWindowLeavesRoomForAnotherMenuBarItem() {
        let catalog = ItemCatalog(items: [item(a), item(b), item(c)], geometry: geometry(bar: 174, parking: 800))
        let bartop = Bartop(name: "Main", menuBar: [a, b, c])
        func plan(reserving width: CGFloat) -> Arrangement {
            let capabilities = EngineCapabilities(granularity: .perItem, opensInPlace: true, canReorder: true,
                                                  menuBarReserve: width)
            return Arranger.target(for: bartop, catalog: catalog, capabilities: capabilities)
        }
        #expect(plan(reserving: 86).layout.menuBar == [b, c])
        #expect(plan(reserving: 54).layout.menuBar == [a, b, c])
        #expect(plan(reserving: 55).doesntFit == [a])
    }

    @Test func tooWideStopsTheRightToLeftFillAndLockedItemsCostNoAvailableWidth() {
        let catalog = ItemCatalog(items: [item(a, axWidth: 2), item(b, axWidth: 50), item(c),
                                          item(control), item(clock)], geometry: geometry(bar: 60))
        let bartop = Bartop(name: "Main", menuBar: [a, b, c], shelf: [clock], hidden: [control])
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem)
        #expect(plan.layout == Layout(menuBar: [c, control, clock], shelf: [a, b]))
        #expect(plan.doesntFit == [a, b])
        #expect(plan.physicalTargets == [a: .offScreen, b: .offScreen, c: .menuBar(0),
                                         control: .menuBar(1), clock: .menuBar(2)])
    }

    @Test func onlyFixedItemsRemainAtZeroAvailableWidth() {
        let catalog = ItemCatalog(items: [item(a), item(clock)], geometry: geometry(bar: 0))
        let plan = Arranger.target(for: Bartop(name: "Main", menuBar: [a]), catalog: catalog, capabilities: perItem)
        #expect(plan.layout == Layout(menuBar: [clock], shelf: [a]))
        #expect(plan.doesntFit == [a])
    }

    @Test func watchedShelfItemsGetFirstParkingSlotsOnAnOffsetDisplay() {
        let e = ItemKey.app("e")
        let bartop = Bartop(name: "Main", menuBar: [a], shelf: [b, c, d], hidden: [e])
        let catalog = ItemCatalog(items: [a, b, c, d, e].map { item($0) },
                                  geometry: geometry(bar: 40, parking: 80, origin: -1600))
        let ordinary = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem)
        #expect(ordinary.physicalTargets == [a: .menuBar(0), b: .notchZone(0), c: .notchZone(1),
                                            d: .offScreen, e: .offScreen])
        let watched = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem, watched: [c, d, e, a])
        #expect(watched.layout == ordinary.layout)
        #expect(watched.doesntFit.isEmpty)
        #expect(watched.physicalTargets == [a: .menuBar(0), c: .notchZone(0), d: .notchZone(1),
                                           b: .offScreen, e: .offScreen])
    }

    @Test func parkingUsesMeasuredWidthsAndStopsWhenTheNextItemDoesntFit() {
        let catalog = ItemCatalog(items: [item(a), item(b, axWidth: 27), item(c, axWidth: 3)],
                                  geometry: geometry(bar: 0, parking: 80))
        let bartop = Bartop(name: "Main", shelf: [a, b, c])
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem)
        #expect(plan.physicalTargets == [a: .notchZone(0), b: .offScreen, c: .offScreen])
        let compact = Arranger.target(for: bartop, catalog: catalog, capabilities: perItem, spacing: .compact)
        #expect(compact.physicalTargets == [a: .notchZone(0), b: .notchZone(1), c: .offScreen])
    }

    @Test func linkedAppCanStayOffWithSeparateShelfAndHiddenItems() {
        let second = ItemKey.app("a", index: 1), third = ItemKey.app("a", index: 2)
        let system = ItemKey.system("example")
        let bartop = Bartop(name: "Main", menuBar: [second, system], shelf: [b, third], hidden: [a])
        let catalog = ItemCatalog(items: [second, b, system, third, a].map { item($0) },
                                  geometry: geometry(bar: 300, parking: 300))
        let plan = Arranger.target(for: bartop, catalog: catalog, capabilities: perApp)
        #expect(plan.layout == Layout(menuBar: [system], shelf: [second, b, third], hidden: [a]))
        #expect(plan.doesntFit.isEmpty)
        #expect(plan.physicalTargets[third] == .offScreen)
        #expect(Arranger.target(for: bartop, catalog: catalog, capabilities: perItem).layout.menuBar == [second, system])
    }

    @Test func linkedAppReservesRoomForEveryMemberAtItsRightmostItem() {
        let second = ItemKey.app("a", index: 1), third = ItemKey.app("a", index: 2)
        let fourth = ItemKey.app("a", index: 3)
        // The lowest-index key is a newcomer. The first saved member votes Menu bar.
        let bartop = Bartop(name: "Main", menuBar: [third, b, second], hidden: [fourth])
        let items = [fourth, b, a, third, second].map { item($0) }
        let fits = Arranger.target(for: bartop, catalog: ItemCatalog(items: items, geometry: geometry(bar: 160)),
                                   capabilities: perApp)
        #expect(fits.layout == Layout(menuBar: [a, fourth, third, second], shelf: [b]))
        #expect(fits.doesntFit == [b])
        let short = Arranger.target(for: bartop, catalog: ItemCatalog(items: items, geometry: geometry(bar: 159)),
                                    capabilities: perApp)
        #expect(short.layout == Layout(shelf: [a, third, b, second], hidden: [fourth]))
        #expect(short.doesntFit == [a, third, b, second])
    }
}

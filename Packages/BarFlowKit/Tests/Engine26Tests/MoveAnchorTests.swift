import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct MoveAnchorTests {
    let ollama = ItemKey.app("ollama"), spotlight = ItemKey.app("spotlight"), onePassword = ItemKey.app("1password")
    let teams = ItemKey.app("teams")

    /// Live run 20: the Arranger planned "1Password → Menu bar [2]" while Teams still counted as
    /// a Menu bar item. Aligning the near divider moved Teams into the notch zone, the index then
    /// pointed at 1Password's own slot, and the move was skipped as "already in place".
    @Test func namedNeighboursOutrankAnIndexFromBeforeTheDividersMoved() throws {
        var order = MoveOrder(ItemCatalog(items: []))
        order.menuBar = [ollama, spotlight, onePassword]
        let destination = try order.insert(ItemMove(onePassword, to: .menuBar, at: 2, right: ollama))
        #expect(destination.left == nil)
        #expect(destination.right == ollama)
        #expect(order.menuBar == [onePassword, ollama, spotlight])
    }

    @Test func aNeighbourThatLeftTheRegionFallsBackToTheOtherOne() throws {
        var order = MoveOrder(ItemCatalog(items: []))
        order.menuBar = [ollama, spotlight, onePassword]
        order.notchZone = [teams]
        let destination = try order.insert(ItemMove(onePassword, to: .menuBar, at: 1, left: ollama, right: teams))
        #expect(destination.left == ollama)
        #expect(destination.right == nil)
        #expect(order.menuBar == [ollama, onePassword, spotlight])
    }

    @Test func displacedNeighboursCrossRightmostFirstUsingOnlyAnchorsAcrossTheDivider() throws {
        var order = MoveOrder(.empty)
        order.menuBar = [ollama, spotlight]
        let edges = DividerFrames(far: .zero, near: CGRect(x: 989, y: 0, width: 95, height: 33))
        let items = [ollama, spotlight].enumerated().map { index, key in
            MenuBarItem(key: key, appName: "Example", title: nil,
                        frame: CGRect(x: 907 + index * 40, y: 4, width: 35, height: 24), zone: .notchZone)
        }
        let moves = order.menuBarCorrections(in: ItemCatalog(items: items), dividers: edges)
        try #require(moves.map(\.key) == [spotlight, ollama])
        let first = try order.insert(moves[0])
        #expect(first.point(frames: [ollama: items[0].frame], dividers: edges)?.x == 1078)
        let second = try order.insert(moves[1])
        #expect(second.right == spotlight)
    }
}

@Suite struct MenuBarReserveTests {
    @Test func reserveCoversOnlyTheMinimumWindowAndIcon() {
        #expect(Engine26(system: FakeMenuBar()).capabilities.menuBarReserve == 54.0)
    }
}

@Suite struct NotchEdgeTests {
    let codex = ItemKey.app("codex"), docker = ItemKey.app("docker"), teams = ItemKey.app("teams")
    let dividers = DividerFrames(far: CGRect(x: -4264, y: 0, width: 5000, height: 33),
                                 near: CGRect(x: 1000, y: 0, width: 24, height: 33))

    /// Width added to the bar shifts only what is left of it. A join at the zone's left end
    /// therefore leaves the item at the notch edge alone; next to the near divider it pushed
    /// Codex across the edge and macOS moved it right of the divider (live run 21).
    @Test func notchZoneJoinsGoToTheZonesLeftEnd() throws {
        var order = MoveOrder(ItemCatalog(items: []))
        order.notchZone = [docker, teams]
        let destination = try order.insert(ItemMove(codex, to: .notchZone, at: 2, left: teams))
        #expect(destination.left == nil && destination.right == docker)
        #expect(order.notchZone == [codex, docker, teams])
        let windows = [docker: CGRect(x: 827, y: 0, width: 38, height: 33), teams: CGRect(x: 948, y: 0, width: 36, height: 33)]
        #expect(destination.point(frames: windows, dividers: dividers) == CGPoint(x: 833, y: 16.5))
    }

    /// Live run 22: Claude and Disk Growth were already parked, yet the plan put them at the
    /// zone's left end, so Codex was aimed next to Disk Growth instead of the zone's left end.
    @Test func aParkedItemKeepsItsPlaceInThePlan() throws {
        var order = MoveOrder(ItemCatalog(items: []))
        order.notchZone = [docker, teams]
        let inPlace = try order.insert(ItemMove(teams, to: .notchZone, at: 1))
        #expect(order.notchZone == [docker, teams])
        #expect(inPlace.right == docker)
        let joining = try order.insert(ItemMove(codex, to: .notchZone, at: 2))
        #expect(joining.right == docker)
        #expect(order.notchZone == [codex, docker, teams])
    }

    /// An item fully right of the notch is drawn, whatever side of the near divider it is on.
    /// Run 21 accepted Codex at 956–994 as parked.
    @Test func aDropCanStraddleTheNotchUntilTheFinalFit() {
        let destination = MoveDestination(region: .notchZone, left: nil, right: nil)
        let visible = CGRect(x: 957, y: 4.5, width: 24, height: 24)
        let straddling = CGRect(x: 940, y: 4.5, width: 24, height: 24)
        #expect(!destination.contains(visible, frames: [:], dividers: dividers, notchEdge: 956))
        #expect(!destination.contains(straddling, frames: [:], dividers: dividers, notchEdge: 956))
        #expect(NotchEdge.betweenDividers(straddling, dividers))
    }

    private func item(_ key: ItemKey, _ x: CGFloat, _ width: CGFloat) -> MenuBarItem {
        let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117), notch: 771...956,
                                       menuBarHeight: 33, fixedItemsMinX: 1450)
        let frame = CGRect(x: x, y: 4.5, width: width, height: 24)
        return MenuBarItem(key: key, appName: "Example", title: nil, frame: frame, zone: geometry.zone(of: frame))
    }

    /// Growth run C on the build Mac: lengths 30–40 kept the divider's right-hand neighbours
    /// and hid the boundary item; 44 made macOS move the divider right past its neighbours.
    @Test func aFitIsValidOnlyIfTheMenuBarKeepsItsItemsAndNothingShowsBeforeTheDivider() {
        let edges = DividerFrames(far: dividers.far, near: CGRect(x: 956, y: 0, width: 74, height: 33))
        let good = ItemCatalog(items: [item(codex, 918, 38), item(teams, 1040, 36)])
        let showing = ItemCatalog(items: [item(codex, 960, 38), item(teams, 1040, 36)])
        let jumped = ItemCatalog(items: [item(teams, 935, 36), item(codex, 1040, 38)])
        let fit = NearDividerFit(order: MoveOrder(good), notchEdge: 956)
        #expect(fit.menuBar == [teams])
        #expect(fit.isSatisfied(in: good, dividers: edges))
        #expect(!fit.isSatisfied(in: showing, dividers: edges))
        #expect(!fit.isSatisfied(in: jumped, dividers: edges))
    }

    @Test func diskGrowthNeedsAFullFitWithinThreePointsOfTheNotch() {
        let edges = DividerFrames(far: dividers.far, near: CGRect(x: 956, y: 0, width: 64, height: 33))
        let disk = ItemKey.app("Disk Growth")
        func fits(_ x: CGFloat) -> Bool {
            let catalog = ItemCatalog(items: [item(disk, x, 48), item(teams, 1040, 36)])
            return NearDividerFit(order: MoveOrder(catalog), notchEdge: 956).isSatisfied(in: catalog, dividers: edges)
        }
        #expect(!fits(933))
        #expect(!fits(912))
        #expect(fits(911))
        #expect(fits(908))
    }

    @Test func aParkedItemDoesNotRequireAGripOrGapFilling() {
        let catalog = ItemCatalog(items: [item(codex, 918, 38)])
        let fit = NearDividerFit(order: MoveOrder(catalog), notchEdge: 956)
        #expect(fit.isSatisfied(in: catalog, dividers: dividers))
    }
}

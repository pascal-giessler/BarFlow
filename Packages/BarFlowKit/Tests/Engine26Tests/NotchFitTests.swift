import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct NotchFitTests {
    private static let tailscale = MenuBarApp(pid: 53, bundleID: "io.tailscale.ipn.macsys", name: "Tailscale")
    private static let apps = [editor, tailscale]
    private static let edges = DividerFrames(far: CGRect(x: -4284, y: 0, width: 5002, height: 33),
                                             near: CGRect(x: 969, y: 0, width: 45, height: 33))

    // The seven Shelf items span more than the notch's 185 pt. The far divider bounds the left end.
    private static func row(shift: CGFloat = 0, tailscaleX: CGFloat = 1028) -> [MenuBarApp: [MenuBarChild]] {
        let shelf: [(String, CGFloat, CGFloat)] = [
            ("Docker", 730, 777), ("Teams", 775, 813), ("1Password", 817, 851), ("Codex", 851, 875),
            ("Disk Growth", 881, 929), ("Claude", 927, 969),
        ]
        let parked = shelf.enumerated().map { index, item in
            MenuBarChild(index: index, identifier: nil, title: item.0,
                         frame: CGRect(x: item.1 + shift, y: 4.5, width: item.2 - item.1, height: 24))
        }
        let ollama = MenuBarChild(index: 6, identifier: nil, title: "Ollama",
                                  frame: CGRect(x: 1058, y: 4.5, width: 34, height: 24))
        return [editor: parked + [ollama, child(7, x: 1100, title: "Spotlight")],
                tailscale: [child(0, x: tailscaleX, title: "Tailscale")]]
    }

    @Test func alreadyParkedRequiresBothDividersAndTheTrailingEdge() {
        let destination = MoveDestination(region: .notchZone, left: nil, right: nil)
        func contains(_ start: CGFloat, _ end: CGFloat, edges: DividerFrames = Self.edges) -> Bool {
            let frame = CGRect(x: start, y: 4.5, width: end - start, height: 24)
            return destination.contains(frame, frames: [:], dividers: edges, notchEdge: 956)
        }
        #expect(!contains(1028, 1052))
        #expect(!contains(1028, 1052, edges: DividerFrames(far: Self.edges.far,
                                                          near: CGRect(x: 1060, y: 0, width: 25, height: 33))))
        #expect(!contains(927, 969))
        #expect(!contains(935, 960))
        #expect(contains(935, 959))
        #expect(contains(730, 777))
        #expect(!contains(680, 704))
        #expect(!contains(710, 734))
        #expect(contains(716, 740))
        #expect(!contains(930, 954, edges: DividerFrames(far: Self.edges.far,
                                                        near: CGRect(x: 900, y: 0, width: 24, height: 33))))
    }

    @Test func measuredRowChecksTheWholeShelf() throws {
        func catalog(shift: CGFloat, tailscaleX: CGFloat, screen: MenuBarScreen = laptop) -> ItemCatalog {
            let input = CatalogInput(apps: Self.apps, screens: [screen], windows: [], trusted: true)
            return input.catalog(records: Self.row(shift: shift, tailscaleX: tailscaleX), takenAt: .now).catalog
        }
        let before = catalog(shift: 0, tailscaleX: 1028)
        var order = MoveOrder(before)
        // Claude ends at 969, so Main has to include it in the parking plan too.
        let claude = ItemKey.app(editor.bundleID, index: 5)
        #expect(before[claude]?.zone == .visible)
        _ = try order.insert(ItemMove(claude, to: .notchZone, at: 5))
        _ = try order.insert(ItemMove(.app(Self.tailscale.bundleID), to: .notchZone, at: 6))
        let fit = NearDividerFit(order: order, notchEdge: 956)
        #expect(!fit.isSatisfied(in: before, dividers: Self.edges))

        let parked = catalog(shift: -13, tailscaleX: 680)
        let far = Self.edges.far.offsetBy(dx: -50, dy: 0)
        func edges(_ left: CGFloat) -> DividerFrames {
            DividerFrames(far: far, near: CGRect(x: left, y: 0, width: 1014 - left, height: 33))
        }
        // All seven clear the right edge, but the original far edge at 668
        // leaves items exposed on the left. Only a wider notch hides the row.
        #expect(!fit.isSatisfied(in: parked, dividers: edges(956)))
        let wider = MenuBarScreen(frame: laptop.frame, notch: 668...956, barHeight: laptop.barHeight)
        let covered = catalog(shift: -13, tailscaleX: 680, screen: wider)
        #expect(fit.isSatisfied(in: covered, dividers: edges(956)))
        #expect(fit.isSatisfied(in: covered, dividers: edges(959)))
        #expect(fit.isSatisfied(in: covered, dividers: edges(960)))
        #expect(!fit.isSatisfied(in: catalog(shift: -13, tailscaleX: 1028, screen: wider), dividers: edges(956)))
        #expect(!fit.isSatisfied(in: catalog(shift: -13, tailscaleX: 630, screen: wider), dividers: edges(956)))
    }

    @Test func aStationaryDividerLeavesAnEmptyGapWithoutRetrying() async throws {
        let system = FakeMenuBar(fixtureInput(Self.apps), children: Self.row(shift: -13))
        system.state.withLock { $0.dividers = Self.edges }
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(system.state.withLock { $0.lengthRequests.allSatisfy { $0 == .keep } })
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func firstShelfDropReportsOverflowWhenTheDividerDoesNotGrow() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1100)]])
        system.state.withLock { state in
            let far = CGRect(x: -4000, y: 0, width: 5000, height: 33)
            state.dividers = DividerFrames(far: far, near: CGRect(x: 1016, y: 0, width: 24, height: 33))
            state.onDrop = {
                $0.children[editor] = [child(0, x: 1008)]
                $0.dividers = DividerFrames(far: far, near: CGRect(x: 1040, y: 0, width: 24, height: 33))
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(.app(editor.bundleID), to: .notchZone, at: 0)])
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 1)
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.exactly(108), .exactly(24)])
        #expect(await engine.currentCatalog().notchOverflow?.keys == [.app(editor.bundleID)])
        #expect(await engine.currentCatalog().items.first?.frame.maxX == 1032)
    }

    @Test func tailscaleMovesBeforeTheFitReportsTheWholeGroup() async throws {
        let system = FakeMenuBar(fixtureInput(Self.apps), children: Self.row(shift: -13))
        system.state.withLock { state in
            state.dividers = Self.edges
            state.onDrop = {
                $0.children = Self.row(shift: 37, tailscaleX: 730)
                $0.dividers = DividerFrames(far: Self.edges.far, near: Self.edges.near.offsetBy(dx: 37, dy: 0))
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(.app(Self.tailscale.bundleID), to: .notchZone, at: 6)])
        let actions = system.state.withLock { $0.actions }
        #expect(actions.contains(.command(.down, CGPoint(x: 1040, y: 16))))
        #expect(actions.contains(.command(.up, CGPoint(x: 723, y: 16.5))))
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.exactly(95), .exactly(45)])
        #expect(await engine.currentCatalog().notchOverflow?.keys.count == 7)
        #expect(await engine.currentCatalog()[.app(Self.tailscale.bundleID)]?.zone == .notchZone)
    }
}

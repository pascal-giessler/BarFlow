import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct CrowdedDropTests {
    private static func window(_ id: UInt32, _ x: CGFloat, _ width: CGFloat) -> MenuBarWindow {
        MenuBarWindow(id: id, pid: control.pid, layer: 25,
                      frame: CGRect(x: x, y: 0, width: width, height: 33), onScreen: true)
    }

    /// On the retry the far window moved to 898…938. Flow was now
    /// between the dividers and its leading edge was a better target.
    @Test func retryFindsTheNewNeighbourInsteadOfDroppingInsideFarAgain() {
        let far = Self.window(458, 898, 40), near = Self.window(456, 1036, 16)
        let flow = Self.window(77, 938, 60), toolbox = Self.window(117, 998, 38)
        let edges = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0),
                                   windows: [far, near])
        let input = CatalogInput(apps: [editor], screens: [laptop], windows: [far, flow, toolbox, near],
                                 trusted: true, dividerIDs: (458, 456), dividerInset: 8)
        let items = [child(0, x: 1091), child(1, x: 956), child(2, x: 1005)]
        let catalog = input.catalog(records: [editor: items], takenAt: .now).catalog
        let planned = MoveDestination(region: .notchZone, left: nil, right: nil)
        let retry = planned.settled(in: catalog, dividers: edges, excluding: items[0].key(for: editor))
        let key = items[1].key(for: editor)
        #expect(retry.right == key)
        #expect(retry.point(frames: [key: flow.frame], dividers: edges)?.x == 944)
        #expect(!retry.contains(child(0, x: 835).frame, frames: [:], dividers: edges, notchEdge: nil))
    }

    /// The shortened far divider was at 1034…1074. Flow at 974…1034 was
    /// behind it. Dropping there twice left Teams at 829…867, unverified.
    @Test(arguments: [false, true])
    func reselectsTheLeftEndAfterShorteningFar(citrix: Bool) async throws {
        let system = FakeMenuBar()
        let key = ItemKey.app(editor.bundleID)
        let flow = ItemKey.app(editor.bundleID, index: 1)
        let source = citrix ? Self.window(115, 720, 38) : Self.window(88, 830, 36)
        let near = Self.window(456, 1074, 16)
        @Sendable func install(_ far: MenuBarWindow, _ item: MenuBarWindow, _ neighbour: MenuBarWindow,
                               in state: inout FakeMenuBar.State) {
            state.snapshot = CatalogInput(apps: [editor], screens: [laptop], windows: [far, near, item, neighbour],
                                          trusted: true, dividerIDs: (458, 456), dividerInset: 8)
            state.dividers = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0),
                                           near: near.frame.insetBy(dx: 8, dy: 0), windows: [far, near], nearLength: 0)
            state.children[editor] = [item, neighbour].enumerated().map { index, window in
                let width: CGFloat = index == 1 ? 46 : (citrix ? 24 : 38)
                return MenuBarChild(index: index, identifier: nil, title: nil,
                                    frame: CGRect(x: window.frame.midX - width / 2, y: 4.5, width: width, height: 24))
            }
        }
        system.state.withLock { state in
            state.useSnapshotWindows = true
            install(Self.window(458, -4002, 5016), Self.window(source.id, -4200, source.frame.width),
                    Self.window(77, 1014, 60), in: &state)
            state.onFarChange = { state, expanded in
                if expanded {
                    install(Self.window(458, 1074 - source.frame.width - 5016, 5016),
                            Self.window(source.id, 1074 - source.frame.width, source.frame.width),
                            Self.window(77, -4200, 60), in: &state)
                } else {
                    install(Self.window(458, 1034, 40), source, Self.window(77, 974, 60), in: &state)
                }
            }
            state.onDrop = { state in
                guard case .command(.up, let point) = state.actions.last, (1054..<1074).contains(point.x) else { return }
                let x = 1074 - source.frame.width
                install(Self.window(458, x - 40, 40), Self.window(source.id, x, source.frame.width),
                        Self.window(77, x - 100, 60), in: &state)
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let destination = MoveDestination(region: .notchZone, left: nil, right: citrix ? nil : flow)
        try await engine.relocate(ItemMove(key, to: .notchZone, at: citrix ? 0 : 6), to: destination)
        #expect(system.lastRoute.withLock { $0?.destinationWindow?.id } == 458)
        // The ignored direct drag, then the drag after shortening the far divider.
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 2)
        #expect(await engine.currentCatalog()[key]?.side == .shelf)
    }
}

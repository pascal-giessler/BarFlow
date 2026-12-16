import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

/// On device a refresh that refitted the near divider fed back on itself: each resize made
/// macOS reshuffle items near the notch, which moved the edge the next fit measured.
@Suite(.timeLimit(.minutes(1))) struct DividerLengthOwnershipTests {
    @Test func refreshOnlyMeasuresTheDividers() async {
        let system = FakeMenuBar(fixtureInput([editor]), children: [editor: [child(0, x: 1040)]])
        system.state.withLock { state in
            let frames = state.dividers
            state.dividers = DividerFrames(far: frames.far, near: frames.near, windows: frames.windows, resized: true)
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        await engine.refresh(.invalidateAll)
        let requests = system.state.withLock { $0.lengthRequests }
        #expect(!requests.isEmpty)
        #expect(requests.allSatisfy { $0 == .keep })
        #expect(await engine.currentCatalog().takenAt != .distantPast)
    }

    @Test func aBatchLeavesTheDividerAtTheNotchAlone() async throws {
        let system = FakeMenuBar(fixtureInput([editor]), children: [editor: [child(0, x: 1040)]])
        let engine = Engine26(system: system)
        try await engine.perform([])
        let requests = system.state.withLock { $0.lengthRequests }
        #expect(requests.allSatisfy { $0 == .keep })
    }

    @Test func fitVerifiesTheAXFrameWhenTheDividerIgnoresTheWrite() async throws {
        let disk = MenuBarChild(index: 0, identifier: nil, title: "Disk Growth",
                                frame: CGRect(x: 933, y: 4, width: 48, height: 24))
        // Disk Growth was parked when the batch started. A drop shifted it right before the fit.
        let parked = MenuBarChild(index: 0, identifier: nil, title: disk.title,
                                  frame: disk.frame.offsetBy(dx: -34, dy: 0))
        let initial = fixtureInput().catalog(records: [editor: [parked, child(1, x: 1080)]], takenAt: .now)
        let system = FakeMenuBar(children: [editor: [disk, child(1, x: 1080)]])
        system.state.withLock { state in
            state.dividers = DividerFrames(far: state.dividers.far, near: CGRect(x: 990, y: 0, width: 48, height: 32))
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        #expect(await engine.currentCatalog().items.first?.zone == .visible)
        try await engine.fitNearDivider(order: MoveOrder(initial.catalog), batch: 1)
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.exactly(82), .exactly(48)])
        #expect(await engine.currentCatalog().notchOverflow?.keys == [.app(editor.bundleID)])
        #expect(await engine.currentCatalog().items.first?.frame.maxX == 981)
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func aMenuBarMoveUsesTheMeasuredWindowWithoutPrefitting() async throws {
        let system = FakeMenuBar(fixtureInput([editor, control]),
                                 children: [editor: [child(0, x: 1040)], control: [child(0, x: 1000)]])
        system.state.withLock { state in
            state.onDrop = {
                $0.children[editor] = [child(0, x: 1046)]
                $0.children[control] = [child(0, x: 1086)]
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(.app(editor.bundleID), to: .menuBar, at: 0)])
        let requests = system.state.withLock { $0.lengthRequests }.filter { $0 != .keep }
        #expect(requests.isEmpty)
    }
}

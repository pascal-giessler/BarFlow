import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct DividerSideTests {
    private func input(_ windows: [MenuBarWindow]) -> CatalogInput {
        CatalogInput(apps: [editor], screens: [laptop], windows: windows, trusted: true,
                     dividerIDs: (far: 7, near: 8))
    }

    @Test func onlyFullyParkedFramesCountBetweenMatchedDividers() {
        let far = window(7, x: 696), near = window(8, x: 1000)
        let records = [editor: [child(0, x: 730), child(1, x: 731), child(2, x: 935),
                                child(3, x: 936), child(4, x: 970)]]
        let catalog = input([far, near]).catalog(records: records, takenAt: .now).catalog
        #expect(catalog.items.map(\.zone) == [.visible, .notchZone, .notchZone, .visible, .visible])
        #expect(catalog.items.allSatisfy { $0.side == .shelf })
        let moved = input([far, window(8, x: 900)]).catalog(records: records, takenAt: .now).catalog
        #expect(moved.items[2].zone == .visible)
    }

    @Test func catalogAndDropUseTheSameButtonEdgesInsideTheWindows() {
        let far = window(7, x: 704), near = window(8, x: 942)
        let sample = CatalogInput(apps: [editor], screens: [laptop], windows: [far, near], trusted: true,
                                  dividerIDs: (far: 7, near: 8), dividerInset: 8)
        let edges = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0))
        let records = [editor: [child(0, x: 731), child(1, x: 929), child(2, x: 930)]]
        let catalog = sample.catalog(records: records, takenAt: .now).catalog
        #expect(catalog.items.map(\.zone) == [.notchZone, .notchZone, .visible])
        let drop = MoveDestination(region: .notchZone, left: nil, right: nil)
        for item in catalog.items {
            let parked = drop.contains(item.frame, frames: [:], dividers: edges, notchEdge: 956)
            #expect((item.zone == .notchZone) == parked)
        }
    }

    @Test func classifiesAgainstBothRealWindowsFromEachRead() async {
        let far = window(7, x: -40), near = window(8, x: 1000)
        let system = FakeMenuBar(input([near, far]), children: [
            editor: [child(0, x: -80), child(1, x: 970), child(2, x: 1050)]
        ])
        let engine = Engine26(system: system)
        await engine.refresh()
        let first = await engine.currentCatalog()
        #expect(first.items.map(\.side) == [.offScreen, .shelf, .menuBar])
        #expect(first.items.map(\.zone) == [.offScreen, .visible, .visible])

        // Only the matched near window moves. AX children and button frames stay the same.
        system.state.withLock { $0.snapshot = input([far, window(8, x: 910)]) }
        await engine.refresh()
        #expect(await engine.currentCatalog().items.map(\.side) == [.offScreen, .menuBar, .menuBar])
    }

    @Test func needsBothMatchedWindowsInTheSample() {
        let far = window(7, x: -40), near = window(8, x: 1000)
        for windows in [[], [far], [near], [far, window(9, x: 1000)]] {
            let item = input(windows).catalog(records: [editor: [child(0, x: 970)]], takenAt: .now).catalog.items.first
            #expect(item?.zone == .visible)
            #expect(item?.side == nil)
        }
    }

    @Test func usesZoneOnADisplayWithoutMatchedDividers() {
        let external = MenuBarScreen(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), notch: nil, barHeight: 24)
        let sample = CatalogInput(apps: [editor], screens: [external, laptop],
                                  windows: [window(7, x: -40), window(8, x: 1000)], trusted: true,
                                  dividerIDs: (far: 7, near: 8))
        let item = sample.catalog(records: [editor: [child(0, x: -200)]], takenAt: .now).catalog.items.first
        #expect(item?.zone == .visible)
        #expect(item?.side == nil)
    }

    @Test func forcedReadRetriesWhenAnOwnersCachedPositionPredatesTheDrop() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1000)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock {
            $0.failures.insert(editor)
            $0.children[editor] = [child(0, x: 1030)]
        }
        let read = Task { await engine.refreshNow() }
        defer { read.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while system.state.withLock({ $0.reads[editor] == 1 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(system.state.withLock { ($0.reads[editor] ?? 0) > 1 })
        _ = system.state.withLock { $0.failures.remove(editor) }
        #expect(await read.value.items.first?.frame.minX == 1030)
    }

    @Test func forcedReadWaitsForSlidingAndReadsAgainWhenPositionsAreUnchanged() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1000)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock {
            $0.onDrop = { _ in }
            $0.slidingChildren = [1010, 1020, 1030].map { [editor: [child(0, x: $0)]] }
        }
        let resting = await engine.refreshNow()
        #expect(resting.items.first?.frame.minX == 1030)
        let reads = system.state.withLock { $0.reads[editor] }
        let again = await engine.refreshNow()
        #expect(again.items == resting.items && again.takenAt > resting.takenAt)
        #expect(system.state.withLock { $0.reads[editor] } == (reads ?? 0) + 1)
    }
}

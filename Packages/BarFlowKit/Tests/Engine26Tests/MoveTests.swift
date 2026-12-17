import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite(.timeLimit(.minutes(1))) struct EngineMoveTests {
    private let key = ItemKey.app(editor.bundleID)

    /// A press left of the notch (771 on the fixture laptop) happens just inside it, and the drop
    /// shifts by the same distance (MenuBarDrag.pressPoints).
    private func notchGesture(from x: CGFloat, to target: CGFloat) -> [FakeMenuBar.Action] {
        let press = 771 + MenuBarDrag.notchPressInset
        return gesture(from: press, to: target + press - x)
    }

    private func gesture(from x: CGFloat, to target: CGFloat, y: CGFloat = 16) -> [FakeMenuBar.Action] {
        let point = CGPoint(x: target, y: y)
        return [.save, .command(.down, CGPoint(x: x, y: 16)), .command(.dragged, point), .command(.up, point),
                .restore(CGPoint(x: 50, y: 400))]
    }

    @Test func swapsAcrossOwnersAndAcceptsARedrawAfterTheDrop() async throws {
        let system = FakeMenuBar(fixtureInput([editor, control]),
                                 children: [editor: [child(0, x: 1040)], control: [child(0, x: 1000)]])
        system.state.withLock { state in
            state.onDrop = {
                $0.children[editor] = [child(0, x: 1046)]
                $0.children[control] = [child(0, x: 1086)]
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(key, to: .menuBar, at: 0)])
        #expect(system.state.withLock { $0.actions } == gesture(from: 1052, to: 1006))
        #expect(system.state.withLock { $0.inputs > 1 && $0.trackedReads == 0 })
        #expect(await engine.currentCatalog().items.map(\.key) == [key, .app(control.bundleID)])
    }

    /// A press off screen can only reach the host, which moves nothing: on device the applier
    /// retried dragging Codex from x -4260 every 4.5 s. The far divider is shortened first so the
    /// item slides on screen, and restored after the move.
    @Test func anItemBehindTheFarDividerMovesOnceTheFarDividerIsShortened() async throws {
        let system = FakeMenuBar(fixtureInput([editor, control]),
                                 children: [editor: [child(0, x: -4000)], control: [child(0, x: 1000)]])
        system.state.withLock { state in
            state.onFarChange = { state, expanded in
                if !expanded { state.children[editor] = [child(0, x: 700)] }
            }
            state.onDrop = {
                $0.children[editor] = [child(0, x: 1046)]
                $0.children[control] = [child(0, x: 1086)]
            }
        }
        let engine = Engine26(system: system)
        await engine.refresh()
        let destination = MoveDestination(region: .menuBar, left: nil, right: .app(control.bundleID))
        try await engine.relocate(ItemMove(key, to: .menuBar, at: 0), to: destination)
        let actions = system.state.withLock { $0.actions }
        let presses = actions.compactMap { action -> CGPoint? in
            if case .command(.down, let point) = action { return point } else { return nil }
        }
        #expect(presses.count == 1 && presses.allSatisfy { $0.x >= 0 })
        #expect(system.state.withLock { $0.farRequests } == [false, true])
    }

    /// Live run 2026-12-12: parking Corsair dropped it at the far divider's left end (x -4305),
    /// off screen, where a drop only reaches the host and moves nothing. The far divider is
    /// shortened first so its left end is on screen, and gets its length back afterwards.
    @Test func parkingOffScreenDropsBeforeTheShortenedFarDivider() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1000)]])
        system.state.withLock { state in
            let full = state.dividers.far
            state.onFarChange = { state, expanded in
                if expanded { state.children[editor] = [child(0, x: -10040)] }
                state.dividers = DividerFrames(far: expanded ? full : CGRect(x: 680, y: 0, width: 24, height: 32),
                                               near: state.dividers.near)
            }
            state.onDrop = { $0.children[editor] = [child(0, x: 650)] }
        }
        let engine = Engine26(system: system)
        await engine.refresh()
        try await engine.relocate(ItemMove(key, to: .offScreen, at: 0),
                                  to: MoveDestination(region: .offScreen, left: nil, right: nil))
        #expect(system.state.withLock { $0.actions } == gesture(from: 1012, to: 678))
        #expect(system.state.withLock { $0.farRequests } == [false, true])
    }

    @Test(arguments: [false, true])
    func windowMagnetFollowsWindow231AndMustCrossTheFarWindow(stuck: Bool) async throws {
        let magnet = MenuBarApp(pid: 88, bundleID: "com.crowdcafe.windowmagnet", name: "Window Magnet")
        let key = ItemKey.app(magnet.bundleID)
        let system = FakeMenuBar()
        @Sendable func install(_ x: CGFloat, expanded: Bool, in state: inout FakeMenuBar.State) {
            let far = MenuBarWindow(id: 25214, pid: control.pid, layer: 25,
                                    frame: CGRect(x: expanded ? -3940 : 1036, y: 0,
                                                  width: expanded ? 5016 : 40, height: 33), onScreen: true)
            let near = MenuBarWindow(id: 25213, pid: control.pid, layer: 25,
                                     frame: CGRect(x: 1114, y: 0, width: 16, height: 33), onScreen: true)
            state.dividers = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0),
                                           windows: [far, near])
            state.snapshot = CatalogInput(apps: [magnet], screens: [laptop],
                                          windows: [far, near, window(231, x: x), window(885, x: 998)],
                                          trusted: true, dividerIDs: (far.id, near.id), dividerInset: 8)
        }
        system.state.withLock { state in
            state.useSnapshotWindows = true
            install(1323, expanded: true, in: &state)
            state.children[magnet] = [child(0, x: 1330)]
            state.onFarChange = { state, expanded in
                if expanded && !stuck {
                    state.children[magnet] = [child(0, x: -3980)]
                    install(-3987, expanded: true, in: &state)
                } else {
                    install(expanded ? 1076 : 1323, expanded: expanded, in: &state)
                }
            }
            // After settling but before the press, AX still reports the old slot.
            state.onNearRequest = { state, _ in
                if !state.farExpanded { install(1076, expanded: false, in: &state) }
            }
            state.onDrop = { state in
                state.children[magnet] = [child(0, x: stuck ? 1083 : 1005)]
            }
        }
        let engine = Engine26(system: system)
        await engine.refresh()
        let move = ItemMove(key, to: .offScreen, at: 0)
        let destination = MoveDestination(region: .offScreen, left: nil, right: nil)
        if stuck {
            let reason = "Could not verify the Menu bar order for \(move) after two attempts."
            await #expect(throws: ItemEngineError.paused(reason: reason)) {
                try await engine.relocate(move, to: destination)
            }
        } else {
            try await engine.relocate(move, to: destination)
            #expect(await engine.currentCatalog()[key]?.zone == .offScreen)
        }
        let attempt: [FakeMenuBar.Action] = [
            .save, .command(.down, CGPoint(x: 1095, y: 16.5)),
            .command(.dragged, CGPoint(x: 1034, y: 16.5)), .command(.up, CGPoint(x: 1034, y: 16.5)),
            .restore(CGPoint(x: 50, y: 400))
        ]
        #expect(system.state.withLock { $0.actions } == (stuck ? attempt + attempt : attempt))
        #expect(system.lastRoute.withLock { $0?.sourceWindow?.id } == 231)
        #expect(system.lastRoute.withLock { $0?.destinationWindow?.id } == 885)
        #expect(system.state.withLock { $0.farRequests } == [false, true])
    }

    /// Measured on 26.6.2: a press left of the notch never grabs an item, whatever the event
    /// fields (4 variants, 0 moves); a press under the notch with the item's window ID does, and
    /// the item follows the cursor's movement, so the drop shifts by the same distance (2/2).
    @Test func aPressLeftOfTheNotchHappensUnderTheNotchAndShiftsTheDrop() async throws {
        let system = FakeMenuBar()
        let source = window(7, x: 677)
        let input = fixtureInput(windows: [source, window(8, x: 715)])
        let drag = MenuBarDrag(mouse: system, cursor: system, interval: .zero)
        try await drag.perform(from: CGPoint(x: 689, y: 16.5), to: CGPoint(x: 759, y: 16.5), input: input,
                               dividers: DividerFrames(far: .zero, near: .zero))
        let press = CGFloat(771 + MenuBarDrag.notchPressInset)
        #expect(system.state.withLock { $0.actions } == [
            .save, .command(.down, CGPoint(x: press, y: 16.5)),
            .command(.dragged, CGPoint(x: 759 + press - 689, y: 16.5)),
            .command(.up, CGPoint(x: 759 + press - 689, y: 16.5)), .restore(CGPoint(x: 50, y: 400)),
        ])
        #expect(system.lastRoute.withLock { $0?.sourceWindow?.id } == 7)
    }

    @Test func relocationWaitsForBothItemWindowsToSettle() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1100), child(1, x: 1000)]])
        let engine = Engine26(system: system)
        await engine.refresh()
        system.state.withLock { state in
            state.slidingChildren = [0, 10, 20, 30].map { offset in
                [editor: [child(0, x: 1100 + offset), child(1, x: 1000 + offset)]]
            }
            state.onDrop = { $0.children[editor] = [child(0, x: 1000), child(1, x: 1040)] }
        }
        let destination = MoveDestination(region: .menuBar, left: nil, right: .app(editor.bundleID, index: 1))
        try await engine.relocate(ItemMove(key, to: .menuBar, at: 0), to: destination)
        #expect(system.state.withLock { $0.actions } == gesture(from: 1142, to: 1036))
    }

    @Test func replacingAWindowAtTheSameFrameRestartsSettling() async {
        let system = FakeMenuBar()
        system.state.withLock {
            $0.onDrop = { _ in }
            $0.slidingChildren = [0, 1, 2].map { [editor: [child($0, x: 1000)]] }
        }
        let input = await Engine26(system: system).settledInput()
        #expect(input.windows.map(\.id) == [UInt32(editor.pid) * 256 + 2])
        #expect(system.state.withLock { $0.inputs } == 4)
    }

    @Test func continuousMotionReturnsTheLastSampleAtTheDeadline() async {
        let system = FakeMenuBar()
        system.state.withLock {
            $0.onDrop = { _ in }
            $0.slidingChildren = (0..<30).map { [editor: [child(0, x: CGFloat($0))]] }
        }
        let input = await Engine26(system: system).settledInput()
        let reads = system.state.withLock { $0.inputs }
        #expect((2..<30).contains(reads))
        #expect(input.windows.first?.frame.minX == CGFloat(reads - 1))
    }

    @Test func alignmentRebuildsTheBoundaryAfterEachSlide() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 810), child(1, x: 930), child(2, x: 1000)]])
        let engine = Engine26(system: system)
        system.state.withLock { state in
            let aligned = state.dividers
            let initial = DividerFrames(far: aligned.far, near: CGRect(x: 750, y: 0, width: 24, height: 32))
            state.dividers = initial
            // The launch snapshot puts item 1 on the right. By the first drag it
            // has settled to the left of item 2, the first visible neighbour.
            state.slidingChildren = [
                [editor: [child(0, x: 810), child(1, x: 992), child(2, x: 930)]],
                state.children,
            ]
            state.onDrop = { state in
                if state.dividers.near == initial.near {
                    state.dividers = DividerFrames(far: aligned.far, near: initial.near.offsetBy(dx: 140, dy: 0))
                    // Item 2 settles under the notch and item 1 settles to its right.
                    state.slidingChildren = [0, 10, 20].map { offset in
                        [editor: [child(0, x: 810), child(1, x: 1020 + offset), child(2, x: 938 - offset)]]
                    }
                } else {
                    state.dividers = aligned
                }
            }
        }
        try await engine.perform([])
        #expect(system.state.withLock { $0.actions } == notchGesture(from: 762, to: 1006) + gesture(from: 902, to: 1046))
    }

    /// Measured on 26.6.2 (live run 2026-12-12): dragging the near divider right across an item
    /// that straddles the notch's right edge overshot past the next item, and the drag back didn't
    /// take. Leftward drags from the visible bar to under the notch are verified, so the aligner
    /// moves the straddling item left of the divider instead.
    @Test func alignmentMovesAnItemStraddlingTheNotchEdgeInsteadOfTheDivider() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 800), child(1, x: 935), child(2, x: 1000)]])
        system.state.withLock { state in
            state.dividers = DividerFrames(far: state.dividers.far, near: CGRect(x: 908, y: 0, width: 24, height: 32))
            state.onDrop = { $0.children[editor] = [child(0, x: 800), child(1, x: 870), child(2, x: 1000)] }
        }
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(system.state.withLock { $0.actions } == gesture(from: 947, to: 914))
    }

    @Test func alignmentUsesAPhysicalPrefixForInterleavedZones() async throws {
        // The last item sits below the Menu bar, so it is off-screen even though its
        // horizontal position is to the right of a visible item.
        let system = FakeMenuBar(children: [editor: [child(0, x: 810), child(1, x: 1000), child(2, x: 1040, y: 40)]])
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(await engine.currentCatalog().items.map(\.zone) == [.notchZone, .visible, .offScreen])
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func unresponsiveDividerPausesTheBatchAfterTwoDrags() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 810), child(1, x: 1000)]])
        system.state.withLock {
            $0.dividers = DividerFrames(far: $0.dividers.far, near: CGRect(x: 750, y: 0, width: 24, height: 32))
        }
        let engine = Engine26(system: system)
        await #expect(throws: ItemEngineError.paused(reason: "Could not position the near Menu bar divider.")) {
            try await engine.perform([ItemMove(key, to: .menuBar, at: 0)])
        }
        let attempt = notchGesture(from: 762, to: 1006)
        #expect(system.state.withLock { $0.actions } == attempt + attempt)
    }

    @Test func parksAtEachDividerAndPublishesTheResult() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1040), child(1, x: 1000)]])
        system.state.withLock { state in
            state.onDrop = {
                if $0.children[editor]?.first?.frame.minX == 1040 {
                    $0.children[editor] = [child(0, x: 910), child(1, x: 1000)]
                } else {
                    $0.children[editor] = [child(0, x: 910), child(1, x: -10040)]
                }
            }
        }
        let engine = Engine26(system: system)
        let second = ItemKey.app(editor.bundleID, index: 1)
        try await engine.perform([ItemMove(key, to: .notchZone, at: 0), ItemMove(second, to: .offScreen, at: 99)])
        #expect(system.state.withLock { $0.actions } == gesture(from: 1052, to: -5) + gesture(from: 1012, to: 678))
        let catalog = await engine.currentCatalog()
        #expect(catalog[key]?.zone == .notchZone && catalog[second]?.zone == .offScreen)
    }

    @Test func retriesOnceWithFreshFramesThenStopsTheBatch() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1040), child(1, x: 1000)]])
        system.state.withLock {
            $0.onDrop = { $0.children[editor] = [child(0, x: 1086), child(1, x: 1046)] }
        }
        let engine = Engine26(system: system)
        let move = ItemMove(key, to: .menuBar, at: 0)
        let cause = ItemEngineError.paused(reason: "Could not verify the Menu bar order for \(move) after two attempts.")
        await #expect(throws: ItemEngineError.moveFailed(move, cause: cause)) {
            try await engine.perform([move, ItemMove(key, to: .offScreen, at: 0)])
        }
        #expect(system.state.withLock { $0.actions } == gesture(from: 1052, to: 1006) + gesture(from: 1098, to: 1052))
    }

    @Test func failureNamesTheSecondMoveForTheSameItem() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1040)]])
        system.state.withLock { $0.onDrop = { $0.children[editor] = [child(0, x: 910)] } }
        let engine = Engine26(system: system)
        let first = ItemMove(key, to: .notchZone, at: 0)
        let failed = ItemMove(key, to: .menuBar, at: 3)
        let cause = ItemEngineError.paused(reason: "Invalid insertion index for \(failed).")
        await #expect(throws: ItemEngineError.moveFailed(failed, cause: cause)) {
            try await engine.perform([first, failed])
        }
        #expect(system.state.withLock { $0.actions } == gesture(from: 1052, to: -5))
        #expect(await engine.currentCatalog()[key]?.zone == .notchZone)
    }

    @Test func hiddenMenuBarKeepsOnlyTheLatestBatch() async throws {
        let system = FakeMenuBar(fixtureInput(windows: [window(4, x: 0, y: -33, layer: 24)]),
                                 children: [editor: [child(0, x: 1040, y: -28)]])
        system.state.withLock { $0.onDrop = { $0.children[editor] = [child(0, x: 910)] } }
        let engine = Engine26(system: system)
        await engine.refresh()
        let first = Task { try await engine.perform([ItemMove(key, to: .offScreen, at: 0)]) }
        while system.state.withLock({ $0.inputs }) < 2 { await Task.yield() }
        let newer = Task { try await engine.perform([ItemMove(key, to: .notchZone, at: 0)]) }
        await #expect(throws: ItemEngineError.paused(reason: "A newer batch replaced the queued moves.")) {
            try await first.value
        }
        #expect(system.state.withLock { $0.actions.isEmpty })
        system.state.withLock {
            $0.snapshot = fixtureInput(windows: [window(4, x: 0, layer: 24, onScreen: true)])
            $0.children[editor] = [child(0, x: 1040)]
        }
        await engine.refresh(.invalidateAll)
        try await newer.value
        #expect(system.state.withLock { $0.actions } == gesture(from: 1052, to: -5))
    }

    @Test func deniedAccessibilityNeverStartsADrag() async {
        let system = FakeMenuBar(fixtureInput(trusted: false))
        let engine = Engine26(system: system)
        await #expect(throws: ItemEngineError.needsAccessibility) {
            try await engine.perform([ItemMove(key, to: .offScreen, at: 0)])
        }
        #expect(system.state.withLock { $0.actions.isEmpty && $0.fits == 0 })
    }

    @Test(arguments: [910, 990])
    func opensOffScreenItemAndReturnsItWhenItsMenuDisappears(temporaryX: CGFloat) async throws {
        let old = window(1, layer: 101, pid: editor.pid, onScreen: true)
        let system = FakeMenuBar(children: [editor: [child(0, x: -10040)]]) { fake, _ in
            fake.state.withLock { $0.menus.append(window(2, layer: 101, pid: editor.pid, onScreen: true)) }
        }
        system.state.withLock { state in
            state.menus = [old]
            state.dividers = DividerFrames(far: state.dividers.far, near: CGRect(x: 1043, y: 0, width: 24, height: 32))
            state.onDrop = {
                let x: CGFloat = $0.children[editor]?.first?.frame.minX == -10040 ? temporaryX : -10040
                $0.children[editor] = [child(0, x: x)]
            }
        }
        let engine = Engine26(system: system)
        let result = try await engine.open(key)
        #expect(result.path == .movedFirst)
        #expect(system.state.withLock { $0.pressed } == [0])
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698))
        var updates = engine.catalogUpdates().makeAsyncIterator()
        #expect(await updates.next()?[key]?.zone == (temporaryX < 956 ? .notchZone : .visible))
        system.state.withLock { $0.menus = [old] }
        // A pre-drag AX refresh may publish the notch-zone position once more.
        while let catalog = await updates.next() {
            if catalog[key]?.zone == .offScreen { break }
        }
        #expect(await engine.currentCatalog()[key]?.zone == .offScreen)
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698) + gesture(from: temporaryX + 12, to: 678))
    }

    /// Caffeine toggles on a left click and shows no menu. On device that waited out the timeout
    /// with the whole Shelf exposed, failed the open and re-arranged the Menu bar.
    @Test func actionItemWithoutAMenuOpensAndReturnsOffScreenAtOnce() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: -10040)]])
        system.state.withLock { state in
            state.dividers = DividerFrames(far: state.dividers.far, near: CGRect(x: 1043, y: 0, width: 24, height: 32))
            state.onDrop = {
                let x: CGFloat = $0.children[editor]?.first?.frame.minX == -10040 ? 910 : -10040
                $0.children[editor] = [child(0, x: x)]
            }
        }
        let engine = Engine26(system: system, openTimeout: .seconds(5), noMenuGrace: .milliseconds(40))
        // Before, this waited out the timeout and threw instead of returning.
        let result = try await engine.open(key)
        #expect(result.path == .movedFirst)
        #expect(system.state.withLock { $0.pressed } == [0])
        var updates = engine.catalogUpdates().makeAsyncIterator()
        while let catalog = await updates.next() {
            if catalog[key]?.zone == .offScreen { break }
        }
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698) + gesture(from: 922, to: 678))
    }

    /// Vorssaint shows a window-style panel at the status level (25), below the Menu bar, not a
    /// menu. Taken for "no menu", the item went back off-screen and closed it (log 2026-12-17 17:19).
    @Test func aPanelAtTheStatusLevelCountsAsOpenUntilItCloses() async throws {
        let panel = MenuBarWindow(id: 20, pid: editor.pid, layer: 25,
                                  frame: CGRect(x: 700, y: 38, width: 358, height: 426), onScreen: true)
        let system = FakeMenuBar(children: [editor: [child(0, x: -10040)]], onPress: { system, _ in
            system.state.withLock { $0.menus = [panel] }
        })
        system.state.withLock { state in
            state.dividers = DividerFrames(far: state.dividers.far, near: CGRect(x: 1043, y: 0, width: 24, height: 32))
            state.onDrop = {
                let x: CGFloat = $0.children[editor]?.first?.frame.minX == -10040 ? 910 : -10040
                $0.children[editor] = [child(0, x: x)]
            }
        }
        let engine = Engine26(system: system, openTimeout: .seconds(5), noMenuGrace: .milliseconds(40))
        let result = try await engine.open(key)
        #expect(result.path == .movedFirst)
        // Without the panel the item went back within about 0.4 s.
        try await Task.sleep(for: .seconds(1))
        // Still out: no drag back while the panel is up.
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698))
        system.state.withLock { $0.menus = [] }
        var updates = engine.catalogUpdates().makeAsyncIterator()
        while let catalog = await updates.next() {
            if catalog[key]?.zone == .offScreen { break }
        }
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698) + gesture(from: 922, to: 678))
    }

    @Test func firstInstallPositionsTheNearDividerAroundExistingItems() async throws {
        let system = FakeMenuBar()
        // The zero-length divider has two visible neighbours on its left.
        @Sendable func install(_ width: CGFloat, in state: inout FakeMenuBar.State) {
            let far = CGRect(x: 961 - width - 10000, y: 4, width: 10000, height: 24)
            let near = CGRect(x: 1051 - width, y: 4, width: width, height: 24)
            let windows = [far, near].enumerated().map {
                MenuBarWindow(id: UInt32(1 + $0.offset), pid: control.pid, layer: 25,
                              frame: $0.element.insetBy(dx: -8, dy: 0), onScreen: true)
            }
            state.dividers = DividerFrames(far: far, near: near, windows: windows)
            state.snapshot = CatalogInput(apps: [editor], screens: [laptop], windows: windows, trusted: true,
                                          dividerIDs: (1, 2), dividerInset: 8)
            state.children[editor] = [969..<1007, 1007..<1043].enumerated().map { index, x in
                MenuBarChild(index: index, identifier: nil, title: nil,
                             frame: CGRect(x: CGFloat(x.lowerBound) - width, y: 4, width: CGFloat(x.count), height: 24))
            }
        }
        system.state.withLock { state in
            install(0, in: &state)
            state.onNearRequest = { state, request in
                if request == .grip { install(24, in: &state) }
                state.dividers.resized = request == .grip
            }
            state.onDrop = {
                $0.dividers = DividerFrames(far: CGRect(x: -9103, y: 4, width: 10000, height: 24),
                                             near: CGRect(x: 913, y: 4, width: 24, height: 24))
                $0.snapshot = fixtureInput()
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([])
        #expect(system.state.withLock { $0.actions } == gesture(from: 1039, to: 951))
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.grip])
    }

    @Test func emptyNotchZoneUsesTheFarRightEdgeWhenNearWidthIsZero() async throws {
        let system = FakeMenuBar(children: [editor: [child(0, x: 1000)]])
        system.state.withLock {
            let far = CGRect(x: -9044, y: 0, width: 10000, height: 32)
            $0.dividers = DividerFrames(far: far, near: CGRect(x: 956, y: 0, width: 0, height: 32))
            $0.onDrop = {
                $0.children[editor] = [child(0, x: 910)]
                $0.dividers = DividerFrames(far: far.offsetBy(dx: -46, dy: 0), near: $0.dividers.near)
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(key, to: .notchZone, at: 0)])
        #expect(system.state.withLock { $0.actions } == gesture(from: 1012, to: 950))
    }

    @Test func offScreenDragAddressesTheWindowHost() {
        let hosted = window(19, x: -10040, pid: control.pid)
        let edges = DividerFrames(far: .zero, near: .zero)
        let route = DragRoute(from: CGPoint(x: -10028, y: 16), to: CGPoint(x: 956, y: 16),
                              input: fixtureInput(windows: [hosted]), dividers: edges)
        #expect(route.needsHostDelivery && route.sourceWindow?.id == 19 && route.sourceWindow?.pid == control.pid)
    }

    @Test func unrelatedMenuCannotCompleteAnOffScreenOpenAndTimeoutRestoresParking() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: -10040)]]) { fake, _ in
            fake.state.withLock { $0.menus = [window(4, layer: 101, pid: 123, onScreen: true)] }
        }
        system.state.withLock { state in
            state.onDrop = {
                let x: CGFloat = $0.children[editor]?.first?.frame.minX == -10040 ? 910 : -10040
                $0.children[editor] = [child(0, x: x)]
            }
        }
        let engine = Engine26(system: system, openTimeout: .milliseconds(50))
        await #expect(throws: ItemEngineError.timedOut) { _ = try await engine.open(key) }
        #expect(await engine.currentCatalog()[key]?.zone == .offScreen)
        #expect(system.state.withLock { $0.actions } == gesture(from: -10028, to: 698) + gesture(from: 922, to: 678))
    }
    @Test func alignmentStopsIfTheGripNeverAppears() async {
        let system = FakeMenuBar(children: [editor: [child(0, x: 980)]])
        system.state.withLock {
            $0.dividers = DividerFrames(far: $0.dividers.far, near: CGRect(x: 1051, y: 0, width: 0, height: 33))
        }
        await #expect(throws: ItemEngineError.paused(reason: "Could not obtain a grip on the near Menu bar divider.")) {
            try await Engine26(system: system).perform([])
        }
        #expect(system.state.withLock { $0.actions.isEmpty })
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.grip])
    }
}

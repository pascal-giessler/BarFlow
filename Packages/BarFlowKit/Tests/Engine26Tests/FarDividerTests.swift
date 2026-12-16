import Foundation
import Synchronization
import ItemEngine
import ItemIdentity
import Testing
@testable import Engine26

@Suite struct FarDividerTests {
    @Test(arguments: [CGFloat(0), 1920, -1728])
    func fullAndEmptyNotchBoundEveryIntermediateDrop(origin: CGFloat) throws {
        for (width, notch, near) in [(1728, 771...956, 1071), (1800, 815...985, 1090), (2048, 926...1122, 1450)] {
            let frame = CGRect(x: origin, y: 0, width: CGFloat(width), height: 1080)
            let range = (origin + CGFloat(notch.lowerBound))...(origin + CGFloat(notch.upperBound))
            let geometry = MenuBarScreen(frame: frame, notch: range, barHeight: 33).geometry(children: [])
            for spacing: CGFloat in [4, 12, 16] {
                let length = FarDivider.restingLength(on: geometry, nearX: origin + CGFloat(near),
                                                      spacing: spacing, leftmostX: origin)
                #expect(length == 1500)
                for right in [range.lowerBound - 3, range.lowerBound, range.upperBound - 38,
                              range.upperBound, origin + CGFloat(near)] {
                    let window = CGRect(x: right - length - spacing, y: 0, width: length + spacing, height: 33)
                    #expect(window.minX < origin)
                    #expect(window.midX > origin + 8)
                    let drop = try #require(FarDivider.drop(in: window, on: frame))
                    #expect(frame.contains(drop) && window.contains(drop))
                    #expect(drop.x >= origin + 8 && drop.x < window.midX)
                    if window.midX - origin >= 24 { #expect(drop.x <= window.midX - 16) }
                }
            }
        }
    }

    @Test func fallsBackWhenEitherExtremeIsUnsafe() {
        func length(_ width: CGFloat, _ notch: ClosedRange<CGFloat>?, _ near: CGFloat, left: CGFloat = 0) -> CGFloat {
            let frame = CGRect(x: 0, y: 0, width: width, height: 1080)
            let geometry = MenuBarScreen(frame: frame, notch: notch, barHeight: 33).geometry(children: [])
            return FarDivider.restingLength(on: geometry, nearX: near, spacing: 16, leftmostX: left)
        }
        #expect(length(1440, 627...813, 940) == 10_000)
        #expect(length(3440, 1610...1830, 2100) == 10_000)
        #expect(length(1728, 771...956, 1516) == 10_000)
        #expect(length(1728, 771...956, 1071, left: -1920) == 10_000)
        #expect(length(1920, nil, 1300) == 10_000)
        // A 150 pt near fit can roll back to zero and uncover x1516.
        let fitted = CGRect(x: 1366, y: 0, width: 166, height: 33)
        #expect(FarDivider.restingLength(on: laptop.geometry(children: []), near: fitted,
                                         spacing: 16, leftmostX: 0) == 10_000)
        #expect(FarDivider.drop(in: CGRect(x: -758, y: 0, width: 1516, height: 33), on: laptop.frame) == nil)
    }

    private static let names = ["Codex", "Ollama", "1Password", "Spotlight", "Hidden"]
    private static let widths: [CGFloat] = [38, 32, 32, 32, 38]
    private static let ids: [UInt32] = [304, 112, 82, 48, 77]

    private static func key(_ index: Int) -> ItemKey { .app(editor.bundleID, index: index) }

    /// The right edge stays fixed. The negative numbers are the two
    /// dividers. Only the scripted drag or resize changes physical order.
    private static func install(_ row: [Int], in state: inout FakeMenuBar.State, farWidth: CGFloat = 1516,
                                nearWidth: CGFloat = 16, end: CGFloat = 1119, screen: MenuBarScreen = laptop) {
        var right = end
        var windows: [MenuBarWindow] = []
        var children: [MenuBarChild] = []
        for index in row.reversed() {
            let width = index == -1 ? farWidth : index == -2 ? nearWidth : widths[index]
            right -= width
            let frame = CGRect(x: right, y: 0, width: width, height: 33)
            let id: UInt32 = index == -1 ? 711 : index == -2 ? 709 : ids[index]
            windows.append(MenuBarWindow(id: id, pid: control.pid, layer: 25, frame: frame, onScreen: right >= 0))
            if index >= 0 {
                children.append(MenuBarChild(index: index, identifier: nil, title: names[index],
                                             frame: frame.insetBy(dx: index == 0 ? 7 : -1, dy: 4.5)))
            }
        }
        let far = windows.first { $0.id == 711 }!
        let near = windows.first { $0.id == 709 }!
        state.dividers = DividerFrames(far: far.frame.insetBy(dx: 8, dy: 0), near: near.frame.insetBy(dx: 8, dy: 0),
                                       windows: [far, near], nearLength: nearWidth - 16)
        state.useSnapshotWindows = true
        state.snapshot = CatalogInput(apps: [editor], screens: [screen], windows: windows, trusted: true,
                                      dividerIDs: (711, 709), dividerInset: 8)
        state.children[editor] = children
    }

    @Test(arguments: [false, true])
    func legacyLaunchShrinksOnceAndVerifiesOrder(exchange: Bool) async throws {
        let system = FakeMenuBar()
        system.state.withLock { state in
            state.requestedFarLength = 10_000
            Self.install([4, -1, 0, 1, -2, 3], in: &state, farWidth: 5016)
            state.onFarLength = { state, length in
                #expect(length == 1500)
                Self.install(exchange ? [4, -1, 1, 0, -2, 3] : [4, -1, 0, 1, -2, 3], in: &state)
            }
        }
        let engine = Engine26(system: system)
        await engine.refresh(.discovery)
        await engine.synchronize()
        await engine.refresh(.invalidateAll)
        #expect(system.state.withLock { $0.farLengths } == [1500])
        #expect(system.state.withLock { $0.verifiedFixedLength } == !exchange)
        #expect(await engine.currentCatalog()[Self.key(4)]?.zone == .offScreen)
        if exchange {
            await #expect(throws: ItemEngineError.paused(reason: "The Menu bar order changed while setting the far divider length.")) {
                try await engine.perform([])
            }
        }
        #expect(system.state.withLock { $0.actions.isEmpty })
    }

    @Test func measuredLeftHalfDropTargetsTheRealWindowAndLeavesTheStackHidden() async throws {
        let system = FakeMenuBar()
        system.state.withLock { state in
            // farleft.log, F0 at 900...938. Use another 38 pt item for the gap.
            Self.install([1, -1, 4, 0, -2], in: &state, end: 954)
            state.onDrop = { state in
                Self.install([1, 0, -1, 4, -2], in: &state, end: 954)
            }
        }
        let engine = Engine26(system: system)
        let move = ItemMove(Self.key(0), to: .offScreen, at: 0)
        await engine.synchronize()
        try await engine.relocate(move, to: MoveDestination(region: .offScreen, left: nil, right: nil))
        try await engine.relocate(move, to: MoveDestination(region: .offScreen, left: nil, right: nil))
        let route = try #require(system.lastRoute.withLock { $0 })
        #expect(route.destinationWindow?.id == 711)
        #expect(route.destinationWindow?.frame == CGRect(x: -654, y: 0, width: 1516, height: 33))
        #expect(!route.needsHostDelivery)
        #expect(system.state.withLock { $0.actions.filter { $0 == .command(.up, CGPoint(x: 60, y: 16.5)) }.count } == 1)
        #expect(system.state.withLock { $0.farLengths.isEmpty })
        let catalog = await engine.currentCatalog()
        #expect(catalog.items.filter { $0.zone == .offScreen }.map(\.key) == [Self.key(1), Self.key(0)])
        #expect(catalog.farDividerMaxX == 900)
    }

    @Test func parkRunAfterFailedNearFitSettlesWithoutRegrowth() async throws {
        let system = FakeMenuBar()
        let row = [4, -1, 0, 1, 2, -2, 3]
        system.state.withLock { state in
            Self.install(row, in: &state)
            state.onNearRequest = { state, request in
                if request == .exactly(115) {
                    Self.install([4, -1, 0, 1, 2, 3, -2], in: &state, nearWidth: 131)
                } else if request == .exactly(0) {
                    Self.install(row, in: &state)
                }
            }
            state.onDrop = { state in
                guard case .command(.down, let press) = state.actions.dropLast(2).last,
                      case .command(.up, let drop) = state.actions.last else { return }
                let far = state.dividers.farWindow
                #expect(far.contains(drop) && drop.x < far.midX && drop.x > 0)
                // 00:08. Park 1Password, Ollama and Codex in that order.
                switch (state.actions.filter { $0 == .save }.count, press.x) {
                case (1, 1055): Self.install([4, 2, -1, 0, 1, -2, 3], in: &state)
                case (2, 1055): Self.install([4, 2, 1, -1, 0, -2, 3], in: &state)
                case (3, 1052): Self.install([4, 2, 1, 0, -1, -2, 3], in: &state)
                default: Issue.record("Unexpected press at \(press)")
                }
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let shelf = [2, 1, 0].map(Self.key)
        let initial = await engine.currentCatalog()
        #expect(initial.farDividerMaxX == 969)
        let failed = try await engine.prepareNotch(overflow: [], shelf: Set(shelf), menuBar: [Self.key(3)], in: initial)
        #expect(failed.notchOverflow?.gap == 115)
        try await engine.perform(shelf.map { ItemMove($0, to: .offScreen, at: 0) })
        let final = await engine.currentCatalog()
        #expect(final.parkedOffScreenOverflow == Set(shelf))
        #expect(final.farDividerMaxX == 1071)
        #expect(final.items.filter { $0.side == .offScreen }.compactMap(\.title) == ["Hidden", "1Password", "Ollama", "Codex"])
        #expect(final.items.dropLast().allSatisfy { $0.zone == .offScreen && $0.frame.maxX < 0 })
        try await engine.perform([])
        #expect(await engine.currentCatalog().items == final.items)
        #expect(system.state.withLock { $0.farLengths.isEmpty })
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 3)
        #expect(system.state.withLock { $0.lengthRequests.filter { $0 != .keep } } == [.exactly(115), .exactly(0)])
    }

    @Test func aNarrowDisplayKeepsTheGripFallback() async throws {
        let screen = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                   notch: 627...813, barHeight: 33)
        let system = FakeMenuBar()
        system.state.withLock { state in
            state.requestedFarLength = 10_000
            Self.install([-1, 0, -2, 3], in: &state, farWidth: 5016, end: 1004, screen: screen)
            state.onFarLength = { state, length in
                if length == 24 {
                    Self.install([-1, 0, -2, 3], in: &state, farWidth: 40, end: 1004, screen: screen)
                } else {
                    Self.install([0, -1, -2, 3], in: &state, farWidth: 5016, end: 1004, screen: screen)
                }
            }
            state.onDrop = { state in
                Self.install([0, -1, -2, 3], in: &state, farWidth: 40, end: 1004, screen: screen)
            }
        }
        let engine = Engine26(system: system)
        try await engine.perform([ItemMove(Self.key(0), to: .offScreen, at: 0)])
        #expect(system.state.withLock { $0.farLengths } == [24, 10_000])
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .offScreen)
    }

    @Test func openRepairsAnEscapedNeighbourThenReturnsWithoutAnotherResize() async throws {
        let system = FakeMenuBar(onPress: { system, _ in
            system.state.withLock { $0.menus = [window(10, layer: 101, pid: editor.pid, onScreen: true)] }
        })
        let initial = [4, 0, -1, 1, -2, 3]
        let opened = [4, -1, 0, 1, -2, 3]
        system.state.withLock { state in
            Self.install(initial, in: &state, end: 1004)
            state.onFarLength = { state, length in
                if length == 24 {
                    Self.install(initial, in: &state, farWidth: 40, end: 1004)
                } else {
                    // Growth lets the parked neighbour escape into the notch.
                    Self.install([-1, 4, 0, 1, -2, 3], in: &state, end: 1004)
                }
            }
            state.onDrop = { state in
                if !state.farExpanded {
                    Self.install(opened, in: &state, farWidth: 40, end: 1004)
                } else {
                    #expect(state.actions.last == .command(.up, CGPoint(x: 60, y: 16.5)))
                    Self.install(state.pressed.isEmpty ? opened : initial, in: &state, end: 1004)
                }
            }
        }
        let engine = Engine26(system: system)
        let result = try await engine.open(Self.key(0))
        #expect(result.path == .movedFirst)
        #expect(await engine.currentCatalog()[Self.key(4)]?.zone == .offScreen)
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .notchZone)
        system.state.withLock { $0.menus = [] }
        let deadline = ContinuousClock.now + .seconds(3)
        while await engine.currentCatalog()[Self.key(0)]?.zone != .offScreen, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let catalog = await engine.currentCatalog()
        #expect(catalog.items.filter { $0.zone == .offScreen }.map(\.key) == [Self.key(4), Self.key(0)])
        #expect(system.state.withLock { $0.farLengths } == [24, 1500])
        // The ignored direct drag comes first.
        #expect(system.state.withLock { $0.actions.filter { $0 == .save }.count } == 4)
    }

    /// Opening 1Password from the Shelf on a full Menu bar: the drop also pulled parked Tailscale out
    /// beside the short far divider, and regrowth put it back behind. That is where a parked item
    /// belongs, not a crossed neighbour (log 2026-12-16 07:38:52).
    @Test func regrowthMayTakeBackAParkedItemThatEscapedWithTheDrop() async throws {
        let system = FakeMenuBar(onPress: { system, _ in
            system.state.withLock { $0.menus = [window(10, layer: 101, pid: editor.pid, onScreen: true)] }
        })
        let initial = [4, 0, -1, 1, -2, 3]
        system.state.withLock { state in
            Self.install(initial, in: &state, end: 1004)
            state.onFarLength = { state, length in
                if length == 24 {
                    Self.install(initial, in: &state, farWidth: 40, end: 1004)
                } else {
                    Self.install([4, -1, 0, 1, -2, 3], in: &state, end: 1004)
                }
            }
            state.onDrop = { state in
                Self.install([-1, 4, 0, 1, -2, 3], in: &state, farWidth: 40, end: 1004)
            }
        }
        let engine = Engine26(system: system)
        let result = try await engine.open(Self.key(0))
        #expect(result.path == .movedFirst)
        #expect(await engine.currentCatalog()[Self.key(4)]?.zone == .offScreen)
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .notchZone)
        #expect(system.state.withLock { $0.farLengths } == [24, 1500])
    }

    /// Shortening the far divider to open one item reflowed the whole Menu bar and flashed the
    /// hidden stack. A ⌘-drag pressed at the landing point but aimed at the parked item's window
    /// brings it straight out (BarFlow already presses notch items this way).
    @Test func openingAParkedItemMovesItDirectlyWithoutShorteningTheFarDivider() async throws {
        let system = FakeMenuBar(onPress: { system, _ in
            system.state.withLock { $0.menus = [window(10, layer: 101, pid: editor.pid, onScreen: true)] }
        })
        system.state.withLock { state in
            Self.install([4, 0, -1, 1, -2, 3], in: &state, end: 1004)
            state.acceptsDirectDrags = true
            state.onDrop = { state in
                guard state.farExpanded else { return }
                Self.install([4, -1, 0, 1, -2, 3], in: &state, end: 1004)
            }
        }
        let engine = Engine26(system: system)
        let result = try await engine.open(Self.key(0))
        #expect(result.path == .movedFirst)
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .notchZone)
        #expect(await engine.currentCatalog()[Self.key(4)]?.zone == .offScreen)
        #expect(system.state.withLock { $0.farLengths }.isEmpty)
        #expect(system.lastRoute.withLock { $0?.sourceWindow?.id } == 304)
        #expect(system.state.withLock { $0.pressed } == [0])
    }

    /// macOS may ignore the direct drag. The open then takes the shortened far divider as before.
    @Test func anIgnoredDirectDragFallsBackToTheShortenedFarDivider() async throws {
        let system = FakeMenuBar(onPress: { system, _ in
            system.state.withLock { $0.menus = [window(10, layer: 101, pid: editor.pid, onScreen: true)] }
        })
        let initial = [4, 0, -1, 1, -2, 3]
        system.state.withLock { state in
            Self.install(initial, in: &state, end: 1004)
            state.onFarLength = { state, length in
                Self.install(length == 24 ? initial : [4, -1, 0, 1, -2, 3], in: &state,
                             farWidth: length == 24 ? 40 : 1516, end: 1004)
            }
            state.acceptsDirectDrags = true
            state.onDrop = { state in
                guard !state.farExpanded else { return }
                Self.install([4, -1, 0, 1, -2, 3], in: &state, farWidth: 40, end: 1004)
            }
        }
        let engine = Engine26(system: system)
        let result = try await engine.open(Self.key(0))
        #expect(result.path == .movedFirst)
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .notchZone)
        #expect(system.state.withLock { $0.farLengths } == [24, 1500])
    }

    /// An open that fails before its press left the item on screen. The Coordinator then saw drift
    /// and arranged the whole Menu bar behind the mask. The engine puts the item back itself.
    @Test func anOpenThatFailsBeforeItsPressParksTheItemAgain() async throws {
        let system = FakeMenuBar()
        let initial = [4, 0, -1, 1, -2, 3]
        system.state.withLock { state in
            Self.install(initial, in: &state, end: 1004)
            state.onFarLength = { state, length in
                if length == 24 {
                    Self.install(initial, in: &state, farWidth: 40, end: 1004)
                } else {
                    // Growth swallows Ollama, which belongs on screen.
                    Self.install([4, 1, -1, 0, -2, 3], in: &state, end: 1004)
                }
            }
            state.onDrop = { state in
                if state.farExpanded {
                    Self.install([4, 0, 1, -1, -2, 3], in: &state, end: 1004)
                } else {
                    Self.install([4, -1, 0, 1, -2, 3], in: &state, farWidth: 40, end: 1004)
                }
            }
        }
        let engine = Engine26(system: system)
        await #expect(throws: ItemEngineError.self) { try await engine.open(Self.key(0)) }
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .offScreen)
        #expect(system.state.withLock { $0.pressed.isEmpty })
    }

    /// Switching to a Bartop that shows several parked items shortened and regrew the far divider
    /// around every single move: 14 s for six items with the whole Menu bar reflowing each time
    /// (log 2026-12-15 22:22:51). One shortening serves the whole batch.
    @Test func unparkingSeveralItemsShortensTheFarDividerOnce() async throws {
        let system = FakeMenuBar()
        let row = Mutex([0, 1, -1, -2, 3])
        system.state.withLock { state in
            Self.install(row.withLock { $0 }, in: &state, end: 1004)
            state.onFarLength = { state, length in
                Self.install(row.withLock { $0 }, in: &state, farWidth: length == 24 ? 40 : 1516, end: 1004)
            }
            state.onDrop = { state in
                guard case .command(.down, let press) = state.actions.dropLast(2).last,
                      let pressed = state.children[editor]?.first(where: {
                          $0.frame.minX <= press.x && press.x <= $0.frame.maxX
                      })?.index else {
                    Issue.record("Drop without a pressed item")
                    return
                }
                let current = row.withLock { row in
                    row.removeAll { $0 == pressed }
                    // Codex lands right of the near divider, Ollama right of Codex.
                    let anchor = pressed == 0 ? -2 : 0
                    row.insert(pressed, at: row.firstIndex(of: anchor)! + 1)
                    return row
                }
                Self.install(current, in: &state, farWidth: state.farExpanded ? 1516 : 40, end: 1004)
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        #expect(await engine.currentCatalog()[Self.key(0)]?.zone == .offScreen)
        try await engine.perform([
            ItemMove(Self.key(0), to: .menuBar, at: 0, right: Self.key(3)),
            ItemMove(Self.key(1), to: .menuBar, at: 1, left: Self.key(0), right: Self.key(3)),
        ])
        #expect(system.state.withLock { $0.farLengths } == [24, 1500])
        #expect(row.withLock { $0 } == [-1, -2, 0, 1, 3])
        let catalog = await engine.currentCatalog()
        #expect(catalog[Self.key(0)]?.zone != .offScreen && catalog[Self.key(1)]?.zone != .offScreen)
    }

    /// Switching to a Bartop that parks six items took 11 s without a single divider resize
    /// (log 2026-12-15 23:10:19): after each drop the engine waited for the bar to settle and
    /// re-read it twice, once to check the stack and once before the next drag. A batch checks
    /// the stack once, after its last park.
    @Test func parkingSeveralItemsChecksTheStackOnce() async throws {
        func park(batched: Bool) async throws -> (reads: Int, catalog: ItemCatalog) {
            let system = FakeMenuBar()
            let row = Mutex([4, -1, 0, 1, 2, -2])
            system.state.withLock { state in
                Self.install(row.withLock { $0 }, in: &state, end: 954)
                state.onDrop = { state in
                    guard case .command(.down, let press) = state.actions.dropLast(2).last,
                          let pressed = state.children[editor]?.first(where: {
                              $0.frame.minX <= press.x && press.x <= $0.frame.maxX
                          })?.index else { return }
                    let current = row.withLock { row in
                        row.removeAll { $0 == pressed }
                        row.insert(pressed, at: row.firstIndex(of: -1)!)
                        return row
                    }
                    Self.install(current, in: &state, end: 954)
                }
            }
            let engine = Engine26(system: system)
            await engine.synchronize()
            let before = system.state.withLock { $0.inputs }
            let moves = [2, 1, 0].map { ItemMove(Self.key($0), to: .offScreen, at: 0) }
            if batched {
                try await engine.perform(moves)
            } else {
                for move in moves { try await engine.perform([move]) }
            }
            #expect(system.state.withLock { $0.farLengths.isEmpty })
            return (system.state.withLock { $0.inputs } - before, await engine.currentCatalog())
        }
        let single = try await park(batched: false)
        let batch = try await park(batched: true)
        for result in [single, batch] {
            #expect([0, 1, 2, 4].allSatisfy { result.catalog[Self.key($0)]?.zone == .offScreen })
        }
        // 31 reads before batching the check; every park but the last saves a settled read pair.
        #expect(batch.reads <= 27, "batch \(batch.reads) vs single \(single.reads)")
    }

    @Test func aNegativeCoordinateDoesNotProveTheWholeItemClearedTheDivider() throws {
        let system = FakeMenuBar()
        let input = system.state.withLock { state in
            Self.install([-1, -2, 3], in: &state)
            return state.snapshot
        }
        let far = try #require(input.dividerWindows?.far)
        let records = [editor: [child(0, x: far.minX - 18)]]
        let catalog = input.catalog(records: records, takenAt: .now).catalog
        #expect(catalog.items.first?.zone == .offScreen)
        #expect(catalog.items.first?.side == .offScreen)
        #expect(!input.hiddenItemsAreOffScreen(in: catalog))
    }

    @Test func growthThatSwallowsARightNeighbourCannotPassVerification() async {
        let system = FakeMenuBar()
        system.state.withLock { state in
            Self.install([0, -1, 1, -2, 3], in: &state, end: 1004)
            state.onFarLength = { state, length in
                if length == 24 {
                    Self.install([0, -1, 1, -2, 3], in: &state, farWidth: 40, end: 1004)
                } else {
                    // Codex made it to the Menu bar, but the far divider crossed Ollama.
                    Self.install([1, -1, -2, 0, 3], in: &state, end: 1004)
                }
            }
            state.onDrop = { state in
                Self.install([-1, 1, -2, 0, 3], in: &state, farWidth: 40, end: 1004)
            }
        }
        let engine = Engine26(system: system)
        await engine.synchronize()
        let reason = "The far divider crossed a neighbour while restoring the Menu bar."
        await #expect(throws: ItemEngineError.paused(reason: reason)) {
            try await engine.relocate(ItemMove(Self.key(0), to: .menuBar, at: 0),
                                      to: MoveDestination(region: .menuBar, left: nil, right: Self.key(3)))
        }
        #expect(system.state.withLock { $0.farLengths } == [24, 1500])
    }
}

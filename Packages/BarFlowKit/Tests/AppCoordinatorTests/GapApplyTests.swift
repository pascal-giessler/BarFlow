import Arranger
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import Testing
@testable import AppCoordinator

@MainActor @Suite struct GapApplyTests {
    private let geometry = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
                                           notch: 771...956, menuBarHeight: 33, fixedItemsMinX: 1555)
    private let shelf = ["Codex", "1Password", "Ollama", "Docker", "Claude", "Teams", "Flow",
                         "Toolbox", "MicroSnitch", "Notion", "Citrix", "Magnet"].map { ItemKey.app($0) }
    private let bar = [ItemKey.app("Spotlight")]

    private enum Row { case beforeOverflow, gap, fitted, joined, exposed, parked }

    /// 23:51, omitting Menu bar items after Spotlight. The AX buttons end at
    /// 965 and start at 1081. The corresponding windows meet the row at
    /// 972 and 1074. Docker is already behind the far divider.
    private func row(_ stage: Row, report: NotchOverflow? = nil) -> ItemCatalog {
        let fitted = stage == .fitted || stage == .joined
        let shift: CGFloat = fitted ? 118 : stage == .exposed ? 45 : 0
        let parked = stage == .parked
        let positions: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("MicroSnitch", -4408, 38, 36), ("Citrix", -4364, 24, 38), ("Toolbox", -4326, 24, 38),
            ("Teams", -4296, 38, 36), ("Flow", -4252, 46, 60), ("Notion", -4200, 34, 32),
            ("Magnet", -4160, 24, 38), ("Claude", stage == .beforeOverflow ? 931 : -4130, 42, 40),
            ("Docker", stage == .joined ? 808 : stage == .exposed ? 1028 : -4090, 47, 45),
            ("Codex", parked ? -4040 : 979 - shift, 24, 38),
            ("Ollama", parked ? -4010 : 1009 - shift, 34, 32),
            ("1Password", parked ? -3978 : 1041 - shift, 34, 32), ("Spotlight", 1089, 34, 32)
        ]
        let items = positions.map { name, x, width, footprint in
            let frame = CGRect(x: x, y: 4, width: width, height: 24)
            let side: DividerSide = x < 0 ? .offScreen : name == "Spotlight" ? .menuBar : .shelf
            let zone: Zone = side == .shelf && frame.maxX > 959 ? .visible : geometry.zone(of: frame)
            var item = MenuBarItem(key: .app(name), appName: name, title: nil, frame: frame, zone: zone, side: side)
            item.windowWidth = footprint
            return item
        }
        var result = ItemCatalog(items: items.sorted { $0.frame.minX < $1.frame.minX },
                                 geometry: geometry, notchOverflow: report)
        result.farDividerMaxX = switch stage {
        case .beforeOverflow: 932
        case .gap: 972
        case .exposed: 927
        case .fitted: 854
        case .joined: 809
        case .parked: 1074
        }
        return result
    }

    enum Outcome: CaseIterable { case reverted, remembered, closed, unverified }

    @Test(arguments: Outcome.allCases)
    func gapRowSettlesInOneApply(_ outcome: Outcome) async throws {
        let files = MemoryFiles()
        let store = try await BartopStore.open(visible: bar, behindNotch: shelf,
                                               applicationSupport: files.directory, files: files)
        let snapshot = await store.snapshot
        let engine = FakeEngine()
        let failure = NotchOverflow(gap: 118, keys: Set(shelf), menuBar: bar)
        let start = outcome == .remembered ? row(.gap, report: failure) : row(.beforeOverflow)
        let initial = snapshot.arrangement(in: start, capabilities: engine.capabilities)
        let plan = Arranger.plan(from: start, to: initial)
        let overflow = [ItemMove(.app("Claude"), to: .offScreen, at: 0)]
        let parkThree = ["1Password", "Codex", "Ollama"].map { ItemMove(.app($0), to: .offScreen, at: 0) }
        let join = ItemMove(.app("Docker"), to: .notchZone, at: 3)
        #expect(plan.needsNotchFit == (outcome != .remembered))
        #expect(plan.moves == (outcome == .remembered ? parkThree : overflow))
        var fits = 0
        engine.onPrepare = { moves, keys, menuBar, _ in
            fits += 1
            #expect(moves == overflow)
            #expect(keys == Set(shelf))
            #expect(menuBar == bar)
            let after = outcome == .reverted ? row(.gap, report: failure) : row(.fitted)
            engine.publish(after)
            return after
        }
        engine.onPerform = {
            engine.batchError = nil
            switch outcome {
            case .closed:
                engine.publish(row(.joined))
            case .unverified where engine.batches.isEmpty:
                engine.publish(row(.exposed))
                engine.batchError = .moveFailed(join, cause: .paused(reason: "Could not verify the Menu bar order"))
            case .unverified:
                engine.publish(row(.parked, report: engine.remembered))
            case .reverted, .remembered:
                engine.publish(row(.parked, report: failure))
            }
        }
        var applies = 0
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero) { applies += 1 }
        defer { applier.invalidate(); engine.onPerform = nil; engine.onPrepare = nil }
        for _ in 0...EngineBartopApplier.maxChurn {
            applier.apply(snapshot, catalog: start, capabilities: engine.capabilities)
            let deadline = ContinuousClock.now + .seconds(2)
            while !applier.isIdle, ContinuousClock.now < deadline { await Task.yield() }
            try #require(applier.isIdle)
        }
        switch outcome {
        case .closed:
            #expect(engine.batches == [[join]])
        case .unverified:
            let parkFour = ["1Password", "Codex", "Docker", "Ollama"].map { ItemMove(.app($0), to: .offScreen, at: 0) }
            #expect(engine.batches == [[join], parkFour])
            #expect(engine.remembered == failure)
        case .reverted, .remembered:
            #expect(engine.batches == [parkThree])
        }
        let final = await engine.currentCatalog()
        let target = snapshot.arrangement(in: final, capabilities: engine.capabilities)
        #expect(target.layout.shelf == shelf)
        #expect(target.offScreenOverflow == (outcome == .closed ? Set(shelf.dropFirst(4)) : Set(shelf)))
        #expect(Arranger.plan(from: final, to: target).isEmpty)
        #expect(fits == (outcome == .remembered ? 0 : 1))
        #expect(applies == 1)
        #expect(applier.heldReason == nil)
    }

    @Test func unrelatedPauseKeepsTheCapAndNeverFitsWhileHeld() async throws {
        let files = MemoryFiles()
        let store = try await BartopStore.open(visible: bar, behindNotch: shelf,
                                               applicationSupport: files.directory, files: files)
        let engine = FakeEngine()
        var fits = 0
        engine.onPrepare = { _, _, _, row in fits += 1; return row }
        let join = ItemMove(.app("Docker"), to: .notchZone, at: 3)
        engine.batchError = .moveFailed(join, cause: .paused(reason: "The dividers are unavailable."))
        let applier = EngineBartopApplier(engine: engine, driftDelay: .zero, retryDelay: .zero) {}
        defer { applier.invalidate() }
        for _ in 0...EngineBartopApplier.maxChurn {
            let current = row(.fitted)
            engine.publish(current)
            applier.apply(await store.snapshot, catalog: current, capabilities: engine.capabilities)
            let deadline = ContinuousClock.now + .seconds(2)
            while !applier.isIdle, ContinuousClock.now < deadline { await Task.yield() }
            try #require(applier.isIdle)
        }
        #expect(engine.remembered == nil)
        #expect(applier.heldReason != nil)
        #expect(fits == 3)
        #expect(engine.batches == Array(repeating: [join], count: 3))
    }
}

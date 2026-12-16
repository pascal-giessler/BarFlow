import AppShell
import Arranger
import BartopStore
import ItemEngine
import ItemIdentity

extension AppCoordinator {
    /// While paused BarFlow moves nothing. Items it opens in place (notch zone, visible) still
    /// open; an off-screen item would have to move first, so it waits for Resume.
    func allowShelfOpen(_ item: MenuBarItem, paused: Bool, shelf: any ShelfPresenting) -> Bool {
        guard paused, item.zone == .offScreen else { return true }
        shelf.itemMenuDidClose()
        return false
    }

    func observeOrder(in catalog: ItemCatalog, snapshot: BartopSnapshot?, capabilities: EngineCapabilities,
                      applier: any BartopApplying, editing: Bool) {
        guard catalog.hasAccessibility, !catalog.menuBarHidden else {
            coexistence.observeOrder([], cause: .barFlow)
            return
        }
        let order = catalog.items.filter { $0.isRunning && $0.zone != .offScreen }
            .sorted { $0.frame.minX < $1.frame.minX }.map(\.key)
        coexistence.observeOrder(order) { before, after in
            if editing { return .userCommandDrag }
            if applier.isApplying || applier.lastApplyEnded.map({ .now - $0 < .seconds(1) }) == true {
                return .barFlow
            }
            guard let snapshot, snapshot.fileStatus == .writable else { return .consistentWithBartop }
            let target = snapshot.arrangement(in: catalog, capabilities: capabilities)
            // Parking priority controls membership. The applier accepts any order inside the notch zone.
            let ranks = target.physicalTargets.compactMapValues { destination -> Int? in
                switch destination {
                case let .menuBar(index): index
                case .notchZone: -1
                case .offScreen: nil
                }
            }
            return inversions(after, ranks: ranks) > inversions(before, ranks: ranks) ? .unexplained : .consistentWithBartop
        }
    }
}

/// Each pair in the opposite order from the Bartop contributes one inversion.
private func inversions(_ order: [ItemKey], ranks: [ItemKey: Int]) -> Int {
    let positions = order.compactMap { ranks[$0] }
    var count = 0
    for (index, position) in positions.enumerated() {
        for other in positions.prefix(index) where other > position { count += 1 }
    }
    return count
}

import AppKit
import Arranger
import BartopStore
import ItemEngine
import ItemIdentity
import Observation
import Shelf

/// The active Bartop's editing rows, independent of the live Shelf and engine catalog.
@MainActor @Observable
final class ActiveBartopEditor {
    typealias ApplicationURL = @MainActor (String) -> URL?
    private let applicationURL: ApplicationURL
    private(set) var items: EditorItems?
    private var bartop: Bartop?
    private var store: BartopStore?

    init(applicationURL: @escaping ApplicationURL) {
        self.applicationURL = applicationURL
    }

    static func installedApplication(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func clear() {
        items = nil
        bartop = nil
        store = nil
    }

    func update(_ snapshot: BartopSnapshot, catalog: ItemCatalog, arrangement: Arrangement, store: BartopStore?) {
        let active = snapshot.activeBartop
        let saved: [Placement: [ItemKey]] = [.menuBar: active.menuBar, .shelf: active.shelf, .hidden: active.hidden]
        let catalogKeys = Set(catalog.items.map(\.key))
        let absent = Set(saved.values.joined()).subtracting(catalogKeys)
        let missingApps = Set(absent.compactMap(\.bundleID)).filter { applicationURL($0) == nil }
        let missing = absent.filter { $0.bundleID.map(missingApps.contains) == true }

        let layout = arrangement.layout
        let rows = EditorItems(menuBar: layout.menuBar.compactMap { catalog[$0] },
                               shelf: layout.shelf.compactMap { catalog[$0] },
                               hidden: catalog.items.filter { layout.hidden.contains($0.key) },
                               doesntFit: arrangement.doesntFit, notOnThisMac: missing, saved: saved)
        if rows != items { items = rows }
        if bartop != active { bartop = active }
        self.store = snapshot.fileStatus == .writable ? store : nil
    }

    var bartopID: UUID? { bartop?.id }

    var islandEditor: IslandEditor? {
        guard let items, let id = bartopID else { return nil }
        return IslandEditor(bartopID: id, items: items, move: { edit in
            self.performIslandEdit { try await self.move(edit, in: id) }
        }, remove: { key in
            self.performIslandEdit { try await self.remove(key, in: id) }
        })
    }

    private func performIslandEdit(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() }
            catch { coordinatorLog.error("Editing Bartop: \(String(describing: error))") }
        }
    }

    func remove(_ key: ItemKey, in id: UUID? = nil) async throws {
        guard id == nil || id == bartopID else { return }
        guard let store, let bartop, items?.notOnThisMac.contains(key) == true else { return }
        try await store.remove(key, in: bartop.id)
    }

    func move(_ edit: BartopEdit, in id: UUID? = nil) async throws {
        guard id == nil || id == bartopID else { return }
        guard let store, let bartop, let items, items.placement(of: edit.key) != nil else { return }
        try await store.moveEditorItem(edit, from: items, in: bartop)
    }
}

private extension BartopStore {
    func moveEditorItem(_ edit: BartopEdit, from items: EditorItems, in bartop: Bartop) throws {
        guard snapshot.activeBartop.id == bartop.id else { return }
        // A displayed row may include overflow or Linked items saved in a different place.
        let row = items[edit.placement].map(\.key).filter { $0 != edit.key }
        let saved = Set(edit.placement == .menuBar ? bartop.menuBar : bartop.shelf)
        let index = row.prefix(max(0, edit.index)).filter(saved.contains).count
        try move(edit.key, to: edit.placement, at: index, present: Set(row).intersection(saved))
    }
}

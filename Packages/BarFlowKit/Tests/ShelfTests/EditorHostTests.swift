import Foundation
import ItemEngine
import ItemIdentity
import ItemImages
import Testing
@testable import Shelf

@MainActor struct EditorHostTests {
    @Test func islandKeepsBrowseRowsLiveAndRefreshesTheEditorWhileOpen() throws {
        let running = MenuBarItem(key: .app("Mail"), appName: "Mail", title: nil, frame: .zero, zone: .notchZone)
        let missing = ItemKey.app("elsewhere.Calendar")
        let display = MenuBarGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 900),
                                      notch: 680...720, menuBarHeight: 32, fixedItemsMinX: 1350)
        let window = EditorWindow()
        let shelf = ShelfController(window: window, catalog: ItemCatalog(items: [running], geometry: display),
                                    shelfKeys: nil, imageProvider: EmptyImages(), settings: .init(),
                                    onOpen: { _ in Issue.record("Unexpected open") }, onAllowAccessibility: {})
        let rows = EditorItems(menuBar: [], shelf: [running], hidden: [], notOnThisMac: [missing],
                               saved: [.shelf: [missing, running.key]])
        var removed: ItemKey?
        shelf.updateEditor(IslandEditor(bartopID: UUID(), items: rows, move: { _ in }, remove: { removed = $0 }))
        #expect(window.view == nil)
        shelf.showEditing(on: display)
        #expect(window.view?.openingSize == CGSize(width: 476, height: 256))
        let displayed = try #require(window.view?.editor)
        #expect(displayed.items[.shelf].map(\.key) == [missing, running.key])
        displayed.remove(missing)
        #expect(removed == missing)
        let liveRows = EditorItems(menuBar: [], shelf: [running], hidden: [])
        #expect(window.view?.content == .items(liveRows))

        shelf.updateEditor(IslandEditor(bartopID: displayed.bartopID, items: liveRows, move: { _ in }, remove: { _ in }))
        #expect(window.view?.editor?.items == liveRows)
        shelf.updateEditor(nil)
        #expect(window.view?.editor == nil)
        #expect(window.view?.content == .items(liveRows))
    }
}

private struct EmptyImages: ItemImageProvider {
    func image(for item: MenuBarItem) async -> ItemImage? { nil }
}

@MainActor private final class EditorWindow: ShelfWindow {
    var view: IslandView?
    func render(_ view: IslandView, on geometry: MenuBarGeometry) { self.view = view }
    func setPinned(_ pinned: Bool) {}
    func show(dismiss: @escaping @MainActor () -> Void, escape: @escaping @MainActor () -> Void,
              spaceChanged: @escaping @MainActor () -> Void) {}
    func hide() { view = nil }
}

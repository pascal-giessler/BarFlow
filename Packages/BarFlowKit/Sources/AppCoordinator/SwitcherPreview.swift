import BartopStore
import CoreGraphics
import ItemEngine
import ItemIdentity
import ItemImages

typealias SwitcherImageProvider = ItemImageProvider
typealias SwitcherItemImage = ItemImage

struct SwitcherPreview: Equatable, Sendable {
    let items: [ItemKey: MenuBarItem]
    // Hiding the Menu bar can change captures to app icons even for unchanged items.
    private let menuBarHidden: Bool

    init(bartops: [Bartop], catalog: ItemCatalog) {
        // Match Bartop.previewKeys in SwitcherViews. Longer rows reserve room for the count.
        let keys = Set(bartops.flatMap { $0.shelf.prefix($0.shelf.count > 6 ? 4 : 6) })
        items = catalog.items.reduce(into: [:]) { result, item in
            if item.isRunning, keys.contains(item.key) { result[item.key] = item }
        }
        menuBarHidden = catalog.menuBarHidden
    }

    func load(from provider: any ItemImageProvider, previous: SwitcherPreview?,
              cached: [ItemKey: CGImage]) async -> [ItemKey: CGImage] {
        await withTaskGroup(of: (ItemKey, CGImage?).self) { group in
            var pictures: [ItemKey: CGImage] = [:]
            for item in items.values {
                if previous?.menuBarHidden == menuBarHidden, previous?.items[item.key] == item,
                   let picture = cached[item.key] {
                    pictures[item.key] = picture
                    continue
                }
                group.addTask {
                    guard !Task.isCancelled else { return (item.key, nil) }
                    return (item.key, await provider.image(for: item)?.image)
                }
            }
            for await (key, picture) in group { pictures[key] = picture }
            return pictures
        }
    }
}

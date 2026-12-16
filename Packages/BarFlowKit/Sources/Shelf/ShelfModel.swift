import Foundation
import ItemEngine
import ItemIdentity
import ItemImages
import Observation

public struct ShelfSettings: Equatable, Sendable {
    public var openingAnimation: IslandMotion
    public var isPinned: Bool
    public var staysVisibleWhileMenuOpen: Bool

    public init(isPinned: Bool = false, staysVisibleWhileMenuOpen: Bool = false,
                openingAnimation: IslandMotion = .liquid) {
        self.openingAnimation = openingAnimation
        self.isPinned = isPinned
        self.staysVisibleWhileMenuOpen = staysVisibleWhileMenuOpen
    }
}

/// Editing uses saved positions, including apps absent from this Mac. Browse actions use live rows.
@MainActor
package struct IslandEditor {
    package let bartopID: UUID
    package let items: EditorItems
    package let move: (BartopEdit) -> Void
    package let remove: (ItemKey) -> Void

    package init(bartopID: UUID, items: EditorItems, move: @escaping (BartopEdit) -> Void,
                 remove: @escaping (ItemKey) -> Void) {
        self.bartopID = bartopID
        self.items = items
        self.move = move
        self.remove = remove
    }
}

struct BartopKeys {
    let menuBar: [ItemKey]
    let shelf: [ItemKey]
    let hidden: Set<ItemKey>
    let doesntFit: Set<ItemKey>

    func project(_ items: [MenuBarItem]) -> EditorItems {
        let catalog = Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let assigned = Set(menuBar + shelf).union(hidden)
        let newcomers = items.filter { !assigned.contains($0.key) }
        return EditorItems(menuBar: menuBar.compactMap { catalog[$0] },
                           shelf: shelf.compactMap { catalog[$0] } + newcomers,
                           hidden: items.filter { hidden.contains($0.key) }, doesntFit: doesntFit)
    }
}

enum ShelfContent: Equatable {
    case peek(MenuBarItem)
    case items(EditorItems)
    case accessibility(count: Int, viewOnly: Bool)

    init(catalog: ItemCatalog, shelfKeys: Set<ItemKey>?, bartop: BartopKeys? = nil, viewOnly: Bool) {
        guard catalog.hasAccessibility else {
            self = .accessibility(count: max(0, catalog.unnamedNotchZoneCount), viewOnly: viewOnly)
            return
        }
        let items = catalog.items.filter(\.isRunning)
        if let bartop {
            self = .items(bartop.project(items))
            return
        }
        let shelf = items.filter { !$0.isLocked && (shelfKeys?.contains($0.key) ?? ($0.zone != .visible)) }
        let keys = Set(shelf.map(\.key))
        let rest = items.filter { !keys.contains($0.key) }
        self = .items(EditorItems(menuBar: rest.filter { $0.isLocked || $0.zone == .visible }, shelf: shelf,
                                  hidden: rest.filter { !$0.isLocked && $0.zone != .visible }))
    }
}

/// While hidden, accepting a snapshot stores the inputs for the next opening. Projection and image
/// requests are scoped to a presentation. The app can feed its existing catalog subscription here.
@MainActor @Observable
final class ShelfModel {
    let imageProvider: any ItemImageProvider
    @ObservationIgnored private(set) var catalog: ItemCatalog
    @ObservationIgnored private var shelfKeys: Set<ItemKey>?
    @ObservationIgnored private(set) var images: ShelfImageSession?
    @ObservationIgnored private var bartop: BartopKeys?
    var editor: IslandEditor?
    private(set) var interaction = IslandInteraction()
    private(set) var content: ShelfContent?
    private(set) var viewOnly = false

    init(catalog: ItemCatalog, shelfKeys: Set<ItemKey>?, imageProvider: any ItemImageProvider) {
        self.catalog = catalog
        self.shelfKeys = shelfKeys
        self.imageProvider = imageProvider
    }

    func update(_ catalog: ItemCatalog, shelfKeys: Set<ItemKey>?, bartop: BartopKeys? = nil,
                newItems: Set<ItemKey> = []) {
        self.bartop = bartop
        interaction.receive(newItems: newItems)
        self.catalog = catalog
        self.shelfKeys = shelfKeys
        if catalog.hasAccessibility { viewOnly = false }
        if case .peek(let previous) = content, let current = catalog[previous.key] {
            presentPeek(current)
        } else if content != nil {
            present()
        }
    }

    func presentPeek(_ item: MenuBarItem) {
        if images == nil { images = ShelfImageSession(provider: imageProvider) }
        content = .peek(item)
    }

    func present() {
        if images == nil { images = ShelfImageSession(provider: imageProvider) }
        let next = ShelfContent(catalog: catalog, shelfKeys: shelfKeys, bartop: bartop, viewOnly: viewOnly)
        if case .accessibility = next { interaction.reset() }
        if content != next { content = next }
    }

    func deferAccessibility() {
        guard case .accessibility = content else { return }
        viewOnly = true
        present()
    }

    func dismiss() {
        images?.cancel()
        images = nil
        content = nil
        interaction = interaction.nextPresentation()
    }
}

/// SwiftUI cancels a cell's task when the cell disappears. Hiding the panel also cancels
/// the whole presentation synchronously, even if AppKit defers updating the hidden view.
@MainActor
final class ShelfImageSession: ItemImageProvider {
    private let provider: any ItemImageProvider
    private var requests: [UUID: Task<ItemImage?, Never>] = [:]
    private var ended = false

    init(provider: any ItemImageProvider) { self.provider = provider }

    func image(for item: MenuBarItem) async -> ItemImage? {
        guard !ended, !Task.isCancelled else { return nil }
        let id = UUID()
        let request = Task(priority: .utility) { [provider] () -> ItemImage? in
            guard !Task.isCancelled else { return nil }
            return await provider.image(for: item)
        }
        requests[id] = request
        defer { requests[id] = nil }
        let image = await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
        return ended || Task.isCancelled ? nil : image
    }

    func cancel() {
        ended = true
        for request in requests.values { request.cancel() }
        requests.removeAll()
    }
}

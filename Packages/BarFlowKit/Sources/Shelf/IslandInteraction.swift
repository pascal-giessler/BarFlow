import Foundation
import ItemEngine
import ItemIdentity
import Observation

enum ShelfSearch {
    /// Exact matches precede prefixes, then substrings. Equal scores retain the supplied order.
    static func matches(_ query: String, in items: [MenuBarItem]) -> [MenuBarItem] {
        func folded(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        let needle = folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !needle.isEmpty else { return items.filter(\.isRunning) }
        var buckets = Array(repeating: [MenuBarItem](), count: 3)
        for item in items where item.isRunning {
            let fields = [item.appName, item.title].compactMap { $0 }.map(folded)
            if fields.contains(needle) { buckets[0].append(item) }
            else if fields.contains(where: { $0.hasPrefix(needle) }) { buckets[1].append(item) }
            else if fields.contains(where: { $0.contains(needle) }) { buckets[2].append(item) }
        }
        return buckets.flatMap { $0 }
    }
}

@MainActor @Observable
final class IslandInteraction {
    var query = "" {
        didSet { if query != oldValue { selection = nil } }
    }
    // Empty search takes focus automatically. A query or keyboard navigation is intentional.
    var isSearching: Bool { !query.isEmpty || selection != nil }
    var selection: ItemKey?
    private(set) var isEditing = false
    private(set) var highlights: Set<ItemKey> = []
    private var acknowledged: Set<ItemKey> = []
    private var newItems: Set<ItemKey> = []

    func receive(newItems: Set<ItemKey>) {
        self.newItems = newItems
        acknowledged.formIntersection(newItems)
        let fresh = newItems.subtracting(acknowledged)
        if isEditing { highlights.formUnion(fresh) }
        else { highlights = fresh }
    }

    func beginEditing() {
        query = ""
        selection = nil
        isEditing = true
    }

    func endEditing() {
        guard isEditing else { return }
        acknowledged.formUnion(highlights.intersection(newItems))
        highlights = []
        selection = nil
        isEditing = false
    }

    /// Returns true if Escape was consumed inside the Island.
    func escape() -> Bool {
        if isEditing {
            endEditing()
            return true
        }
        if !query.isEmpty {
            query = ""
            return true
        }
        return false
    }

    /// Keep the retiring view's search and rows intact during its exit.
    func nextPresentation() -> IslandInteraction {
        let next = IslandInteraction()
        next.acknowledged = acknowledged
        next.newItems = newItems
        next.highlights = highlights
        next.isEditing = isEditing
        next.reset()
        return next
    }

    func reset() {
        endEditing()
        selection = nil
        query = ""
    }
}

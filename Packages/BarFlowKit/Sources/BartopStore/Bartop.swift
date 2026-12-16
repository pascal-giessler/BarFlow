import Foundation
import ItemIdentity

/// A named arrangement placing every **Menu bar item** in the Menu bar, on the Shelf or Hidden, in order (GLOSSARY).
///
/// Order is part of a Bartop: `menuBar` and `shelf` are left to right. Hidden has no order;
/// it's stored sorted only so the settings file stays stable.
/// Entries for apps that aren't running, or aren't on this Mac, are kept.
public struct Bartop: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// SF Symbol name shown on the Bartop's card and chip.
    public var icon: String
    public var menuBar: [ItemKey]
    public var shelf: [ItemKey]
    public var hidden: [ItemKey]

    public var watchedItems: Set<ItemKey>

    public init(id: UUID = UUID(), name: String, icon: String = "menubar.rectangle",
                menuBar: [ItemKey] = [], shelf: [ItemKey] = [], hidden: [ItemKey] = [],
                watchedItems: Set<ItemKey> = []) {
        self.watchedItems = watchedItems
        self.id = id
        self.name = name
        self.icon = icon
        var seen = Set<ItemKey>()
        self.menuBar = (menuBar + (shelf + hidden).filter(\.isLocked)).filter { seen.insert($0).inserted }
        self.shelf = shelf.filter { seen.insert($0).inserted }
        self.hidden = hidden.filter { seen.insert($0).inserted }.sorted { $0.description < $1.description }
    }

    /// Call when Accessibility is granted, with the two parts of the Menu bar in display order.
    public static func main(visible: [ItemKey], behindNotch: [ItemKey], id: UUID) -> Bartop {
        Bartop(id: id, name: "Main", menuBar: visible, shelf: behindNotch)
    }

    private enum CodingKeys: String, CodingKey { case id, name, icon, menuBar, shelf, hidden, watchedItems }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), name: c.decode(String.self, forKey: .name),
                      icon: c.decode(String.self, forKey: .icon), menuBar: c.decode([ItemKey].self, forKey: .menuBar),
                      shelf: c.decode([ItemKey].self, forKey: .shelf), hidden: c.decode([ItemKey].self, forKey: .hidden),
                      watchedItems: c.decodeIfPresent(Set<ItemKey>.self, forKey: .watchedItems) ?? [])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(icon, forKey: .icon)
        try c.encode(menuBar, forKey: .menuBar)
        try c.encode(shelf, forKey: .shelf)
        try c.encode(hidden, forKey: .hidden)
        try c.encode(watchedItems.sorted { $0.description < $1.description }, forKey: .watchedItems)
    }

    func contains(_ key: ItemKey) -> Bool { menuBar.contains(key) || shelf.contains(key) || hidden.contains(key) }

    mutating func discover(_ keys: [ItemKey]) {
        var known = Set(menuBar + shelf + hidden)
        for key in keys where known.insert(key).inserted {
            if key.isLocked { menuBar.append(key) } else { shelf.append(key) }
        }
    }

    mutating func move(_ key: ItemKey, to place: Placement, at index: Int?, present: Set<ItemKey>?) {
        func insertionIndex(in items: [ItemKey]) -> Int {
            guard let index else { return items.count }
            let position = max(0, index)
            guard let present else { return min(position, items.count) }
            let visible = items.indices.filter { present.contains(items[$0]) }
            return position < visible.count ? visible[position] : items.count
        }
        menuBar.removeAll { $0 == key }
        shelf.removeAll { $0 == key }
        hidden.removeAll { $0 == key }
        switch place {
        case .menuBar: menuBar.insert(key, at: insertionIndex(in: menuBar))
        case .shelf: shelf.insert(key, at: insertionIndex(in: shelf))
        case .hidden:
            hidden.append(key)
            hidden.sort { $0.description < $1.description }
        }
    }

    /// Where this Bartop puts an item, or nil if it doesn't know the item yet
    /// (new items go to the end of the Shelf).
    public func placement(of key: ItemKey) -> (Placement, index: Int)? {
        if let i = menuBar.firstIndex(of: key) { return (.menuBar, i) }
        if let i = shelf.firstIndex(of: key) { return (.shelf, i) }
        if hidden.contains(key) { return (.hidden, 0) }
        return nil
    }
}

import ItemIdentity

/// One user edit in the Bartop editor: put an item in the Menu bar, on the Shelf or Hidden.
/// Logical, unlike the engine's physical `ItemMove`; the caller updates the active Bartop and
/// the Arranger turns the result into moves.
public struct BartopEdit: Sendable, Hashable, CustomStringConvertible {
    public let key: ItemKey
    public let placement: Placement
    /// Position within the Menu bar or the Shelf after removing the moving item. Ignored for Hidden.
    public let index: Int

    public init(_ key: ItemKey, to placement: Placement, at index: Int) {
        self.key = key
        self.placement = placement
        self.index = index
    }

    public var description: String { "\(key) → \(placement.rawValue)[\(index)]" }
}

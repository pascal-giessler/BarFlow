import CoreGraphics
import ItemIdentity

/// The seam between BarFlow and the operating system's Menu bar (ADR 0001).
///
/// Everything that controls other apps' Menu bar items lives behind this protocol. Nothing outside an
/// engine target touches a private API or anything specific to a macOS version.
public protocol ItemEngine: Sendable {
    /// What this engine can do. Callers check this, never the OS version.
    var capabilities: EngineCapabilities { get }

    /// The last snapshot. Cheap; never reads the system.
    func currentCatalog() async -> ItemCatalog

    /// Samples the settled Menu bar after a user drop, even when its positions are unchanged.
    func refreshNow() async -> ItemCatalog

    /// Every new snapshot, starting with the current one.
    func catalogUpdates() -> AsyncStream<ItemCatalog>

    /// Applies a batch of moves (from the Arranger). Queued while the Menu bar is hidden.
    func perform(_ moves: [ItemMove]) async throws(ItemEngineError)

    /// Opens an item's menu. Returns once the menu window has appeared — not when the underlying
    /// call returns, which only happens after the menu closes (build-start check 2).
    func open(_ key: ItemKey) async throws(ItemEngineError) -> OpenResult
}

public extension ItemEngine {
    /// Engines without on-demand sampling supply their latest dated snapshot.
    func refreshNow() async -> ItemCatalog { await currentCatalog() }
}

/// What an engine can do on this system.
public struct EngineCapabilities: Sendable, Equatable {
    public enum Granularity: Sendable, Equatable {
        /// Each item has its own place (macOS 26).
        case perItem
        /// An app's items go on and off the bar together, shown as **Linked items** (macOS 27).
        case perApp
    }

    public let granularity: Granularity
    /// Items in the notch zone open where they are, with no move (macOS 26: yes).
    public let opensInPlace: Bool
    /// The engine can reorder items in the Menu bar.
    public let canReorder: Bool
    /// Menu bar width the engine keeps for itself right of the notch (macOS 26: the near divider
    /// at minimum length and BarFlow’s icon). The fit leaves it free.
    public let menuBarReserve: CGFloat

    public init(granularity: Granularity, opensInPlace: Bool, canReorder: Bool, menuBarReserve: CGFloat = 0) {
        self.granularity = granularity
        self.opensInPlace = opensInPlace
        self.canReorder = canReorder
        self.menuBarReserve = menuBarReserve
    }
}

/// Physical destinations for engine moves. Bartops keep their logical Placement separately.
public enum ParkingRegion: String, Sendable, Hashable {
    case menuBar, notchZone, offScreen
}

public struct ItemMove: Sendable, Hashable, CustomStringConvertible {
    public let key: ItemKey
    public let region: ParkingRegion
    /// Left-to-right insertion index after removing the item. Ignored for unordered off-screen parking.
    public let index: Int
    /// The settled items the move goes between. Unlike the index, they stay right when the engine
    /// first realigns its dividers and items change region (live run 20); the engine prefers them.
    public let left: ItemKey?
    public let right: ItemKey?

    public init(_ key: ItemKey, to region: ParkingRegion, at index: Int, left: ItemKey? = nil, right: ItemKey? = nil) {
        self.key = key
        self.region = region
        self.index = index
        self.left = left
        self.right = right
    }

    /// Neighbours are hints for reaching the slot, not part of which slot it is.
    public static func == (lhs: ItemMove, rhs: ItemMove) -> Bool {
        lhs.key == rhs.key && lhs.region == rhs.region && lhs.index == rhs.index
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(region)
        hasher.combine(index)
    }

    public var description: String { "\(key) → \(region.rawValue)[\(index)]" }
}

public struct OpenResult: Sendable, Equatable {
    /// How the menu was reached.
    public enum Path: Sendable, Equatable {
        case inPlace
        case movedFirst
    }

    public let path: Path
    /// From the call to the menu window appearing.
    public let duration: Duration

    public init(path: Path, duration: Duration) {
        self.path = path
        self.duration = duration
    }
}

public enum ItemEngineError: Error, Sendable, Equatable {
    /// Accessibility isn't granted; ask just in time.
    case needsAccessibility
    case itemNotFound(ItemKey)
    /// No menu appeared in time.
    case timedOut
    /// The operation paused, for example after an unverified move or a conflict with another Menu bar manager.
    case paused(reason: String)
    /// This engine can't do that (yet).
    case unsupported(String)
    /// A specific move in a batch failed. Earlier moves may have completed. Failures
    /// preparing the batch or fitting its dividers apply to the batch as a whole.
    indirect case moveFailed(ItemMove, cause: ItemEngineError)
}

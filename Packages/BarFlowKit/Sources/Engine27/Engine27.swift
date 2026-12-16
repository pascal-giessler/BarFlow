import ItemEngine
import ItemIdentity

/// The macOS 27 engine: interface and known constraints only. Choosing its mechanism is a
/// separate effort once a Mac runs macOS 27, starting with an on-device spike.
///
/// Known constraints:
/// - No public API controls single items. Every known mechanism (Apple's per-app "Allow in the Menu Bar"
///   switches, the position file, the built-in "»" overflow) hides **whole apps**, so an app's items are
///   **Linked items** and change place together (`granularity: .perApp`). Order and Shelf vs Hidden stay per item.
/// - The Shelf can still list and open items; their menus open in the Menu bar.
/// - Ruled out on licensing: the private `MenuBarClientCore` assertion (PlatformRuntimeKit).
/// - Spacing is hidden in Settings until measured on 27.
public struct Engine27: ItemEngine {
    public init() {}

    public var capabilities: EngineCapabilities {
        EngineCapabilities(granularity: .perApp, opensInPlace: false, canReorder: false)
    }

    public func currentCatalog() async -> ItemCatalog { .empty }

    public func catalogUpdates() -> AsyncStream<ItemCatalog> {
        AsyncStream { $0.yield(.empty); $0.finish() }
    }

    public func perform(_ moves: [ItemMove]) async throws(ItemEngineError) {
        let cause = ItemEngineError.unsupported("The macOS 27 engine's mechanism isn't chosen yet")
        if let first = moves.first { throw .moveFailed(first, cause: cause) }
        throw cause
    }

    public func open(_ key: ItemKey) async throws(ItemEngineError) -> OpenResult {
        throw .unsupported("The macOS 27 engine's mechanism isn't chosen yet")
    }
}

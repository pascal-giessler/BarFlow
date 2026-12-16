import AppKit
import ItemEngine
import ItemIdentity

/// A picture of a Menu bar item for the Shelf.
public struct ItemImage: Sendable {
    public enum Source: Sendable, Equatable {
        /// The owning app's icon. Always available, needs no permission.
        case appIcon
        /// A ScreenCaptureKit capture of the item itself. Needs Screen Recording; works in the notch zone,
        /// not off-screen or while the Menu bar is auto-hidden (build-start check 4).
        case capture
        /// An SF Symbol standing in for one of Apple's own items, which have no meaningful app icon.
        case symbol
    }

    public let image: CGImage
    public let source: Source

    public init(image: CGImage, source: Source) {
        self.image = image
        self.source = source
    }
}

public protocol ItemImageProvider: Sendable {
    func image(for item: MenuBarItem) async -> ItemImage?
}

/// App icons, the permission-free fallback.
public struct AppIconProvider: ItemImageProvider {
    public init() {}

    public func image(for item: MenuBarItem) async -> ItemImage? {
        await MainActor.run {
            if let name = SystemSymbol.name(for: item) { return Self.symbol(name) }
            let workspace = NSWorkspace.shared
            let icon = item.key.bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }
                .map { workspace.icon(forFile: $0.path) } ?? workspace.icon(for: .application)
            var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
            guard let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let thumbnail = ItemPixels.thumbnail(cg) else { return nil }
            return ItemImage(image: thumbnail, source: .appIcon)
        }
    }

    /// White glyph, like a Menu bar item on a dark bar, so it reads on the Shelf's dark tile.
    @MainActor private static func symbol(_ name: String) -> ItemImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: SystemSymbol.unknown, accessibilityDescription: nil),
              let tinted = symbol.withSymbolConfiguration(configuration) else { return nil }
        var rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        guard let cg = tinted.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let thumbnail = ItemPixels.thumbnail(cg) else { return nil }
        return ItemImage(image: thumbnail, source: .symbol)
    }
}

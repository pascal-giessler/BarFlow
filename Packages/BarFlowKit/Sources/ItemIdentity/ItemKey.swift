/// A stable key for one **Menu bar item**, used to save Bartops and to find the item again
/// after its app relaunches, updates or runs on another Mac.
///
/// - Apple's own items are keyed by their Accessibility identifier (`com.apple.menuextra.clock`).
/// - Every other item is keyed by its app's bundle ID plus its index among that app's items
///   (the only identity available without Screen Recording, measured on a live Mac).
///
/// Encoded as a readable string in the settings file: `system:com.apple.menuextra.clock`, `app:com.docker.docker#0`.
public struct ItemKey: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: Hashable, Sendable {
        case system(identifier: String)
        case app(bundleID: String, index: Int)
    }

    public let kind: Kind

    public init(_ kind: Kind) { self.kind = kind }
    public static func system(_ identifier: String) -> ItemKey { ItemKey(.system(identifier: identifier)) }
    public static func app(_ bundleID: String, index: Int = 0) -> ItemKey { ItemKey(.app(bundleID: bundleID, index: index)) }

    /// The app this item belongs to, when it is a third-party item. Items of one app can be **Linked items**.
    public var bundleID: String? {
        if case .app(let id, _) = kind { return id }
        return nil
    }

    /// Clock and Control Centre stay in the Menu bar in every Bartop.
    public var isLocked: Bool {
        if case .system(let id) = kind { return ItemKey.lockedIdentifiers.contains(id) }
        return false
    }

    /// macOS refuses to move these. The camera and microphone indicator appears during calls
    /// and rejected every drag, which stopped the arranging (log 2026-12-17 19:06).
    public static let lockedIdentifiers: Set<String> = [
        "com.apple.menuextra.clock", "com.apple.menuextra.controlcenter", "com.apple.menuextra.audiovideo",
    ]

    public var description: String {
        switch kind {
        case .system(let id): "system:\(id)"
        case .app(let id, let index): "app:\(id)#\(index)"
        }
    }

    /// Parses the string form written by `description`.
    public init?(string: String) {
        if string.hasPrefix("system:") {
            let id = String(string.dropFirst("system:".count))
            guard !id.isEmpty else { return nil }
            self.init(.system(identifier: id))
        } else if string.hasPrefix("app:") {
            let rest = string.dropFirst("app:".count)
            guard let hash = rest.lastIndex(of: "#"), let index = Int(rest[rest.index(after: hash)...]), index >= 0 else { return nil }
            let id = String(rest[..<hash])
            guard !id.isEmpty else { return nil }
            self.init(.app(bundleID: id, index: index))
        } else {
            return nil
        }
    }
}

extension ItemKey: Codable {
    public init(from decoder: any Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let key = ItemKey(string: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an item key: \(s)"))
        }
        self = key
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

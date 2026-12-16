import ItemEngine
import ItemIdentity

/// SF Symbols for Apple's own Menu bar items. They have no app of their own (Control Centre,
/// Clock, Wi-Fi…) or are hosted by a helper whose icon is a blank page (SystemUIServer,
/// Control Centre), so the app-icon fallback showed generic pages on the build Mac.
enum SystemSymbol {
    static let unknown = "menubar.rectangle"

    /// Helpers that host Apple's items; their own app icons say nothing about the item.
    static let hosts: Set<String> = ["com.apple.systemuiserver", "com.apple.controlcenter",
                                     "com.apple.TextInputMenuAgent"]

    /// Nil for items whose owning app has a meaningful icon.
    static func name(for item: MenuBarItem) -> String? {
        let identifier: String?
        switch item.key.kind {
        case .system(let id): identifier = id
        case .app(let bundleID, _):
            guard hosts.contains(bundleID) else { return nil }
            identifier = nil
        }
        if let identifier, let name = byIdentifier[identifier.replacingOccurrences(of: "com.apple.menuextra.", with: "")] {
            return name
        }
        let title = (item.title ?? "").lowercased()
        return byTitle.first { title.contains($0.0) }?.1 ?? unknown
    }

    private static let byIdentifier: [String: String] = [
        "clock": "clock", "controlcenter": "switch.2", "battery": "battery.75percent", "wifi": "wifi",
        "bluetooth": "dot.radiowaves.left.and.right", "focusmode": "moon.fill", "siri": "waveform.circle",
        "display": "sun.max", "sound": "speaker.wave.2.fill", "volume": "speaker.wave.2.fill",
        "nowplaying": "play.circle", "screenmirroring": "rectangle.on.rectangle", "airplay": "airplayvideo",
        "textinput": "keyboard", "timemachine": "clock.arrow.circlepath", "vpn": "network.badge.shield.half.filled",
        "user": "person.crop.circle", "accessibility": "accessibility", "spotlight": "magnifyingglass",
        "keyboardbrightness": "light.max", "stagemanager": "squares.leading.rectangle", "hearing": "ear",
        "weather": "cloud.sun", "airdrop": "dot.radiowaves.up.forward", "scripteditor": "applescript",
    ]

    /// Accessibility titles, lowercased, for hosted items without an identifier. First match wins.
    private static let byTitle: [(String, String)] = [
        ("vpn", "network.badge.shield.half.filled"), ("siri", "waveform.circle"), ("wi‑fi", "wifi"), ("wi-fi", "wifi"),
        ("battery", "battery.75percent"), ("focus", "moon.fill"), ("bluetooth", "dot.radiowaves.left.and.right"),
        ("clock", "clock"), ("sound", "speaker.wave.2.fill"), ("volume", "speaker.wave.2.fill"),
        ("display", "sun.max"), ("input", "keyboard"), ("keyboard", "keyboard"), ("time machine", "clock.arrow.circlepath"),
        ("spotlight", "magnifyingglass"), ("search", "magnifyingglass"), ("control cent", "switch.2"),
        ("now playing", "play.circle"), ("mirroring", "rectangle.on.rectangle"), ("user", "person.crop.circle"),
    ]
}

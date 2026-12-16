import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing
@testable import ItemImages

private func item(_ key: ItemKey, title: String? = nil) -> MenuBarItem {
    MenuBarItem(key: key, appName: "Example", title: title, frame: .zero, zone: .visible)
}

@Suite struct SystemSymbolTests {
    /// Apple's own items have no app to take an icon from; on the build Mac they showed a
    /// generic page in the editor. They get the symbol of what they are.
    @Test func appleItemsGetTheSymbolOfWhatTheyAre() {
        #expect(SystemSymbol.name(for: item(.system("com.apple.menuextra.wifi"))) == "wifi")
        #expect(SystemSymbol.name(for: item(.system("com.apple.menuextra.clock"))) == "clock")
        #expect(SystemSymbol.name(for: item(.app("com.apple.systemuiserver", index: 1), title: "VPN")) != nil)
        #expect(SystemSymbol.name(for: item(.app("com.apple.controlcenter", index: 17), title: "Focus")) == "moon.fill")
    }

    @Test func unknownAppleItemsStillGetASymbolAndThirdPartyAppsKeepTheirIcon() {
        #expect(SystemSymbol.name(for: item(.system("com.apple.menuextra.somethingnew"))) == SystemSymbol.unknown)
        #expect(SystemSymbol.name(for: item(.app("com.apple.systemuiserver", index: 2))) == SystemSymbol.unknown)
        #expect(SystemSymbol.name(for: item(.app("com.docker.docker"), title: "VPN")) == nil)
    }

    @Test func providerDrawsTheSymbolAsAWhiteGlyph() async throws {
        let image = try #require(await AppIconProvider().image(for: item(.system("com.apple.menuextra.battery"))))
        #expect(image.source == .symbol)
        #expect(image.image.width > 0)
    }
}

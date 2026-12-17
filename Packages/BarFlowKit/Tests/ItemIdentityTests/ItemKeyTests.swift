import Foundation
import Testing
@testable import ItemIdentity

@Suite struct ItemKeyTests {
    @Test(arguments: ["system:com.apple.menuextra.clock", "app:com.docker.docker#0", "app:com.example.multi#3"])
    func stringFormRoundTrips(_ s: String) throws {
        let key = try #require(ItemKey(string: s))
        #expect(key.description == s)
    }

    @Test(arguments: ["", "system:", "app:", "app:#0", "app:com.x", "app:com.x#-1", "app:com.x#a", "other:com.x"])
    func rejectsMalformedStrings(_ s: String) {
        #expect(ItemKey(string: s) == nil)
    }

    @Test func bundleIDWithHashKeepsLastIndex() {
        #expect(ItemKey(string: "app:weird#id#2") == .app("weird#id", index: 2))
    }

    @Test func codableUsesTheStringForm() throws {
        let keys: [ItemKey] = [.system("com.apple.menuextra.wifi"), .app("com.1password.1password")]
        let json = try JSONEncoder().encode(keys)
        #expect(String(decoding: json, as: UTF8.self) == #"["system:com.apple.menuextra.wifi","app:com.1password.1password#0"]"#)
        #expect(try JSONDecoder().decode([ItemKey].self, from: json) == keys)
    }

    @Test func onlyFixedSystemItemsAreLocked() {
        #expect(ItemKey.system("com.apple.menuextra.clock").isLocked)
        #expect(ItemKey.system("com.apple.menuextra.controlcenter").isLocked)
        // The camera and microphone indicator refuses every drag (log 2026-12-17 19:06).
        #expect(ItemKey.system("com.apple.menuextra.audiovideo").isLocked)
        #expect(!ItemKey.system("com.apple.menuextra.wifi").isLocked)
        #expect(!ItemKey.app("com.apple.menuextra.clock").isLocked)
    }

    /// Two running processes of one app (seen in the build-start inventory: two "Disk Growth" processes)
    /// both produce `app:<bundle>#0`. ItemIdentity must tell their items apart; not solved yet.
    @Test func twoProcessesOfOneAppGetDistinctKeys() {
        withKnownIssue("bundle ID + index collides across processes of one app") {
            let first = ItemKey.app("local.DiskGrowth", index: 0)
            let second = ItemKey.app("local.DiskGrowth", index: 0) // what the second process yields today
            #expect(first != second)
        }
    }
}

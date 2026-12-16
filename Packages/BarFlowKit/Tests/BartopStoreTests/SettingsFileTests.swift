import Foundation
import Testing
@testable import BartopStore
import ItemIdentity

@Suite struct SettingsFileTests {
    let main = Bartop(name: "Main",
                      menuBar: [.app("com.1password.1password"), .system("com.apple.menuextra.clock")],
                      shelf: [.app("com.docker.docker")],
                      hidden: [.app("net.domzilla.caffeine"), .app("com.crowdcafe.windowmagnet")])

    @Test func roundTrips() throws {
        var watched = main
        watched.watchedItems = [.app("com.docker.docker")]
        let file = SettingsFile(bartops: [watched])
        #expect(try SettingsFile.decode(file.encoded()) == file)
    }

    @Test func hiddenIsStoredSortedBecauseItHasNoOrder() {
        #expect(main.hidden.map(\.description) == ["app:com.crowdcafe.windowmagnet#0", "app:net.domzilla.caffeine#0"])
    }

    @Test func aNewerFileIsRefused() throws {
        let newer = SettingsFile(schemaVersion: SettingsFile.currentSchemaVersion + 1, bartops: [main])
        #expect(throws: SettingsFile.LoadError.newerSchema(SettingsFile.currentSchemaVersion + 1)) {
            try SettingsFile.decode(newer.encoded())
        }
    }

    @Test func atLeastOneBartopMustExist() throws {
        #expect(throws: SettingsFile.LoadError.noBartops) {
            try SettingsFile.decode(SettingsFile(bartops: []).encoded())
        }
    }

    @Test func placementLooksUpAllThreePlaces() {
        #expect(main.placement(of: .app("com.docker.docker"))?.0 == .shelf)
        #expect(main.placement(of: .system("com.apple.menuextra.clock"))?.index == 1)
        #expect(main.placement(of: .app("net.domzilla.caffeine"))?.0 == .hidden)
        #expect(main.placement(of: .app("com.unknown")) == nil)
    }

    @Test func spacingPresetsAreTheValuesPickedOnDevice() {
        #expect(SpacingPreset.allCases.map(\.spacing) == [16, 12, 4])
    }
}

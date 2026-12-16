import Foundation
import ItemIdentity
import Testing
@testable import BartopStore

/// Every store, including stores reopened to simulate a second Mac, gets an explicit local directory.
struct StoreDirectory {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    var support: URL { root.appending(path: "Mac") }
    var settings: URL { support.appending(path: "Settings.json") }
    var mac: URL { support.appending(path: "MacState.json") }

    func open(visible: [ItemKey] = [], behindNotch: [ItemKey] = [],
              files: any BartopFiles = LocalBartopFiles()) async throws -> BartopStore {
        try await BartopStore.open(visible: visible, behindNotch: behindNotch,
                                   applicationSupport: support, files: files)
    }

    func remove() throws { try FileManager.default.removeItem(at: root) }
}

@Suite struct BartopStoreTests {
    let a = ItemKey.app("a"), b = ItemKey.app("b"), c = ItemKey.app("c")
    let clock = ItemKey.system("com.apple.menuextra.clock")
    let centre = ItemKey.system("com.apple.menuextra.controlcenter")

    @Test func firstBartopUsesMenuBarOrderAndKeepsLockedItemsVisible() {
        let id = UUID()
        let main = Bartop.main(visible: [b, clock, a], behindNotch: [c, a, centre, c], id: id)
        #expect(main.id == id)
        #expect(main.name == "Main")
        #expect(main.menuBar == [b, clock, a, centre])
        #expect(main.shelf == [c])
        #expect(main.hidden.isEmpty)
    }

    /// Removing an item ("not on this Mac") is per Bartop. Moving it to another Bartop's Shelf or
    /// Hidden items must not put it back where it was removed; only a key no Bartop knows is new
    /// everywhere. (The Menu bar row is shared, so an item put on it is on every Bartop's.)
    @Test func movingAnItemDoesNotResurrectItWhereItWasRemoved() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [a], behindNotch: [b])
        let main = await store.snapshot.activeBartop.id
        let work = try await store.create(name: "Work")
        try await store.activate(work)
        try await store.remove(b)
        try await store.activate(main)
        try await store.move(b, to: .hidden)
        let bartops = await store.snapshot.settings.bartops
        let workAfter = try #require(bartops.first { $0.id == work })
        #expect(!(workAfter.menuBar + workAfter.shelf + workAfter.hidden).contains(b))

        try await store.move(c, to: .hidden)
        let workWithNew = try #require(await store.snapshot.settings.bartops.first { $0.id == work })
        #expect(workWithNew.shelf.contains(c))
    }

    @Test func createEditReorderActivateAndDelete() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [a], behindNotch: [b])
        let first = await store.snapshot.activeBartop
        let second = try await store.create(name: "Work")
        try await store.renameActive(to: "Writing")
        try await store.setActiveIcon("pencil")
        try await store.move(b, to: .menuBar, at: 0)
        let edited = await store.snapshot
        // The Menu bar row is shared: the edit reaches the first Bartop too.
        #expect(edited.settings.bartops[0].menuBar == [b, a])
        #expect(edited.settings.bartops[0].shelf.isEmpty)
        #expect(edited.settings.bartops[0].name == first.name)
        #expect(edited.activeBartop.id == second)
        #expect(edited.activeBartop.name == "Writing")
        #expect(edited.activeBartop.icon == "pencil")
        #expect(edited.activeBartop.menuBar == [b, a])

        let third = try await store.create(name: "Travel")
        try await store.reorder(third, to: 0)
        #expect(await store.snapshot.settings.bartops.map(\.id) == [third, first.id, second])
        #expect(await store.snapshot.settings.bartop(forShortcut: 1)?.id == third)
        #expect(await store.snapshot.settings.bartop(forShortcut: 3)?.id == second)
        try await store.activate(first.id)
        try await store.delete(first.id)
        #expect(await store.snapshot.activeBartop.id == second)
        try await store.delete(second)
        #expect(await store.snapshot.activeBartop.id == third)
        await #expect(throws: BartopStoreError.lastBartop) { try await store.delete(third) }
        let missing = UUID()
        await #expect(throws: BartopStoreError.unknownBartop(missing)) { try await store.activate(missing) }
        let spare = try await store.create(name: "Spare")
        try await store.activate(third)
        try await store.delete(spare)
        #expect(await store.snapshot.activeBartop.id == third)
        try await store.waitForPendingSave()
    }

    @Test func discoveryAndDragsPreserveAbsentItemsAndOnlyEditTheActiveBartop() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [a, clock], behindNotch: [b])
        try await store.create(name: "Focus")
        try await store.move(b, to: .hidden)
        try await store.discover([c, centre, a, c])
        try await store.discover([c])
        try await store.move(.app("new"), to: .menuBar, at: 0)
        try await store.move(a, to: .menuBar, at: 2)
        for key in [centre, clock] {
            for place in [Placement.hidden, .shelf] {
                await #expect(throws: BartopStoreError.lockedItem(key)) { try await store.move(key, to: place) }
            }
        }
        let bartops = await store.snapshot.settings.bartops
        // Menu bar drags edit the shared row; Shelf and Hidden edits stay in the active Bartop.
        #expect(bartops[0].menuBar == [.app("new"), clock, a, centre])
        #expect(bartops[0].shelf == [b, c])
        #expect(bartops[1].menuBar == [.app("new"), clock, a, centre])
        #expect(bartops[1].hidden == [b])
        #expect(bartops[1].shelf == [c])
        try await store.move(c, to: .hidden)
        try await store.move(b, to: .shelf, at: 99)
        #expect(await store.snapshot.activeBartop.shelf == [b])
        try await store.waitForPendingSave()
    }

    @Test func sharedSettingsRoundTripIndependentlyOfEachMac() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [a], behindNotch: [b])
        let work = try await store.create(name: "Work")
        try await store.setShelfSettings(["appearance": "compact"])
        try await store.setShortcuts(["shelf": "control-option-s"])
        try await store.setWatchedItems([c])
        try await store.setSpacing(.tight)
        try await store.setMeasurements(["notchWidth": 174])
        try await store.waitForPendingSave()

        let disk = try Data(contentsOf: dir.settings)
        let json = try #require(JSONSerialization.jsonObject(with: disk) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "bartops", "shelfSettings", "shortcuts"])
        let expected = await store.snapshot
        let reopened = try await dir.open(visible: [b])
        #expect(await reopened.snapshot == expected)
        let secondMac = try await BartopStore.open(visible: [], behindNotch: [],
            applicationSupport: dir.root.appending(path: "Second Mac"), settingsDirectory: dir.support)
        let other = await secondMac.snapshot
        #expect(other.settings == expected.settings)
        #expect(expected.activeBartop.id == work)
        #expect(other.activeBartop.id == expected.settings.bartops[0].id)
        #expect(other.activeBartop.watchedItems.isEmpty)
        #expect(expected.activeBartop.watchedItems == [c])
        #expect(other.macState.spacing == .default)
        #expect(other.macState.measurements.isEmpty)
    }

    @Test func missingActiveIDFallsBackAndPersistsOnThisMac() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        try FileManager.default.createDirectory(at: dir.support, withIntermediateDirectories: true)
        let legacy = #"{"spacing":"compact","activeBartopID":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"}"#
        try Data(legacy.utf8).write(to: dir.mac)
        let first = Bartop(name: "One"), second = Bartop(name: "Two")
        try SettingsFile(bartops: [first, second]).encoded().write(to: dir.settings)
        let store = try await dir.open()
        #expect(await store.snapshot.activeBartop == first)
        let local = try JSONDecoder().decode(MacState.self, from: Data(contentsOf: dir.mac))
        #expect(local == MacState(activeBartopID: first.id, spacing: .compact))
    }
    @Test func aMenuBarDragUsesTheDisplayedIndexWithAbsentApps() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let absent = ItemKey.app("another.mac")
        let store = try await dir.open(visible: [absent, a, b, c])
        try await store.move(c, to: .menuBar, at: 1, present: [a, b, c])
        #expect(await store.snapshot.activeBartop.menuBar == [absent, a, c, b])
        try await store.waitForPendingSave()
    }

    @Test func legacySettingsRestoreLockedItemsAndRetainTheUnionOfKnownItems() throws {
        let legacy = #"""
        {"schemaVersion":1,"watchedItems":["app:b#0"],"bartops":[
          {"id":"AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE","name":"One","icon":"1",
           "menuBar":["app:a#0"],"shelf":["system:com.apple.menuextra.clock","app:a#0"],"hidden":["app:b#0"]},
          {"id":"AAAAAAAA-BBBB-CCCC-DDDD-FFFFFFFFFFFF","name":"Two","icon":"2",
           "menuBar":[],"shelf":["app:c#0"],"hidden":["system:com.apple.menuextra.controlcenter"]}
        ]}
        """#
        let settings = try SettingsFile.decode(Data(legacy.utf8))
        #expect(settings.schemaVersion == SettingsFile.currentSchemaVersion)
        #expect(settings.bartops.allSatisfy { $0.watchedItems == [b] })
        #expect(settings.shortcuts.isEmpty && settings.shelfSettings.isEmpty)
        #expect(settings.bartops[0].menuBar == [a, clock, centre])
        #expect(settings.bartops[0].shelf == [c])
        #expect(settings.bartops[0].hidden == [b])
        #expect(settings.bartops[1].menuBar == [centre, clock])
        #expect(settings.bartops[1].shelf == [c, a, b])
        #expect(settings.bartops[1].hidden.isEmpty)
    }
    @Test func openingExistingSettingsDiscoversItemsOnThisMac() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        try FileManager.default.createDirectory(at: dir.support, withIntermediateDirectories: true)
        let saved = SettingsFile(bartops: [Bartop(name: "One", menuBar: [a]), Bartop(name: "Two", hidden: [a])])
        try saved.encoded().write(to: dir.settings)
        let store = try await dir.open(visible: [b, clock], behindNotch: [c, a])
        let bartops = await store.snapshot.settings.bartops
        #expect(bartops.map(\.shelf) == [[b, c], [b, c]])
        #expect(bartops[0].menuBar == [a, clock])
        // An older file with a different row per Bartop opens with the first Bartop's row.
        #expect(bartops[1].menuBar == [a, clock])
        #expect(bartops[1].hidden.isEmpty)
        try await store.waitForPendingSave()
    }

    /// Switching Bartops must not move Menu bar items (each costs ~0.6 s of drags), so every
    /// Bartop shares one row. Items another Bartop had on its row go to the front of its Shelf.
    /// An imported file is not a Menu bar edit of the active Bartop: its first Bartop's row wins,
    /// as when the same file is opened from disk.
    @Test func importingAFileKeepsItsFirstBartopsRow() async throws {
        let dir = StoreDirectory()
        defer { try? dir.remove() }
        let store = try await dir.open(visible: [a], behindNotch: [b, c])
        let one = Bartop(name: "One", menuBar: [a], shelf: [b, c])
        let two = Bartop(name: "Two", menuBar: [c], shelf: [a, b])
        let file = dir.root.appending(path: "Import.json")
        try SettingsFile(bartops: [one, two]).encoded().write(to: file)
        _ = try await store.create(name: "Work")
        try await store.move(c, to: .menuBar)
        try await store.importSettings(from: file)
        let bartops = await store.snapshot.settings.bartops
        #expect(bartops.map(\.menuBar) == [[a], [a]])
        #expect(bartops[1].shelf.contains(c))
        try await store.waitForPendingSave()
    }

    @Test func allBartopsShareOneMenuBarRow() {
        let one = Bartop(name: "One", menuBar: [a, clock], shelf: [b])
        let two = Bartop(name: "Two", menuBar: [c, clock], shelf: [a], hidden: [b])
        let shared = SettingsFile(bartops: [one, two]).sharingMenuBar()
        #expect(shared.bartops[0] == one)
        #expect(shared.bartops[1].menuBar == [a, clock])
        #expect(shared.bartops[1].shelf == [c])
        #expect(shared.bartops[1].hidden == [b])
        let fromTwo = SettingsFile(bartops: [one, two]).sharingMenuBar(from: 1)
        #expect(fromTwo.bartops[0].menuBar == [c, clock])
        #expect(fromTwo.bartops[0].shelf == [a, b])
    }

    @Test func onlyTheFirstNineCardsHaveDigitShortcuts() {
        let cards = (1...10).map { Bartop(name: "Card \($0)") }
        let settings = SettingsFile(bartops: cards)
        #expect(settings.bartop(forShortcut: 9) == cards[8])
        #expect(settings.bartop(forShortcut: 0) == nil)
        #expect(settings.bartop(forShortcut: 10) == nil)
    }
}

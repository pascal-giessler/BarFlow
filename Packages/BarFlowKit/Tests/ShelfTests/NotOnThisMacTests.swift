import ItemEngine
import ItemIdentity
import Testing
@testable import Shelf

struct NotOnThisMacTests {
    @Test func projectsMissingAppsInSavedOrderAndLetsThemMove() {
        func item(_ name: String) -> MenuBarItem {
            MenuBarItem(key: .app(name), appName: name, title: nil, frame: .zero, zone: .visible)
        }
        let a = item("A"), b = item("B"), overflow = item("Overflow")
        let first = ItemKey.app("org.example.First"), last = ItemKey.app("org.example.Last")
        let hidden = ItemKey.app("org.example.Hidden"), stopped = ItemKey.app("Installed")
        let rows = EditorItems(menuBar: [a], shelf: [overflow, b], hidden: [], doesntFit: [overflow.key],
                               notOnThisMac: [first, last, hidden], saved: [
            .menuBar: [stopped, first, a.key, overflow.key],
            .shelf: [b.key, last], .hidden: [hidden],
        ])
        #expect(rows[.menuBar].map(\.key) == [first, a.key])
        #expect(rows[.shelf].map(\.key) == [overflow.key, b.key, last])
        #expect(rows[.hidden].map(\.key) == [hidden])
        #expect(rows[.hidden].first?.appName == "Hidden")
        #expect(rows[.hidden].first?.isRunning == false)
        #expect(rows.notOnThisMac == [first, last, hidden])
        let preview = rows.preview(rows.move(first, to: .shelf, at: 2))
        #expect(preview[.shelf].map(\.key) == [overflow.key, b.key, first, last])
        #expect(preview.notOnThisMac == rows.notOnThisMac)
    }
}

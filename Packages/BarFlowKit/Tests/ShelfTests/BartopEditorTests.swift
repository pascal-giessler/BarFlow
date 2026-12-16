import CoreGraphics
import ItemEngine
import ItemIdentity
import Testing
@testable import Shelf

private func item(_ name: String, title: String? = nil, running: Bool = true) -> MenuBarItem {
    MenuBarItem(key: .app(name), appName: name, title: title, frame: .zero, zone: .visible, isRunning: running)
}

@Suite struct BartopEditorTests {
    private let a = item("A"), b = item("B"), c = item("C"), d = item("D")

    @Test func orderedProjectionUsesTheEffectiveBartopAndPreservesOverflowOrder() {
        let clock = MenuBarItem(key: .system("com.apple.menuextra.clock"), appName: "Clock", title: nil,
                                frame: .zero, zone: .visible)
        let newcomer = item("New")
        let keys = BartopKeys(menuBar: [b.key, a.key, .app("Absent")], shelf: [d.key, c.key, d.key],
                              hidden: [clock.key], doesntFit: [c.key, b.key])
        let rows = keys.project([a, b, c, d, clock, newcomer])
        #expect(rows[.menuBar] == [a, clock])
        #expect(rows[.shelf] == [b, c, d, newcomer])
        #expect(rows[.hidden].isEmpty)
        #expect(rows.move(d.key, to: .shelf, at: 0)?.index == 2)
        #expect(rows.move(c.key, to: .shelf, at: 8)?.index == 1)
    }

    @Test(arguments: ItemKey.lockedIdentifiers.sorted())
    func lockedItemsStayInMenuBar(identifier: String) {
        let locked = MenuBarItem(key: .system(identifier), appName: identifier, title: nil, frame: .zero, zone: .visible)
        let rows = EditorItems(menuBar: [a], shelf: [], hidden: [locked], doesntFit: [locked.key])
        #expect(rows[.menuBar] == [a, locked])
        #expect(rows.move(locked.key, to: .shelf, at: 0) == nil)
        #expect(rows.move(locked.key, to: .hidden, at: 0) == nil)
        #expect(rows.moving(locked.key, with: .down) == nil)
        #expect(rows.moving(locked.key, with: .left) == BartopEdit(locked.key, to: .menuBar, at: 0))
        #expect(rows.move(b.key, to: .menuBar, at: 0) == nil)
    }

    @Test func wrappedDropUsesCellMidpointsAndPostRemovalIndices() throws {
        let rows = EditorItems(menuBar: [], shelf: [a, b, c, d], hidden: [])
        let grid = EditorGrid(width: 96, items: rows, original: rows)
        #expect(grid.columns == 2)
        let last = grid.frame(3, in: .shelf)
        let left = CGPoint(x: last.midX - 1, y: last.midY)
        let right = CGPoint(x: last.midX + 1, y: last.midY)
        let move = try #require(grid.drop(at: left, key: a.key, displayed: rows, original: rows))
        #expect(move == BartopEdit(a.key, to: .shelf, at: 2))
        #expect(grid.drop(at: right, key: a.key, displayed: rows, original: rows)?.index == 3)
        #expect(grid.item(at: right, in: rows) == d.key)
        let preview = rows.preview(move)
        #expect(preview[.shelf] == [b, c, a, d])
        #expect(grid.drop(at: left, key: a.key, displayed: preview, original: rows) == move)
        let first = grid.frame(0, in: .shelf)
        #expect(grid.drop(at: first.origin, key: d.key, displayed: rows, original: rows)?.index == 0)
    }

    @Test func crossRowDropSupportsEmptyLanesTrailingWhitespaceAndCancellation() {
        let rows = EditorItems(menuBar: [a], shelf: [b, c, d], hidden: [])
        let grid = EditorGrid(width: 96, items: rows, original: rows)
        let last = grid.frame(2, in: .shelf)
        let end = CGPoint(x: 95, y: last.midY)
        let move = grid.drop(at: end, key: a.key, displayed: rows, original: rows)
        #expect(move == BartopEdit(a.key, to: .shelf, at: 3))
        #expect(rows.preview(move)[.menuBar].isEmpty)
        #expect(rows[.menuBar] == [a])
        let empty = grid.frame(0, in: .hidden)
        #expect(grid.drop(at: empty.origin, key: b.key, displayed: rows, original: rows) ==
                BartopEdit(b.key, to: .hidden, at: 0))
        #expect(grid.drop(at: CGPoint(x: -1, y: empty.midY), key: a.key, displayed: rows, original: rows) == nil)
        #expect(rows.preview(nil) == rows)
    }

    @Test func directEditorOpeningReservesWrappedRowsAndClampsOnlyTheViewport() {
        let items = EditorItems(menuBar: [a, b, c], shelf: [d], hidden: [])
        let full = IslandEditorLayout(limit: CGSize(width: 112, height: 500), items: items)
        #expect(full.width == 96)
        #expect(full.viewportHeight == 224)
        #expect(full.panelSize == CGSize(width: 128, height: 296))
        let short = IslandEditorLayout(limit: CGSize(width: 112, height: 180), items: items)
        #expect(short.viewportHeight == 124)
        #expect(short.panelSize == CGSize(width: 128, height: 196))
    }

    @Test func keyboardNavigatesWrappedLinesAndMovesAcrossEmptyPlacements() {
        let rows = EditorItems(menuBar: [a, b, c], shelf: [], hidden: [d])
        let lines = EditorGrid(width: 96, items: rows, original: rows).lines(in: rows)
        #expect(lines == [[a.key, b.key], [c.key], [d.key]])
        #expect(ShelfArrow.right.selection(in: lines, from: nil) == a.key)
        #expect(ShelfArrow.right.selection(in: lines, from: b.key) == c.key)
        #expect(ShelfArrow.left.selection(in: lines, from: c.key) == b.key)
        #expect(ShelfArrow.down.selection(in: lines, from: b.key) == c.key)
        #expect(ShelfArrow.up.selection(in: lines, from: d.key) == c.key)
        #expect(ShelfArrow.down.selection(in: lines, from: d.key) == d.key)
        #expect(ShelfArrow.up.selection(in: [], from: d.key) == nil)
        #expect(rows.moving(b.key, with: .down) == BartopEdit(b.key, to: .shelf, at: 0))
        #expect(rows.moving(b.key, with: .right) == BartopEdit(b.key, to: .menuBar, at: 2))
        #expect(rows.moving(c.key, with: .right) == nil)
        #expect(rows.moving(d.key, with: .left) == nil)
        #expect(rows.moving(d.key, with: .up) == BartopEdit(d.key, to: .shelf, at: 0))
    }
}

@Suite struct IslandInteractionTests {
    @Test func rankingUsesAppNameAndTitleAndPreservesTies() {
        let substring = item("Work Café")
        let prefix = item("Meetings", title: "Cafeteria")
        let exact = item("Controls", title: "Café")
        let otherPrefix = item("Café timer")
        let stopped = item("Café", running: false)
        let items = [substring, prefix, stopped, otherPrefix, exact, item("Mail")]
        #expect(ShelfSearch.matches("  CAFE ", in: items) == [exact, prefix, otherPrefix, substring])
        #expect(ShelfSearch.matches("absent", in: items).isEmpty)
        #expect(ShelfSearch.matches("", in: items) == items.filter(\.isRunning))
    }

    @MainActor @Test func escapeHandlesSearchAndEditAndAcknowledgesOnlySeenNewItems() {
        let state = IslandInteraction()
        let a = ItemKey.app("A"), b = ItemKey.app("B")
        state.receive(newItems: [a])
        state.reset()
        #expect(state.highlights == [a])
        state.selection = b
        state.query = "mail"
        #expect(state.selection == nil)
        #expect(state.escape())
        #expect(state.query.isEmpty)
        #expect(!state.escape())
        state.beginEditing()
        #expect(state.highlights == [a])
        state.receive(newItems: [b])
        #expect(state.highlights == [a, b])
        #expect(state.escape())
        #expect(state.highlights.isEmpty)
        #expect(!state.isEditing)
        state.beginEditing()
        #expect(state.highlights.isEmpty)
        state.receive(newItems: [a, b])
        #expect(state.highlights == [a])
        state.reset()
        #expect(!state.escape())
    }
}

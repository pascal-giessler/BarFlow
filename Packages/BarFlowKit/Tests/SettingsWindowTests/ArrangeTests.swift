import ItemIdentity
import SwiftUI
import Testing
@testable import SettingsWindow

@MainActor struct ArrangeTests {
    @Test func replicaMarksOnlyOverflowAndPreservesOrderOnBothSidesOfTheNotch() {
        func icon(_ name: String) -> ArrangeSettingsContent.Item {
            .init(key: .app(name), name: name) { nil }
        }
        let menuBar = [icon("Mail"), icon("Notes")]
        let shelf = [icon("Music"), icon("Chat"), icon("Calendar")]
        let content = ArrangeSettingsContent(menuBar: menuBar, shelf: shelf, doesntFit: [shelf[2].id, shelf[0].id],
                                            move: { _, _, _ in }, remove: { _ in }, editor: { _, _ in EmptyView() })
        #expect(content.fitting.map(\.id) == [.app("Mail"), .app("Notes")])
        #expect(content.overflow.map(\.id) == [.app("Music"), .app("Calendar")])
    }
}

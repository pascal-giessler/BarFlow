import Foundation
import Switcher
import Testing

@Suite struct SwitcherSessionTests {
    private final class Fixture {
        let ids: [UUID]
        let start = ContinuousClock.Instant.now
        var session: SwitcherSession

        init(count: Int = 3, active: Int = 0) {
            ids = (0..<count).map { _ in UUID() }
            session = SwitcherSession(bartopIDs: ids, activeID: ids.indices.contains(active) ? ids[active] : nil)
        }

        func send(_ input: SwitcherSession.Input, at milliseconds: Int = 0) -> [SwitcherSession.Effect] {
            session.handle(input, at: start.advanced(by: .milliseconds(milliseconds)))
        }
    }

    @Test func arrowsWrapFromActiveAndReleaseCommitsHighlightedBartopOnce() {
        let f = Fixture(active: 2)
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.arrow(.next)) == [.show(highlightedIndex: 0)])
        #expect(f.send(.arrow(.previous)) == [.highlight(2)])
        #expect(f.send(.arrow(.previous)) == [.highlight(1)])
        #expect(f.session.activeID == f.ids[2])
        #expect(f.session.highlightedIndex == 1)
        #expect(f.session.commitDeadline == nil)
        #expect(f.send(.tick, at: 2_000) == [])
        #expect(f.send(.modifiersChanged(held: false), at: 2_001) == [.hide, .commit(f.ids[1])])
        #expect(f.session.activeID == f.ids[1])
        #expect(f.session.highlightedIndex == nil)
        #expect(f.send(.modifiersChanged(held: false), at: 2_002) == [])
    }

    @Test func escapeCancelsKeyboardChoiceAndTheChordCanBeUsedAgain() {
        let f = Fixture()
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.arrow(.next)) == [.show(highlightedIndex: 1)])
        #expect(f.send(.escape) == [.hide, .cancel])
        #expect(f.session.activeID == f.ids[0])
        #expect(f.send(.escape) == [])
        #expect(f.send(.arrow(.previous)) == [.show(highlightedIndex: 2)])
        #expect(f.send(.escape) == [.hide, .cancel])
        #expect(f.send(.modifiersChanged(held: false)) == [])
    }

    @Test(arguments: 1...9)
    func directNumbersUseSettingsOrderAndFlashOnlyThePill(number: Int) {
        let f = Fixture(count: 10, active: 9)
        let id = f.ids[number - 1]
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.number(number)) == [.commit(id), .flashNamePill(id)])
        #expect(f.session.activeID == id)
        #expect(f.send(.modifiersChanged(held: false)) == [])
        #expect(f.session.highlightedIndex == nil)
    }

    @Test func invalidShortcutsLeaveTheSessionAlone() {
        let f = Fixture(count: 10)
        #expect(f.send(.arrow(.next)) == [])
        #expect(f.send(.number(2)) == [])
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.arrow(.next)) == [.show(highlightedIndex: 1)])
        for number in [Int.min, -1, 0, 10, Int.max] {
            #expect(f.send(.number(number)) == [])
        }
        #expect(f.session.highlightedIndex == 1)
        let few = Fixture()
        #expect(few.send(.modifiersChanged(held: true)) == [])
        #expect(few.send(.number(4)) == [])
        #expect(few.session.activeID == few.ids[0])
    }

    @Test func directNumberReplacesAnOpenChoice() {
        let f = Fixture()
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.arrow(.next)) == [.show(highlightedIndex: 1)])
        #expect(f.send(.number(3)) == [.hide, .commit(f.ids[2]), .flashNamePill(f.ids[2])])
        #expect(f.send(.modifiersChanged(held: false)) == [])
    }

    @Test func singleBartopCanBeShownAndDismissedWithoutAnArrangementChange() {
        let f = Fixture(count: 1)
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.arrow(.previous)) == [.show(highlightedIndex: 0)])
        #expect(f.send(.arrow(.next)) == [])
        #expect(f.send(.modifiersChanged(held: false)) == [.hide])
        #expect(f.send(.chipOpened) == [.show(highlightedIndex: 0)])
        #expect(f.send(.tick, at: 700) == [.hide])
        #expect(f.send(.modifiersChanged(held: true)) == [])
        #expect(f.send(.number(1)) == [.flashNamePill(f.ids[0])])
    }

    @Test func swipeCommitsAtExactly700MillisecondsAfterTheLastStep() {
        let f = Fixture()
        #expect(f.send(.swipe(.previous)) == [.show(highlightedIndex: 2)])
        #expect(f.send(.swipe(.previous), at: 500) == [.highlight(1)])
        #expect(f.session.commitDeadline == f.start.advanced(by: .milliseconds(1200)))
        #expect(f.send(.tick, at: 700) == [])
        #expect(f.send(.tick, at: 1199) == [])
        #expect(f.send(.tick, at: 1200) == [.hide, .commit(f.ids[1])])
        #expect(f.session.commitDeadline == nil)
        #expect(f.send(.tick, at: 1500) == [])
    }

    @Test func chipOpensOnActiveAndRepeatedSelectionRenewsDeadline() {
        let f = Fixture(active: 1)
        #expect(f.send(.chipOpened) == [.show(highlightedIndex: 1)])
        #expect(f.send(.chipSelected(f.ids[0]), at: 100) == [.highlight(0)])
        #expect(f.send(.chipSelected(f.ids[0]), at: 500) == [])
        #expect(f.send(.modifiersChanged(held: false), at: 600) == [])
        #expect(f.send(.tick, at: 1199) == [])
        #expect(f.send(.tick, at: 1200) == [.hide, .commit(f.ids[0])])
    }

    @Test func holdingModifiersTakesOverTheFallback() {
        let f = Fixture()
        #expect(f.send(.chipSelected(f.ids[1])) == [.show(highlightedIndex: 1)])
        #expect(f.send(.modifiersChanged(held: true), at: 600) == [])
        #expect(f.session.commitDeadline == nil)
        #expect(f.send(.tick, at: 700) == [])
        #expect(f.send(.swipe(.next), at: 800) == [.highlight(2)])
        #expect(f.send(.modifiersChanged(held: true), at: 900) == [])
        #expect(f.send(.tick, at: 2000) == [])
        #expect(f.send(.modifiersChanged(held: false), at: 2001) == [.hide, .commit(f.ids[2])])
    }

    @Test func escapeDisarmsTheFallback() {
        let f = Fixture()
        #expect(f.send(.swipe(.next)) == [.show(highlightedIndex: 1)])
        #expect(f.send(.escape, at: 699) == [.hide, .cancel])
        #expect(f.send(.tick, at: 700) == [])
        #expect(f.session.activeID == f.ids[0])
    }

    @Test func automaticSwitchFlashesPillAndSupersedesAnyPendingChoice() {
        let f = Fixture()
        #expect(f.send(.automaticSwitch(f.ids[1])) == [.flashNamePill(f.ids[1])])
        #expect(f.session.activeID == f.ids[1])
        #expect(f.send(.swipe(.next)) == [.show(highlightedIndex: 2)])
        #expect(f.send(.automaticSwitch(f.ids[0])) == [.hide, .flashNamePill(f.ids[0])])
        #expect(f.send(.tick, at: 700) == [])
        #expect(f.session.activeID == f.ids[0])
    }

    @Test func onlyAVisibleCardCanCommitOnClick() {
        let f = Fixture()
        #expect(f.send(.cardClicked(f.ids[1])) == [])
        #expect(f.send(.chipOpened) == [.show(highlightedIndex: 0)])
        let missing = UUID()
        #expect(f.send(.cardClicked(missing)) == [])
        #expect(f.send(.chipSelected(missing)) == [])
        #expect(f.send(.automaticSwitch(missing)) == [])
        #expect(f.send(.cardClicked(f.ids[2])) == [.hide, .commit(f.ids[2])])
        #expect(f.send(.tick, at: 700) == [])
    }

    @Test func changedCatalogCancelsBeforeAnIndexCanReferToAnotherBartop() {
        let f = Fixture()
        #expect(f.send(.swipe(.next)) == [.show(highlightedIndex: 1)])
        let refresh = f.session.update(bartopIDs: f.ids, activeID: f.ids[0])
        #expect(refresh == [])
        #expect(f.session.highlightedIndex == 1)
        let reordered = f.session.update(bartopIDs: f.ids.reversed(), activeID: f.ids[0])
        #expect(reordered == [.hide, .cancel])
        #expect(f.send(.tick, at: 700) == [])
        #expect(f.send(.chipOpened) == [.show(highlightedIndex: 2)])
        let removed = f.session.update(bartopIDs: [f.ids[1]], activeID: f.ids[0])
        #expect(removed == [.hide, .cancel])
        #expect(f.session.activeID == f.ids[1])
    }

    @Test func emptyCatalogIgnoresAllSwitchRequests() {
        let f = Fixture(count: 0)
        let missing = UUID()
        let inputs: [SwitcherSession.Input] = [
            .modifiersChanged(held: true), .arrow(.next), .number(1), .swipe(.previous),
            .chipOpened, .chipSelected(missing), .cardClicked(missing), .automaticSwitch(missing),
            .modifiersChanged(held: false), .tick, .escape,
        ]
        for input in inputs { #expect(f.send(input) == []) }
        #expect(f.session.activeID == nil)
        #expect(f.session.highlightedIndex == nil)
        #expect(f.session.commitDeadline == nil)
    }
}

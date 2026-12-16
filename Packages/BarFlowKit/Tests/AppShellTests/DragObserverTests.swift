import CoreGraphics
import Foundation
import ItemEngine
import Testing
@testable import AppShell

@Suite struct DragObserverTests {
    private struct Input {
        var filter = MenuBarDragFilter()
        let time = Date(timeIntervalSince1970: 123)
        let bars = [CGRect(x: 0, y: 0, width: 1200, height: 32),
                    CGRect(x: -900, y: -300, width: 900, height: 24)]
        let start = CGPoint(x: -140, y: -280)

        mutating func send(_ kind: CGEventType, _ point: CGPoint? = nil, command: Bool = true,
                           marker: Int64 = 0) -> MenuBarDragEvent? {
            filter.receive(kind, at: point ?? start, command: command, sourceUserData: marker, menuBars: bars, time: time)
        }
    }

    @Test func markedEventsNeitherStartNorEndAUserDrag() {
        var input = Input()
        for kind: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            #expect(input.send(kind, marker: barFlowEventMarker) == nil)
        }
        #expect(input.send(.leftMouseDown) == nil)
        #expect(input.send(.leftMouseDragged, marker: barFlowEventMarker) == nil)
        let began = MenuBarDragEvent.userDragBegan(at: input.start)
        #expect(input.send(.leftMouseDragged) == began)
        #expect(input.send(.leftMouseDown, marker: barFlowEventMarker) == nil)
        #expect(input.send(.leftMouseUp, marker: barFlowEventMarker) == nil)
        #expect(input.send(.leftMouseDragged) == nil)
        // The user can release Command before the button, and drop outside the Menu bar.
        #expect(input.send(.leftMouseUp, .zero, command: false) == .userDragEnded(at: input.time))
        #expect(input.send(.leftMouseUp) == nil)
    }

    @Test func clicksOrdinaryDragsAndStartsOutsideEitherMenuBarAreIgnored() {
        var input = Input()
        #expect(input.send(.leftMouseDown) == nil)
        #expect(input.send(.leftMouseUp) == nil)
        for (point, command) in [(input.start, false), (CGPoint(x: -140, y: -274), true),
                                 (CGPoint(x: 1300, y: 5), true), (CGPoint(x: 100, y: 33), true)] {
            #expect(input.send(.leftMouseDown, point, command: command) == nil)
            #expect(input.send(.leftMouseDragged) == nil)
            #expect(input.send(.leftMouseUp) == nil)
        }
    }

    @Test func aTimeoutDiscardsTheInterruptedGesture() {
        var input = Input()
        #expect(input.send(.leftMouseDown) == nil)
        let began = MenuBarDragEvent.userDragBegan(at: input.start)
        #expect(input.send(.leftMouseDragged) == began)
        #expect(input.filter.interrupt() == .cancelled)
        #expect(input.send(.leftMouseUp) == nil)
        #expect(input.send(.leftMouseDown) == nil)
        #expect(input.send(.leftMouseDragged) == began)
        #expect(input.send(.leftMouseUp) == .userDragEnded(at: input.time))
    }
}

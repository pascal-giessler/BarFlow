import CoreGraphics
import ItemEngine

protocol MenuBarCursor: Sendable {
    func position() -> CGPoint?
    func restore(_ point: CGPoint)
}

enum DragPhase: Equatable, Sendable {
    case down, dragged, up
}

/// The hosting window can belong to Control Centre even for a third-party item.
/// An off-screen mouse down has no display hit-test. Deliver that gesture to its host.
struct DragRoute: Sendable {
    let sourceWindow: MenuBarWindow?
    let destinationWindow: MenuBarWindow?
    let needsHostDelivery: Bool

    init(from source: CGPoint, to destination: CGPoint, input: CatalogInput, dividers: DividerFrames,
         targetFar: Bool = false, pressing pressed: MenuBarWindow? = nil) {
        // The dividers' windows are measured fresh; the input snapshot may predate a resize.
        let dividerIDs = Set(dividers.windows.map(\.id))
        let windows = dividers.windows + input.windows.filter { $0.layer == 25 && !dividerIDs.contains($0.id) }
        func window(at point: CGPoint) -> MenuBarWindow? {
            windows.filter { $0.frame.contains(point) }.min { $0.frame.width < $1.frame.width }
        }
        sourceWindow = pressed ?? window(at: source)
        destinationWindow = targetFar ? dividers.windows.first : window(at: destination)
        needsHostDelivery = !input.screens.contains { $0.frame.contains(source) }
            || !input.screens.contains { $0.frame.contains(destination) }
    }
}

protocol MenuBarMouse: Sendable {
    func postCommand(_ phase: DragPhase, at point: CGPoint, route: DragRoute) -> Bool
}

struct MacMenuBarCursor: MenuBarCursor {
    func position() -> CGPoint? { CGEvent(source: nil)?.location }
    func restore(_ point: CGPoint) { CGWarpMouseCursorPosition(point) }
}

struct MacMenuBarMouse: MenuBarMouse {
    static let targetWindowField = CGEventField(rawValue: 0x33)!

    func postCommand(_ phase: DragPhase, at point: CGPoint, route: DragRoute) -> Bool {
        let type: CGEventType = switch phase {
        case .down: .leftMouseDown
        case .dragged: .leftMouseDragged
        case .up: .leftMouseUp
        }
        guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: .left) else { return false }
        event.setIntegerValueField(.eventSourceUserData, value: barFlowEventMarker)
        event.flags = .maskCommand
        let window = phase == .down ? route.sourceWindow : route.destinationWindow
        if let window {
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
            // Measured on 26.6.2: a notch-zone item window is not on screen, so a press there
            // never hit-tests to it. This private window field targets it directly (4/4 moves
            // with it, 0/4 without; posting to Control Centre's pid moved nothing).
            event.setIntegerValueField(Self.targetWindowField, value: Int64(window.id))
        }
        if route.needsHostDelivery {
            guard let host = route.sourceWindow else { return false }
            event.postToPid(host.pid)
        } else {
            event.post(tap: .cghidEventTap)
        }
        return true
    }
}

struct MenuBarDrag: Sendable {
    let mouse: any MenuBarMouse
    let cursor: any MenuBarCursor
    /// Measured on 26.6.2: with 10 ms between down, drag and up no ⌘-drag registered (0/6);
    /// with 50 ms every one did (6/6). Real hands are never faster than this.
    var interval: Duration = .milliseconds(50)
    // Measured 2026-12-16 with the user watching: a gesture through the HID tap shows the real
    // cursor at the item for about 150 ms. Hiding it with the private SetsCursorInBackground
    // property covers plain moves, but a ⌘ button press shows it again, so it can't hide this
    // gesture. SkyLight's empty system cursor (SLSSetSystemDefinedCursor 8) hid a ⌘ press on
    // empty Menu bar space in a probe, but not BarFlow's press on an item window, although every
    // switch returned success on the main thread. Delivering the gesture to the item's process
    // instead moved nothing.

    /// How far inside the notch's left edge a press for an item left of the notch lands.
    static let notchPressInset: CGFloat = 13

    /// Measured on 26.6.2: a press left of the notch never grabs an item, whatever the event
    /// fields (4 variants, 0 moves). A press just inside the notch carrying the item's window ID
    /// does, and the item follows the cursor's movement, so the drop shifts by the same distance
    /// (2/2 on test items). The route keeps the windows found at the original points.
    static func pressPoints(from source: CGPoint, to destination: CGPoint,
                            screens: [MenuBarScreen]) -> (press: CGPoint, drop: CGPoint) {
        guard let screen = screens.first(where: { $0.frame.contains(source) }), let notch = screen.notch,
              source.x < notch.lowerBound else { return (source, destination) }
        let x = notch.lowerBound + notchPressInset
        let drop = min(destination.x + x - source.x, screen.frame.maxX - 1)
        return (CGPoint(x: x, y: source.y), CGPoint(x: drop, y: destination.y))
    }

    /// `pressing` aims the press at that window wherever the press lands, as for a notch item.
    func perform(from origin: CGPoint, to target: CGPoint, input: CatalogInput,
                 dividers: DividerFrames, region: ParkingRegion? = nil,
                 pressing pressed: MenuBarWindow? = nil) async throws(ItemEngineError) {
        guard !Task.isCancelled else { throw .paused(reason: "The move was cancelled.") }
        guard input.trusted else { throw .needsAccessibility }
        let targetFar = region == .offScreen && dividers.farWindow.contains(target)
        let route = DragRoute(from: origin, to: target, input: input, dividers: dividers, targetFar: targetFar,
                              pressing: pressed)
        let (source, shifted) = Self.pressPoints(from: origin, to: target, screens: input.screens)
        // Citrix: offsetting the press from 739 to 784 sent a drop at 1068 to 1113,
        // beyond the near divider. Keep the original window hit when the offset crosses it.
        // A compensated press must never send a parking drop into the right half.
        let destination = targetFar || (region == .notchZone && shifted.x >= dividers.nearWindow.minX) ? target : shifted
        engineLog.notice("drag \(String(describing: source), privacy: .public) -> \(String(describing: destination), privacy: .public) (for \(String(describing: origin), privacy: .public) -> \(String(describing: target), privacy: .public)) press window \(route.sourceWindow.map { "\($0.id) \($0.frame)" } ?? "none", privacy: .public) drop window \(route.destinationWindow.map { "\($0.id) \($0.frame)" } ?? "none", privacy: .public) host \(route.needsHostDelivery)")
        guard let saved = cursor.position() else { throw .paused(reason: "Could not read the cursor position.") }
        defer { cursor.restore(saved) }
        guard mouse.postCommand(.down, at: source, route: route) else { throw .paused(reason: "Could not start the drag.") }
        // Always release the button, including if the caller cancels during a drag.
        try? await Task.sleep(for: interval)
        let dragged = mouse.postCommand(.dragged, at: destination, route: route)
        try? await Task.sleep(for: interval)
        let released = mouse.postCommand(.up, at: destination, route: route)
        guard dragged && released else { throw .paused(reason: "Could not finish the drag.") }
        try? await Task.sleep(for: interval)
    }
}

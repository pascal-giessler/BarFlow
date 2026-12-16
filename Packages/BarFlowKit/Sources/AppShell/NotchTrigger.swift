import AppKit
import ItemEngine

public enum ShelfOpening: String, CaseIterable, Sendable {
    case hover, click, hotkeyOnly
}

/// AppKit points and rectangles until the moment the Shelf is presented.
struct NotchZone: Equatable {
    let rect: CGRect
    let geometry: MenuBarGeometry

    init(frame: CGRect, primaryTop: CGFloat, notch: ClosedRange<CGFloat>?, barHeight: CGFloat,
         fallbackWidth: CGFloat = 180) {
        let center = notch.map { ($0.lowerBound + $0.upperBound) / 2 } ?? frame.midX
        let width = notch.map { $0.upperBound - $0.lowerBound } ?? fallbackWidth
        let margin: CGFloat = 4
        rect = CGRect(x: center - width / 2 - margin, y: frame.maxY - barHeight - margin,
                      width: width + 2 * margin, height: barHeight + margin).intersection(frame)
        geometry = MenuBarGeometry(screenFrame: CGRect(x: frame.minX, y: primaryTop - frame.maxY,
                                                      width: frame.width, height: frame.height),
                                   notch: notch, menuBarHeight: barHeight, fixedItemsMinX: frame.maxX)
    }

    func contains(_ point: CGPoint) -> Bool {
        rect.contains(point) || (point.y == rect.maxY && point.x >= rect.minX && point.x < rect.maxX)
    }
}

@MainActor
protocol NotchEvents: AnyObject {
    var point: CGPoint { get }
    var buttons: Int { get }
    func monitor(_ receive: @escaping @MainActor (NotchTrigger.Input) -> Void) -> () -> Void
}

@MainActor
package final class NotchTrigger {
    enum Input { case moved, leftDown, interrupt }
    package enum Island {
        case closed, protected
        case visible(id: UUID, frame: CGRect)
    }
    private enum Pending: Equatable {
        case open(NotchZone)
        case close(UUID)
    }
    private let events: any NotchEvents
    private let hit: (CGPoint) -> NotchZone?
    private let schedule: (Duration, @escaping @MainActor () -> Void) -> () -> Void
    private var stop: (() -> Void)?
    private var cancel: (() -> Void)?
    private var pending: Pending?
    private var entered: UUID?
    private var mode = ShelfOpening.hotkeyOnly
    package var suppressed: () -> Bool = { false }
    package var island: () -> Island = { .closed }
    package var open: (MenuBarGeometry) -> Void = { _ in }
    package var close: () -> Void = {}

    package convenience init() {
        let system = SystemNotchEvents()
        self.init(events: system, hit: system.hit) { delay, fire in
            let deadline = ContinuousClock.now + delay
            let task = Task {
                try await Task.sleep(until: deadline)
                try Task.checkCancellation()
                fire()
            }
            return { task.cancel() }
        }
    }

    init(events: any NotchEvents, hit: @escaping (CGPoint) -> NotchZone?,
         schedule: @escaping (Duration, @escaping @MainActor () -> Void) -> () -> Void) {
        self.events = events
        self.hit = hit
        self.schedule = schedule
    }

    package func setMode(_ mode: ShelfOpening) {
        guard mode != self.mode else { return }
        self.mode = mode
        cancelPending()
        entered = nil
        stop?()
        stop = nil
        guard mode != .hotkeyOnly else { return }
        stop = events.monitor { [weak self] in self?.receive($0) }
    }

    private func receive(_ input: Input) {
        let click = mode == .click && input == .leftDown
        // The triggering down itself can already be reflected in the left button bit.
        let held = click ? events.buttons & ~1 : events.buttons
        guard click || (mode == .hover && input == .moved), held == 0, !suppressed() else {
            cancelPending()
            return
        }
        let point = events.point
        switch island() {
        case .closed:
            entered = nil
            guard let zone = hit(point) else { cancelPending(); return }
            if click { open(zone.geometry) }
            else { arm(.open(zone), after: .milliseconds(120)) }
        case .visible(let id, let frame) where mode == .hover:
            if frame.contains(point) || hit(point) != nil {
                entered = id
                cancelPending()
            } else if entered == id {
                arm(.close(id), after: .milliseconds(400))
            } else {
                cancelPending()
            }
        default:
            cancelPending()
        }
    }

    private func arm(_ action: Pending, after delay: Duration) {
        guard pending != action else { return }
        cancelPending()
        pending = action
        cancel = schedule(delay) { [weak self] in
            guard let self, pending == action else { return }
            pending = nil
            cancel = nil
            guard events.buttons == 0, !suppressed() else { return }
            let point = events.point
            switch (action, island()) {
            case (.open(let zone), .closed) where hit(point) == zone:
                open(zone.geometry)
                if case .visible(let id, _) = island() { entered = id }
            case (.close(let target), .visible(let id, let frame))
                    where target == id && !frame.contains(point) && hit(point) == nil:
                // An item menu can veto this dismissal. Keep tracking the same presentation.
                close()
            default: break
            }
        }
    }

    /// Interrupt a dwell even if the entire move batch fits between pointer events.
    package func cancelPending() {
        cancel?()
        pending = nil
        cancel = nil
    }

    isolated deinit { cancel?(); stop?() }
}

@MainActor
private final class SystemNotchEvents: NotchEvents {
    var point: CGPoint { downPoint ?? NSEvent.mouseLocation }
    var buttons: Int { NSEvent.pressedMouseButtons }
    private var zones: [NotchZone] = []
    private var primaryTop: CGFloat = 0
    private var downPoint: CGPoint?

    private func updateZones() {
        let screens = NSScreen.screens
        guard let top = screens.first?.frame.maxY else { zones = []; return }
        primaryTop = top
        let notches = screens.map { screen -> ClosedRange<CGFloat>? in
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
                  left.maxX < right.minX else { return nil }
            return left.maxX...right.minX
        }
        let width = notches.compactMap { $0 }.first.map { $0.upperBound - $0.lowerBound } ?? 180
        zones = zip(screens, notches).map { screen, notch in
            NotchZone(frame: screen.frame, primaryTop: top, notch: notch,
                      barHeight: max(screen.safeAreaInsets.top, NSStatusBar.system.thickness,
                                     screen.frame.maxY - screen.visibleFrame.maxY), fallbackWidth: width)
        }
    }

    func hit(_ point: CGPoint) -> NotchZone? {
        guard let zone = zones.first(where: { $0.contains(point) }),
              NSApp.currentSystemPresentationOptions.intersection([.fullScreen, .hideMenuBar, .autoHideMenuBar]).isEmpty,
              NSMenu.menuBarVisible(),
              let screen = NSScreen.screens.first(where: {
                  $0.frame.maxY == zone.rect.maxY && $0.frame.minX == zone.geometry.screenFrame.minX
              }),
              screen.frame.maxY - screen.visibleFrame.maxY > 1 else { return nil }
        return zone
    }

    func monitor(_ receive: @escaping @MainActor (NotchTrigger.Input) -> Void) -> () -> Void {
        updateZones()
        let changes = NotificationObservations()
        changes.observe(NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.updateZones()
            receive(.interrupt)
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                           .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        func send(_ event: NSEvent) {
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == barFlowEventMarker {
                receive(.interrupt)
            } else if event.type == .mouseMoved {
                receive(.moved)
            } else if event.type == .leftMouseDown && !event.modifierFlags.contains(.command) {
                // Global delivery can lag behind a quick click. Hit-test the down itself.
                if let location = event.cgEvent?.location {
                    downPoint = CGPoint(x: location.x, y: primaryTop - location.y)
                }
                defer { downPoint = nil }
                receive(.leftDown)
            } else {
                receive(.interrupt)
            }
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { send($0) }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { send($0); return $0 }
        return { [changes] in
            _ = changes
            if let global { NSEvent.removeMonitor(global) }
            if let local { NSEvent.removeMonitor(local) }
        }
    }
}

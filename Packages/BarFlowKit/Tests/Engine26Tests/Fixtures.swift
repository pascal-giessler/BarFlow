import CoreGraphics
import Foundation
import ItemEngine
import Synchronization
@testable import Engine26

let laptop = MenuBarScreen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), notch: 771...956, barHeight: 33)
let editor = MenuBarApp(pid: 31, bundleID: "test.editor", name: "Editor")
let control = MenuBarApp(pid: 42, bundleID: "com.apple.controlcenter", name: "Control Centre")

func child(_ index: Int, x: CGFloat, y: CGFloat = 4, identifier: String? = nil,
           title: String? = nil) -> MenuBarChild {
    MenuBarChild(index: index, identifier: identifier, title: title, frame: CGRect(x: x, y: y, width: 24, height: 24))
}

func window(_ id: UInt32, x: CGFloat = 500, y: CGFloat = 0, layer: Int = 25,
            pid: pid_t = control.pid, onScreen: Bool = false) -> MenuBarWindow {
    MenuBarWindow(id: id, pid: pid, layer: layer, frame: CGRect(x: x, y: y, width: layer == 24 ? 1728 : 38,
                                                               height: 33), onScreen: onScreen)
}

func fixtureInput(_ apps: [MenuBarApp] = [editor], windows: [MenuBarWindow] = [], trusted: Bool = true) -> CatalogInput {
    CatalogInput(apps: apps, screens: [laptop], windows: windows, trusted: trusted)
}

final class FakeMenuBar: MenuBarSystem {
    enum Action: Equatable {
        case save, command(DragPhase, CGPoint), restore(CGPoint)
    }

    struct State {
        var actions: [Action] = []
        var slidingChildren: [[MenuBarApp: [MenuBarChild]]] = []
        var inputs = 0
        var trackedReads = 0
        var menuReads = 0
        var fits = 0
        var lengthRequests: [NearDividerLength] = []
        var dividers = DividerFrames(far: CGRect(x: -9999, y: 0, width: 10_000, height: 32),
                                     near: CGRect(x: 956, y: 0, width: 44, height: 32))
        var onDrop: (@Sendable (inout State) -> Void)?
        var onNearRequest: (@Sendable (inout State, NearDividerLength) -> Void)?
        var useSnapshotWindows = false
        var expandedDividers: DividerFrames?
        var farExpanded = true
        /// Whether a press aimed at a parked window from the landing point moves it. Off by
        /// default, so scripted drops keep exercising the shortened far divider.
        var acceptsDirectDrags = false
        var directDrag = false
        var farRequests: [Bool] = []
        var farLengths: [CGFloat] = []
        var requestedFarLength: CGFloat?
        var verifiedFixedLength = false
        var onFarLength: (@Sendable (inout State, CGFloat) -> Void)?
        /// What shortening or restoring the far divider does to the items (they slide on or off screen).
        var onFarChange: (@Sendable (inout State, Bool) -> Void)?

        var snapshot: CatalogInput
        var children: [MenuBarApp: [MenuBarChild]]
        var reads: [MenuBarApp: Int] = [:]
        var failures: Set<MenuBarApp> = []
        var menus: [MenuBarWindow] = []
        var pressed: [Int] = []
    }

    let state: Mutex<State>
    let lastRoute = Mutex<DragRoute?>(nil)
    let beforeRead: @Sendable () async -> Void
    let onPress: @Sendable (FakeMenuBar, MenuBarChild) -> Void

    init(_ snapshot: CatalogInput = fixtureInput(), children: [MenuBarApp: [MenuBarChild]] = [:],
         onPress: @escaping @Sendable (FakeMenuBar, MenuBarChild) -> Void = { _, _ in },
         beforeRead: @escaping @Sendable () async -> Void = {}) {
        state = Mutex(State(snapshot: snapshot, children: children))
        self.beforeRead = beforeRead
        self.onPress = onPress
    }

    func input() async -> CatalogInput {
        state.withLock { state in
            state.inputs += 1
            if !state.slidingChildren.isEmpty { state.children = state.slidingChildren.removeFirst() }
            let snapshot = state.snapshot
            guard state.onDrop != nil, !state.useSnapshotWindows else { return snapshot }
            // The window host and the AX owner can differ. Move both geometries on drop.
            let hosted = state.children.flatMap { app, records in
                records.map { child in
                    MenuBarWindow(id: UInt32(app.pid) * 256 + UInt32(child.index), pid: control.pid,
                                  layer: 25, frame: child.frame, onScreen: child.frame.midX >= 0)
                }
            }
            let dividers = state.dividers.windows
            if let match = snapshot.dividerWindows, dividers.count == 2 {
                return CatalogInput(apps: snapshot.apps, screens: snapshot.screens,
                                    windows: snapshot.windows + hosted + dividers, trusted: snapshot.trusted,
                                    dividerIDs: (dividers[0].id, dividers[1].id), dividerInset: match.inset)
            }
            return CatalogInput(apps: snapshot.apps, screens: snapshot.screens,
                                windows: snapshot.windows + hosted, trusted: snapshot.trusted)
        }
    }

    func windows(withIDs ids: [CGWindowID]) -> [MenuBarWindow] {
        state.withLock { state in
            state.trackedReads += 1
            let requested = Set(ids)
            return state.snapshot.sampledWindows.filter { requested.contains($0.id) }
        }
    }

    func hasAccessibility() -> Bool { state.withLock { $0.snapshot.trusted } }
    func menuWindows() -> [MenuBarWindow] {
        state.withLock {
            $0.menuReads += 1
            return $0.menus
        }
    }

    func children(of app: MenuBarApp) async -> [ReadChild]? {
        await beforeRead()
        let records = state.withLock { state -> [MenuBarChild]? in
            state.reads[app, default: 0] += 1
            return state.failures.contains(app) ? nil : state.children[app, default: []]
        }
        return records?.map { record in
            ReadChild(record: record) { [self] in
                state.withLock { $0.pressed.append(record.index) }
                onPress(self, record)
                return true
            }
        }
    }
}

extension FakeMenuBar: MenuBarDividers, MenuBarMouse, MenuBarCursor {
    func frames(fitting geometry: MenuBarGeometry, near request: NearDividerLength,
                sample: [MenuBarWindow]?) -> DividerFrames? {
        state.withLock {
            $0.fits += 1
            $0.lengthRequests.append(request)
            let onNearRequest = $0.onNearRequest
            onNearRequest?(&$0, request)
            return $0.dividers
        }
    }

    var farLength: CGFloat? {
        state.withLock { $0.requestedFarLength ?? $0.dividers.far.width }
    }

    func didVerifyFixedLength() {
        state.withLock { $0.verifiedFixedLength = true }
    }

    func setFar(length: CGFloat) -> Bool {
        state.withLock {
            guard ($0.requestedFarLength ?? $0.dividers.far.width) != length else { return false }
            let expanded = length != MacMenuBarDividers.gripLength
            $0.requestedFarLength = length
            $0.farLengths.append(length)
            $0.farExpanded = expanded
            $0.farRequests.append(expanded)
            if let onFarLength = $0.onFarLength {
                onFarLength(&$0, length)
            } else if let onFarChange = $0.onFarChange {
                onFarChange(&$0, expanded)
            } else if expanded, let saved = $0.expandedDividers {
                $0.dividers = saved
            } else if expanded, let match = $0.snapshot.dividerWindows, let ids = $0.snapshot.dividerIDs,
                      let original = $0.dividers.windows.first {
                let width = length + 2 * match.inset
                let frame = CGRect(x: match.far.maxX - width, y: match.far.minY,
                                   width: width, height: match.far.height)
                let far = MenuBarWindow(id: original.id, pid: original.pid, layer: 25, frame: frame, onScreen: true)
                let windows = [far, $0.dividers.windows[1]]
                $0.dividers = DividerFrames(far: frame.insetBy(dx: match.inset, dy: 0), near: $0.dividers.near,
                                            windows: windows)
                $0.snapshot = CatalogInput(apps: $0.snapshot.apps, screens: $0.snapshot.screens,
                                           windows: $0.snapshot.windows + windows, trusted: $0.snapshot.trusted,
                                           dividerIDs: ids, dividerInset: match.inset)
            } else if !expanded {
                // Shortening must expose an on-screen drop point.
                let saved = $0.dividers
                $0.expandedDividers = saved
                var windows = saved.windows
                let far = CGRect(x: 680, y: saved.far.minY, width: 24, height: saved.far.height)
                if let original = windows.first {
                    windows[0] = MenuBarWindow(id: original.id, pid: original.pid, layer: 25,
                                               frame: far.insetBy(dx: -8, dy: 0), onScreen: true)
                }
                $0.dividers = DividerFrames(far: far, near: saved.near, windows: windows)
            }
            return true
        }
    }

    func position() -> CGPoint? {
        state.withLock { $0.actions.append(.save) }
        return CGPoint(x: 50, y: 400)
    }

    func restore(_ point: CGPoint) { state.withLock { $0.actions.append(.restore(point)) } }

    func postCommand(_ phase: DragPhase, at point: CGPoint, route: DragRoute) -> Bool {
        guard !route.needsHostDelivery || route.sourceWindow != nil else { return false }
        lastRoute.withLock { $0 = route }
        state.withLock {
            $0.actions.append(.command(phase, point))
            // A direct drag presses on screen while aiming at a window parked off-screen.
            if phase == .down { $0.directDrag = (route.sourceWindow?.frame.maxX ?? 1) <= 0 && point.x > 0 }
            if phase == .up, !$0.directDrag || $0.acceptsDirectDrags {
                let onDrop = $0.onDrop
                onDrop?(&$0)
            }
        }
        return true
    }
}

extension Engine26 {
    init(system: FakeMenuBar, openTimeout: Duration = .milliseconds(1500), noMenuGrace: Duration = .seconds(1),
         fitStore: NotchFitStore? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.init(system: system, dividers: system, drag: MenuBarDrag(mouse: system, cursor: system, interval: .zero),
                  openTimeout: openTimeout, noMenuGrace: noMenuGrace, fitStore: fitStore, now: now)
    }
}

import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity

struct MenuBarApp: Hashable, Sendable {
    let pid: pid_t
    let bundleID: String
    let name: String
}

struct MenuBarChild: Sendable {
    let index: Int
    let identifier: String?
    let title: String?
    var frame: CGRect

    func isDivider(owner: pid_t, enginePID: pid_t) -> Bool {
        guard owner == enginePID else { return false }
        let names = [MacMenuBarDividers.nearName, MacMenuBarDividers.farName]
        return [identifier, title].compactMap { $0 }.contains(where: names.contains)
    }

    func key(for app: MenuBarApp) -> ItemKey {
        if app.bundleID.hasPrefix("com.apple."), let identifier, !identifier.isEmpty {
            return .system(identifier)
        }
        return .app(app.bundleID, index: index)
    }
}

struct ReadChild: Sendable {
    var record: MenuBarChild
    /// True when the app accepted the press. AXPress can also block until the menu closes.
    let press: @Sendable () -> Bool
}

struct MenuBarWindow: Hashable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let frame: CGRect
    let onScreen: Bool

    /// What a click on a status item opens: a menu, or a panel below the Menu bar. SwiftUI's
    /// window-style extras sit at the status level, 25, like the items themselves (Vorssaint,
    /// log 2026-12-17 17:19), so only their place tells them apart.
    var isOpenedByItem: Bool {
        onScreen && (layer >= 100 || (layer >= 25 && frame.minY >= 1))
    }
}

struct MenuBarScreen: Equatable, Sendable {
    let frame: CGRect
    let notch: ClosedRange<CGFloat>?
    let barHeight: CGFloat

    func geometry(children: [(ItemKey, CGRect)]) -> MenuBarGeometry {
        let controlCentre = ItemKey.system("com.apple.menuextra.controlcenter")
        let clock = ItemKey.system("com.apple.menuextra.clock")
        func leftEdge(_ key: ItemKey) -> CGFloat? {
            children.filter { id, bounds in
                id == key && frame.minX <= bounds.midX && bounds.midX < frame.maxX
                    && abs(bounds.minY - frame.minY) <= max(barHeight, bounds.height)
            }.map { $0.1.minX }.min()
        }
        return MenuBarGeometry(screenFrame: frame, notch: notch, menuBarHeight: barHeight,
                               fixedItemsMinX: leftEdge(controlCentre) ?? leftEdge(clock) ?? frame.maxX)
    }
}

extension CatalogInput {
    /// Drop points come from item windows, not AX frames: AX frames are inset from the window by
    /// a per-app amount and can overlap a neighbour (on 26.6.2 Claude's AX frame began 2 pt inside
    /// Teams'), so "left edge + 1" dropped onto the wrong item.
    func itemWindow(at frame: CGRect, excluding excluded: Set<CGWindowID>) -> MenuBarWindow? {
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        return windows.filter { window in
            window.layer == 25 && !excluded.contains(window.id) && window.frame.height >= 20
                && window.frame.contains(centre) && !screens.contains { $0.frame.width == window.frame.width }
        }.min { $0.frame.width < $1.frame.width }
    }

    func windowFrames(for frames: [ItemKey: CGRect], excluding excluded: Set<CGWindowID> = []) -> [ItemKey: CGRect] {
        frames.mapValues { itemWindow(at: $0, excluding: excluded)?.frame ?? $0 }
    }

    /// AX can still describe the resting row after a divider resize. Follow the window
    /// matched there by ID, even if a neighbour has already taken its old position.
    func pressFrame(for frame: CGRect, since resting: CatalogInput, excluding excluded: Set<CGWindowID>) -> CGRect? {
        guard let old = resting.itemWindow(at: frame, excluding: excluded) else {
            return itemWindow(at: frame, excluding: excluded)?.frame
        }
        return windows.first { $0.layer == 25 && $0.id == old.id && $0.pid == old.pid && !$0.frame.isEmpty }?.frame
    }
}

struct CatalogInput: Equatable, Sendable {
    let apps: [MenuBarApp]
    let screens: [MenuBarScreen]
    // Retain the actual sample, including both dividers, for the next backstop read.
    let sampledWindows: [MenuBarWindow]
    let dividerIDs: (far: CGWindowID, near: CGWindowID)?
    let windows: [MenuBarWindow]
    let trusted: Bool

    /// Real divider bounds sampled together with the other windows in this input.
    struct DividerWindows: Equatable, Sendable {
        let far: CGRect
        let near: CGRect
        let inset: CGFloat

        // Side follows the real windows. Parking uses the same button bounds as a drop.
        func buttons(on geometry: MenuBarGeometry) -> DividerFrames? {
            let screen = geometry.screenFrame
            guard screen.minX <= near.midX, near.midX < screen.maxX,
                  abs(near.minY - screen.minY) <= geometry.menuBarHeight + 2 else { return nil }
            return DividerFrames(far: far.insetBy(dx: inset, dy: 0), near: near.insetBy(dx: inset, dy: 0))
        }

        func side(of frame: CGRect, screens: [MenuBarScreen]) -> DividerSide? {
            guard far.maxX <= near.minX, frame.maxY > near.minY, frame.minY < near.maxY else { return nil }
            let centre = CGPoint(x: frame.midX, y: frame.midY)
            if let screen = screens.first(where: { $0.frame.contains(centre) }),
               !screen.frame.contains(CGPoint(x: near.midX, y: near.midY)) { return nil }
            if frame.midX < far.minX { return .offScreen }
            if frame.midX >= near.maxX { return .menuBar }
            if frame.midX >= far.maxX && frame.midX < near.minX { return .shelf }
            return nil
        }
    }

    let dividerWindows: DividerWindows?

    init(apps: [MenuBarApp], screens: [MenuBarScreen], windows: [MenuBarWindow], trusted: Bool,
         dividerIDs: (far: CGWindowID, near: CGWindowID)? = nil, dividerInset: CGFloat = 0) {
        sampledWindows = windows
        self.dividerIDs = dividerIDs
        self.apps = apps
        self.screens = screens
        self.trusted = trusted
        guard let dividerIDs else {
            self.windows = windows
            dividerWindows = nil
            return
        }
        self.windows = windows.filter { $0.id != dividerIDs.far && $0.id != dividerIDs.near }
        if let far = windows.first(where: { $0.id == dividerIDs.far }),
           let near = windows.first(where: { $0.id == dividerIDs.near }) {
            dividerWindows = DividerWindows(far: far.frame, near: near.frame, inset: dividerInset)
        } else {
            dividerWindows = nil
        }
    }

    func agrees(with edges: DividerFrames) -> Bool {
        // The separate measurement can precede the first matched input.
        guard let dividerWindows else { return true }
        return dividerWindows.far == edges.farWindow && dividerWindows.near == edges.nearWindow
    }

    /// Divider side alone is also true while a grip has brought the items
    /// back on screen. Check the whole item, allowing AX overlap only at
    /// the divider. A matched hosting window must clear both edges exactly.
    func isParkedOffScreen(_ item: MenuBarItem, behind far: CGRect, on geometry: MenuBarGeometry) -> Bool {
        let edge = leftmostX(on: geometry)
        guard item.zone == .offScreen, far.minX < edge, item.frame.maxX <= edge,
              item.frame.midX < far.minX, item.frame.maxX <= far.minX + NotchEdge.tolerance else { return false }
        guard let window = itemWindow(at: item.frame, excluding: []),
              abs(window.frame.midX - item.frame.midX) <= NotchEdge.tolerance else { return true }
        return window.frame.maxX <= far.minX
    }

    func hiddenItemsAreOffScreen(in catalog: ItemCatalog) -> Bool {
        guard let pair = dividerWindows, let geometry = catalog.geometry,
              pair.far.width >= FarDivider.length, pair.buttons(on: geometry) != nil else { return true }
        guard pair.far.minX < leftmostX(on: geometry) else { return false }
        return catalog.items.allSatisfy {
            $0.side != .offScreen || isParkedOffScreen($0, behind: pair.far, on: geometry)
        }
    }

    var itemWindows: [CGWindowID: MenuBarWindow] {
        Dictionary(uniqueKeysWithValues: windows.lazy.filter { $0.layer == 25 }.map { ($0.id, $0) })
    }

    // WindowServer and the workspace can return the same entries in a different order.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trusted == rhs.trusted && lhs.screens == rhs.screens && lhs.dividerWindows == rhs.dividerWindows
            && (lhs.windows == rhs.windows || Set(lhs.windows) == Set(rhs.windows))
            && (lhs.apps == rhs.apps || Set(lhs.apps) == Set(rhs.apps))
    }

    func hasSamePositions(as other: Self) -> Bool {
        dividerWindows == other.dividerWindows && itemWindows.mapValues(\.frame) == other.itemWindows.mapValues(\.frame)
    }

    func isMenuBarHidden(in geometry: MenuBarGeometry?, childFrames: [CGRect]) -> Bool {
        guard let geometry else { return false }
        let screen = geometry.screenFrame
        let bars = windows.filter {
            $0.layer == 24 && $0.frame.minX == screen.minX && $0.frame.width == screen.width
                && abs($0.frame.minY - screen.minY) <= $0.frame.height + 1
        }
        if !bars.isEmpty {
            return bars.allSatisfy { $0.frame.maxY <= screen.minY + 1 }
        }

        // If the window list omits the bar, its items slide above the same screen edge.
        let itemFrames = windows.filter { $0.layer == 25 }.map(\.frame) + childFrames
        let nearTop = itemFrames.filter {
            screen.minX <= $0.midX && $0.midX < screen.maxX
                && abs($0.minY - screen.minY) <= max(geometry.menuBarHeight, $0.height) + 2
        }
        return !nearTop.isEmpty && nearTop.allSatisfy { $0.maxY <= screen.minY + 1 }
    }

    private func zone(of frame: CGRect, in geometry: MenuBarGeometry) -> Zone {
        let zone = geometry.zone(of: frame)
        guard zone == .notchZone else { return zone }
        // Before the first divider match, or on another display, only the notch is known.
        let buttons = dividerWindows?.buttons(on: geometry)
        return NotchEdge.isParked(frame, dividers: buttons, notchEdge: geometry.notch?.upperBound)
            ? .notchZone : .visible
    }

    func catalog(records: [MenuBarApp: [MenuBarChild]], takenAt: Date)
        -> (catalog: ItemCatalog, owners: [ItemKey: MenuBarApp]) {
        let children = records.flatMap { app, records in
            records.filter { !$0.frame.isEmpty }.map { (key: $0.key(for: app), app: app, record: $0) }
        }
        let frames = children.map { ($0.key, $0.record.frame) }
        let geometries = screens.map { $0.geometry(children: frames) }
        let geometry = geometries.min { $0.widthRightOfNotch < $1.widthRightOfNotch }
        let hidden = isMenuBarHidden(in: geometry, childFrames: children.map { $0.record.frame })

        guard trusted else {
            let count = windows.filter { window in
                guard let geometry, window.layer == 25, !window.frame.isEmpty else { return false }
                return zone(of: window.frame, in: geometry) == .notchZone
            }.count
            return (ItemCatalog(items: [], takenAt: takenAt, menuBarHidden: hidden, geometry: geometry,
                               hasAccessibility: false, unnamedNotchZoneCount: count), [:])
        }
        // A bundle can run multiple processes. The public key identifies one item per bundle/index.
        var owners: [ItemKey: MenuBarApp] = [:]
        let items = children.sorted {
            ($0.record.frame.minX, $0.key.description, $0.app.pid) < ($1.record.frame.minX, $1.key.description, $1.app.pid)
        }.compactMap { key, app, child -> MenuBarItem? in
            guard owners[key] == nil else { return nil }
            owners[key] = app
            let zone = geometries.lazy.map { geometry -> Zone in
                var frame = child.frame
                // Auto-hide slides the whole row upward. Keep its horizontal parking
                // order available to the Arranger while the engine queues the batch.
                if hidden, frame.maxY <= geometry.screenFrame.minY + 1,
                   abs(frame.minY - geometry.screenFrame.minY) <= max(geometry.menuBarHeight, frame.height) + 2 {
                    frame.origin.y = geometry.screenFrame.minY
                }
                return self.zone(of: frame, in: geometry)
            }.first { $0 != .offScreen }
            var item = MenuBarItem(key: key, appName: app.name, title: child.title, frame: child.frame,
                                   zone: zone ?? .offScreen, side: dividerWindows?.side(of: child.frame, screens: screens))
            item.ownerPID = app.pid
            if let window = itemWindow(at: child.frame, excluding: []),
               abs(window.frame.midX - child.frame.midX) <= NotchEdge.tolerance {
                item.windowWidth = window.frame.width
            }
            return item
        }
        var catalog = ItemCatalog(items: items, takenAt: takenAt, menuBarHidden: hidden, geometry: geometry)
        if let geometry, dividerWindows?.buttons(on: geometry) != nil {
            catalog.farDividerMaxX = dividerWindows?.far.maxX
            catalog.nearDividerMinX = dividerWindows?.near.minX
        }
        return (catalog, owners)
    }
}

/// Control Centre hosts windows for other apps. Match the old bounds before
/// applying any deltas so a widening window cannot absorb its neighbour.
struct WindowChanges {
    var dirty: Set<MenuBarApp>
    private(set) var changedOwners = Set<MenuBarApp>()
    private(set) var resized: [MenuBarApp: [Int: CGRect]] = [:]

    init(apps: [MenuBarApp], cached: [MenuBarApp: [MenuBarChild]],
         previous: [CGWindowID: MenuBarWindow], current: [CGWindowID: MenuBarWindow]) {
        let running = Set(apps)
        dirty = running.subtracting(cached.keys)
        for id in Set(previous.keys).union(current.keys) where previous[id] != current[id] {
            let old = previous[id], new = current[id]
            let direct = apps.first { $0.pid == (old ?? new)?.pid && $0.bundleID != "com.apple.controlcenter" }
            var matches: [(MenuBarApp, MenuBarChild)] = []
            if let old {
                for (app, children) in cached where direct == nil || app == direct {
                    for child in children where !child.frame.isEmpty {
                        if old.frame.contains(CGPoint(x: child.frame.midX, y: child.frame.midY)) {
                            matches.append((app, child))
                        }
                    }
                }
            }

            // Preserve the AX insets and press target. A right-aligned item can
            // change both origin and width while its right edge stays fixed.
            if let old, let new, old.pid == new.pid, old.onScreen == new.onScreen,
               old.frame.minY == new.frame.minY, old.frame.height == new.frame.height,
               old.frame.width != new.frame.width, new.frame.width > 0,
               old.frame.minX == new.frame.minX || old.frame.maxX == new.frame.maxX,
               matches.count == 1, let (app, child) = matches.first, running.contains(app) {
                var frame = child.frame
                frame.origin.x += new.frame.minX - old.frame.minX
                frame.size.width += new.frame.width - old.frame.width
                if frame.size.width > 0 {
                    resized[app, default: [:]][child.index] = frame
                    changedOwners.insert(app)
                    continue
                }
            }

            var owners = Set(matches.map(\.0))
            if let direct { owners.insert(direct) }
            if owners.isEmpty { dirty = running }
            if let old, let new, old.pid != new.pid {
                if let owner = apps.first(where: { $0.pid == new.pid && $0.bundleID != "com.apple.controlcenter" }) {
                    owners.insert(owner)
                } else { dirty = running }
            }
            dirty.formUnion(owners)
            changedOwners.formUnion(owners)
        }
        dirty.formIntersection(running)
    }
}

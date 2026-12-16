import CoreGraphics
import Foundation
import ItemIdentity

/// Where an item physically sits right now. The engine owns this; the rest of the app only reads it.
public enum Zone: String, Sendable {
    /// In the visible part of the Menu bar.
    case visible
    /// Left of or under the notch. Opens in place, even when exposed on the left.
    /// The Arranger and final fit check the narrower, fully covered area.
    case notchZone
    /// Pushed past the screen edge. Must be moved back before it can open.
    case offScreen
}

/// An item's position relative to BarFlow's two Menu bar dividers.
public enum DividerSide: String, Sendable {
    case menuBar, shelf, offScreen
}

/// One **Menu bar item** as the engine last saw it.
public struct MenuBarItem: Identifiable, Hashable, Sendable {
    public var id: ItemKey { key }
    public let key: ItemKey
    /// The owning app's name, for the Shelf and search.
    public let appName: String
    /// Process that supplied the item. A relaunch can preserve both its key and its frame.
    package var ownerPID: Int32?
    /// AX title or description, when the app exposes one (most third-party items don't).
    public let title: String?
    /// Frame in global top-left coordinates.
    public let frame: CGRect
    /// Measured footprint including spacing, when the engine matched the hosting window.
    package var windowWidth: CGFloat?
    public let zone: Zone
    /// Available once the engine can locate both dividers on this Menu bar.
    public let side: DividerSide?
    /// The item's app is still running. A Bartop keeps entries for apps that aren't.
    public let isRunning: Bool

    public init(key: ItemKey, appName: String, title: String?, frame: CGRect, zone: Zone,
                side: DividerSide? = nil, isRunning: Bool = true) {
        self.key = key
        self.appName = appName
        self.title = title
        self.frame = frame
        self.zone = zone
        self.side = side
        self.isRunning = isRunning
    }

    public var isLocked: Bool { key.isLocked }
}

/// The Menu bar's shape on the display that decides what fits: the narrowest active Menu bar.
public struct MenuBarGeometry: Sendable, Equatable, Codable {
    /// Screen frame of that display, global top-left coordinates.
    public let screenFrame: CGRect
    /// The notch's x range, or nil on a display without one (the Island then drops from the top centre).
    public let notch: ClosedRange<CGFloat>?
    /// Menu bar height in points (33 on the build Mac).
    public let menuBarHeight: CGFloat
    /// Left edge of the fixed items (Control Centre, Clock). Items fit between the notch and this.
    public let fixedItemsMinX: CGFloat

    public init(screenFrame: CGRect, notch: ClosedRange<CGFloat>?, menuBarHeight: CGFloat, fixedItemsMinX: CGFloat) {
        self.screenFrame = screenFrame
        self.notch = notch
        self.menuBarHeight = menuBarHeight
        self.fixedItemsMinX = fixedItemsMinX
    }

    /// AX bounds can overlap the edge of a neighbouring window by a couple of points.
    package static let notchTolerance: CGFloat = 3

    /// Width available to items right of the notch (or right of the screen's left edge without one).
    public var widthRightOfNotch: CGFloat { fixedItemsMinX - (notch?.upperBound ?? screenFrame.minX) }

    /// Which zone a frame (global top-left coordinates) is in. Left of and under the notch is one zone,
    /// because items there open in place (build-start check 1).
    public func zone(of frame: CGRect) -> Zone {
        if frame.maxX <= screenFrame.minX || frame.minX >= screenFrame.maxX || frame.minY >= screenFrame.minY + menuBarHeight + 2 || frame.maxY <= screenFrame.minY {
            return .offScreen
        }
        if let notch, frame.minX < notch.upperBound { return .notchZone }
        return .visible
    }
}

/// A verified failure to fit the group between both notch edges on this Menu bar.
/// The keys stay on the Shelf. Their zone tells callers when parking has completed.
public struct NotchOverflow: Equatable, Sendable, Codable {
    public let gap: CGFloat
    public let keys: Set<ItemKey>
    public let menuBar: [ItemKey]

    public init(gap: CGFloat, keys: Set<ItemKey>, menuBar: [ItemKey]) {
        self.gap = gap
        self.keys = keys
        self.menuBar = menuBar
    }
}

/// The engine's last snapshot of every item, left to right.
///
/// It's published and cached: reading every app's items took about 2.6 s on the build Mac
/// (build-start check 7), so nothing may trigger a fresh read just to show the Shelf.
public struct ItemCatalog: Sendable, Equatable {
    public let items: [MenuBarItem]
    public let takenAt: Date
    /// The Menu bar is hidden (auto-hide or full screen); moves queue until it shows.
    public let menuBarHidden: Bool
    public let geometry: MenuBarGeometry?
    /// Without Accessibility the engine can't name items: 23 of 25 item windows belong to Control Centre
    ///. It still sees their windows, so it reports how many sit in the notch zone, for the
    /// first-launch Shelf ("4 items are hidden behind the notch"). `items` is then empty.
    public let hasAccessibility: Bool
    public let unnamedNotchZoneCount: Int
    /// The end of the far divider window on the measured display, when matched.
    package var farDividerMaxX: CGFloat?
    /// The start of the near divider window on the measured display, when matched. An off-screen
    /// item opened for its menu lands right-aligned against it.
    package var nearDividerMinX: CGFloat?
    public package(set) var notchOverflow: NotchOverflow?

    /// Items already parked behind the far divider for this overflow. During
    /// the move the report may also include items still waiting to go off-screen.
    public var parkedOffScreenOverflow: Set<ItemKey> {
        guard let notchOverflow else { return [] }
        return notchOverflow.keys.filter { self[$0]?.zone == .offScreen }
    }

    public init(items: [MenuBarItem], takenAt: Date = .now, menuBarHidden: Bool = false,
                geometry: MenuBarGeometry? = nil, hasAccessibility: Bool = true, unnamedNotchZoneCount: Int = 0,
                notchOverflow: NotchOverflow? = nil) {
        self.items = items
        self.takenAt = takenAt
        self.menuBarHidden = menuBarHidden
        self.geometry = geometry
        self.hasAccessibility = hasAccessibility
        self.unnamedNotchZoneCount = unnamedNotchZoneCount
        self.notchOverflow = notchOverflow
    }

    public static let empty = ItemCatalog(items: [], takenAt: .distantPast)

    public subscript(key: ItemKey) -> MenuBarItem? { items.first { $0.key == key } }
}

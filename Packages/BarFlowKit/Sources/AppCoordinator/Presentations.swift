import BartopStore
import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import Observation
import Shelf
import Switcher

@MainActor
protocol ShelfPresenting: AnyObject, Observable {
    var isVisible: Bool { get }
    var hoverTarget: (id: UUID, frame: CGRect)? { get }
    func dismissAfterHover()
    var peekKey: ItemKey? { get }
    var revealed: Set<ItemKey> { get set }
    var onShelfOpened: (() -> Void)? { get set }
    var watchedItems: Set<ItemKey> { get set }
    var onToggleWatching: ((ItemKey) -> Void)? { get set }
    var onOpen: (MenuBarItem) -> Void { get set }
    var onAllowAccessibility: () -> Void { get set }
    var onEdit: ((ItemKey, Placement, Int) -> Void)? { get set }
    var settings: ShelfSettings { get set }
    func updateEditor(_ editor: IslandEditor?)
    func update(_ catalog: ItemCatalog, menuBar: [ItemKey], shelf: [ItemKey], hidden: Set<ItemKey>,
                doesntFit: Set<ItemKey>, newItems: Set<ItemKey>)
    func show(on geometry: MenuBarGeometry)
    func showPeek(for item: MenuBarItem, on geometry: MenuBarGeometry)
    func showEditing(on geometry: MenuBarGeometry)
    func hide()
    func itemMenuDidClose()
    /// A moved item is parked again, or its hold ran out. Not called for failed opens.
    func itemOpenDidEnd(_ key: ItemKey)
}

extension ShelfPresenting {
    var hoverTarget: (id: UUID, frame: CGRect)? { nil }
    func dismissAfterHover() {}
}

extension ShelfController: ShelfPresenting {}

@MainActor
protocol SwitcherPresenting: AnyObject {
    func update(bartops: [Bartop], activeID: UUID?, itemImages: [ItemKey: CGImage])
    func handle(_ input: SwitcherSession.Input)
}

extension SwitcherController: SwitcherPresenting {}

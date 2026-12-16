import CoreGraphics
import Foundation
import ItemEngine
import ItemIdentity
import ItemImages
import Observation

/// Owns one Shelf. Feed the app's cached catalog into `update`; none of the opening paths
/// reads the Menu bar. Hover, icon and hotkey handlers can share this controller.
@MainActor @Observable
public final class ShelfController {
    private let model: ShelfModel
    private let window: any ShelfWindow
    private let peekClock: any PeekClock
    private var cancelPeekTimer: (() -> Void)?
    private var peekDeadline: ContinuousClock.Instant?
    private var peekRemaining: Duration = .zero
    public var onShelfOpened: (() -> Void)?
    public var revealed: Set<ItemKey> = [] {
        didSet { if revealed != oldValue && isVisible { render() } }
    }
    public var peekKey: ItemKey? {
        guard case .peek(let item) = model.content else { return nil }
        return item.key
    }
    private var lastGeometry: MenuBarGeometry?
    private var restoreAfterMenu = false
    /// The item whose menu hangs from the cover beside the notch.
    private var anchoredKey: ItemKey?
    private var menuBaseline: Set<CGWindowID>?
    private var presentationID = UUID()
    private var animation = IslandMotion.liquid

    package var hoverTarget: (id: UUID, frame: CGRect)? {
        guard isVisible, peekKey == nil, !settings.isPinned, !model.interaction.isEditing,
              !model.interaction.isSearching else { return nil }
        return (presentationID, window.hoverFrame)
    }

    package func dismissAfterHover() {
        guard hoverTarget != nil else { return }
        if let menuBaseline, !window.menuWindows().isSubset(of: menuBaseline) { return }
        hide()
    }

    /// Apply the move to the active Bartop, then supply the updated arrangement.
    public var onEdit: ((ItemKey, Placement, Int) -> Void)? {
        didSet {
            if onEdit == nil && model.editor == nil { model.interaction.endEditing() }
            if isVisible { render() }
        }
    }
    public var watchedItems: Set<ItemKey> = [] {
        didSet { if watchedItems != oldValue && isVisible { render() } }
    }
    public var onToggleWatching: ((ItemKey) -> Void)? {
        didSet { if isVisible { render() } }
    }
    public var onOpen: (MenuBarItem) -> Void
    public var onAllowAccessibility: () -> Void
    public var settings: ShelfSettings {
        didSet {
            if !settings.isPinned { restoreAfterMenu = false }
            if isVisible && peekKey == nil && oldValue.isPinned != settings.isPinned { window.setPinned(settings.isPinned) }
        }
    }

    public var isVisible: Bool { model.content != nil }

    public convenience init(catalog: ItemCatalog = .empty, shelfKeys: Set<ItemKey>? = nil,
                            imageProvider: any ItemImageProvider = AppIconProvider(),
                            settings: ShelfSettings = .init(),
                            onOpen: @escaping (MenuBarItem) -> Void,
                            onAllowAccessibility: @escaping () -> Void) {
        self.init(window: AppKitShelfWindow(), catalog: catalog, shelfKeys: shelfKeys,
                  imageProvider: imageProvider, settings: settings,
                  onOpen: onOpen, onAllowAccessibility: onAllowAccessibility)
    }

    init(window: any ShelfWindow, catalog: ItemCatalog, shelfKeys: Set<ItemKey>?,
         imageProvider: any ItemImageProvider, settings: ShelfSettings, peekClock: any PeekClock = ContinuousPeekClock(),
         onOpen: @escaping (MenuBarItem) -> Void, onAllowAccessibility: @escaping () -> Void) {
        self.peekClock = peekClock
        self.window = window
        self.lastGeometry = catalog.geometry
        self.model = ShelfModel(catalog: catalog, shelfKeys: shelfKeys, imageProvider: imageProvider)
        self.settings = settings
        self.onOpen = onOpen
        self.onAllowAccessibility = onAllowAccessibility
    }

    package func updateEditor(_ editor: IslandEditor?) {
        guard model.editor?.bartopID != editor?.bartopID || model.editor?.items != editor?.items else { return }
        model.editor = editor
        if editor == nil && onEdit == nil { model.interaction.endEditing() }
    }

    /// Supply the active Bartop's Shelf keys with each snapshot when placement is known.
    /// Without a Bartop, the running overflow items form the Shelf in catalog order.
    public func update(_ catalog: ItemCatalog, shelfKeys: Set<ItemKey>? = nil) {
        update(catalog, shelfKeys: shelfKeys, bartop: nil, newItems: [])
    }

    /// Supply the effective arrangement. Move indices refer to these displayed lists with
    /// the moving key removed. Hidden ignores the index. Unassigned newcomers appear on the Shelf.
    public func update(_ catalog: ItemCatalog, menuBar: [ItemKey], shelf: [ItemKey], hidden: Set<ItemKey>,
                       doesntFit: Set<ItemKey> = [], newItems: Set<ItemKey> = []) {
        update(catalog, shelfKeys: nil, bartop: BartopKeys(menuBar: menuBar, shelf: shelf, hidden: hidden,
                                                         doesntFit: doesntFit), newItems: newItems)
    }

    private func update(_ catalog: ItemCatalog, shelfKeys: Set<ItemKey>?, bartop: BartopKeys?,
                        newItems: Set<ItemKey>) {
        if let key = peekKey, catalog.menuBarHidden || !catalog.hasAccessibility || catalog[key]?.isRunning != true {
            hide()
        }
        let previousScreen = model.catalog.geometry?.screenFrame
        let previous = model.content
        model.update(catalog, shelfKeys: shelfKeys, bartop: bartop, newItems: newItems)
        // A pointer opening may be on a wider display than the one the catalog measures.
        let followsCatalog = !isVisible || lastGeometry?.screenFrame == catalog.geometry?.screenFrame
            || lastGeometry?.screenFrame == previousScreen
        let moved = followsCatalog && (catalog.geometry.map { $0 != lastGeometry } ?? false)
        if followsCatalog, let geometry = catalog.geometry { lastGeometry = geometry }
        if isVisible && (previous != model.content || moved) { render() }
    }

    public func show(on geometry: MenuBarGeometry) {
        endAnchor()
        if peekKey != nil { hide() }
        restoreAfterMenu = false
        if isVisible && geometry == lastGeometry { return }
        let wasVisible = isVisible
        if !wasVisible { animation = settings.openingAnimation }
        lastGeometry = geometry
        model.present()
        render()
        if !wasVisible {
            showWindow()
            onShelfOpened?()
        }
    }

    public func showPeek(for item: MenuBarItem, on geometry: MenuBarGeometry) {
        guard !isVisible else { return }
        restoreAfterMenu = false
        lastGeometry = geometry
        animation = settings.openingAnimation
        model.presentPeek(item)
        peekRemaining = .seconds(5)
        resumePeekTimer()
        render()
        showWindow()
    }

    private func showWindow() {
        presentationID = UUID()
        window.setPinned(peekKey == nil && settings.isPinned)
        window.show(dismiss: { [weak self] in self?.hide() }, escape: { [weak self] in
            guard let self, !model.interaction.escape() else { return }
            hide()
        }, spaceChanged: { [weak self] in
            guard let self, peekKey != nil || !settings.isPinned else { return }
            dismiss(immediately: true)
        })
    }

    private func setPeekHovered(_ hovered: Bool) {
        guard peekKey != nil else { return }
        if hovered, let deadline = peekDeadline {
            peekRemaining = max(.zero, peekClock.now.duration(to: deadline))
            cancelPeekTimer?()
            peekDeadline = nil
        } else if !hovered && peekDeadline == nil {
            resumePeekTimer()
        }
    }

    private func resumePeekTimer() {
        let deadline = peekClock.now.advanced(by: peekRemaining)
        peekDeadline = deadline
        cancelPeekTimer = peekClock.schedule(at: deadline) { [weak self] in self?.hide() }
    }

    /// Opens the Island straight in edit mode, where items move between the Menu bar, the Shelf
    /// and Hidden. Without an edit handler it opens for browsing.
    public func showEditing(on geometry: MenuBarGeometry) {
        if peekKey != nil { hide() }
        if model.editor != nil || onEdit != nil { model.interaction.beginEditing() }
        show(on: geometry)
    }

    public func hide() { dismiss(immediately: false) }

    /// Retire the interaction and its image requests synchronously. Opening a Menu bar
    /// item also needs the panel out of the way before invoking the engine.
    private func dismiss(immediately: Bool) {
        restoreAfterMenu = false
        guard isVisible else { return }
        cancelPeekTimer?()
        cancelPeekTimer = nil
        peekDeadline = nil
        menuBaseline = nil
        model.dismiss()
        if immediately { window.hideImmediately() } else { window.hide() }
    }

    /// Uses the latest catalog display, or the one supplied to `show(on:)`.
    public func toggle() {
        if isVisible && peekKey == nil { hide() }
        else if let geometry = lastGeometry { show(on: geometry) }
    }

    /// Call when the item's menu closes (or opening fails) to restore a pinned Shelf.
    /// An intervening explicit hide, including Mission Control, cancels restoration.
    public func itemMenuDidClose() {
        menuBaseline = nil
        endAnchor()
        if restoreAfterMenu, let geometry = lastGeometry { show(on: geometry) }
    }

    /// The opened item is parked again, or its hold ran out: retract the cover and restore a pinned Shelf.
    public func itemOpenDidEnd(_ key: ItemKey) {
        guard key == anchoredKey else { return }
        endAnchor()
        if restoreAfterMenu, let geometry = lastGeometry { show(on: geometry) }
    }

    func open(_ item: MenuBarItem) {
        if case .peek(let current) = model.content {
            guard item.key == current.key else { return }
            let covered = beginAnchor(for: current)
            dismiss(immediately: !covered)
            if !covered { onOpen(current) }
            return
        }
        guard case .items(let rows) = model.content, let place = rows.placement(of: item.key),
              let current = rows[place].first(where: { $0.key == item.key }) else { return }
        let covered = beginAnchor(for: current)
        if !settings.staysVisibleWhileMenuOpen {
            // A covered open lets the Island fold away; the panel turns click-through at once.
            dismiss(immediately: !covered)
            restoreAfterMenu = settings.isPinned
        } else {
            menuBaseline = window.menuWindows()
        }
        if !covered { onOpen(current) }
    }

    /// Covers the gap beside the notch, then opens: the engine moves the item only once the
    /// cover stands. False when the caller must open by itself.
    private func beginAnchor(for item: MenuBarItem) -> Bool {
        endAnchor()
        guard let geometry = lastGeometry,
              let anchor = MenuAnchor(item: item, catalog: model.catalog, geometry: geometry) else { return false }
        anchoredKey = item.key
        window.showAnchor(anchor, imageProvider: model.imageProvider) { [weak self] in self?.onOpen(item) }
        return true
    }

    private func endAnchor() {
        guard anchoredKey != nil else { return }
        anchoredKey = nil
        window.hideAnchor()
    }

    private func render() {
        guard let content = model.content, let images = model.images, let geometry = lastGeometry else { return }
        let view = IslandView(content: content, animation: animation, limit: ShelfLayout.contentLimit(on: geometry),
                              interaction: model.interaction, hasNotch: geometry.notch != nil, currentEditor: { [model] in model.editor },
                              imageProvider: images, onEdit: onEdit,
                              watchActions: ShelfWatchActions(watched: watchedItems, revealed: revealed, toggle: onToggleWatching),
                              peekHovered: { [weak self] in self?.setPeekHovered($0) },
                              close: { [weak self] in self?.hide() }, open: { [weak self] in self?.open($0) },
                              allow: { [weak self] in self?.onAllowAccessibility() },
                              deferAccessibility: { [weak self] in
                                  self?.model.deferAccessibility()
                                  self?.render()
                              })
        window.render(view, on: geometry)
    }

    isolated deinit { cancelPeekTimer?() }
}

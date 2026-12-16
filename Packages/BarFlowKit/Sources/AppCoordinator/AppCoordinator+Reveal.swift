import BartopStore
import ItemEngine
import ItemIdentity
import SettingsWindow

/// `changed` glows on the Shelf; `unseen` is the badge on BarFlow's icon. Opening the Shelf
/// clears the badge but keeps the glow (otherwise no one would ever see it, and with the icon
/// hidden the glow is the only signal). A glow ends when its item opens, or once the Shelf has
/// been opened again after the one that showed it.
struct RevealState {
    private(set) var changed: Set<ItemKey> = []
    private(set) var pendingPeek: ItemKey?
    private var unseen: Set<ItemKey> = []
    private var shown: Set<ItemKey> = []
    var badgeCount: Int { unseen.count }

    mutating func record(_ key: ItemKey, wantsPeek: Bool) {
        if wantsPeek && pendingPeek == nil {
            pendingPeek = key
        } else {
            changed.insert(key)
            unseen.insert(key)
            shown.remove(key)
        }
    }

    mutating func shelfOpened() {
        changed.subtract(shown)
        shown = changed
        unseen = []
    }

    mutating func takePeek() -> ItemKey? {
        defer { pendingPeek = nil }
        return pendingPeek
    }

    mutating func opened(_ key: ItemKey) {
        changed.remove(key)
        unseen.remove(key)
        shown.remove(key)
        if pendingPeek == key { pendingPeek = nil }
    }

    mutating func retain(watched: Set<ItemKey>) {
        changed.formIntersection(watched)
        unseen.formIntersection(watched)
        shown.formIntersection(watched)
        if let pendingPeek, !watched.contains(pendingPeek) { self.pendingPeek = nil }
    }
}

@MainActor
final class RevealPresentation {
    private let shelf: any ShelfPresenting
    private let menu: any MenuPresenting
    private var state = RevealState()
    private var catalog = ItemCatalog.empty
    private var watched: Set<ItemKey> = []
    private var preferences: RevealPreferences?

    init(shelf: any ShelfPresenting, menu: any MenuPresenting) {
        self.shelf = shelf
        self.menu = menu
        shelf.onShelfOpened = { [weak self] in self?.shelfOpened() }
    }

    func update(_ catalog: ItemCatalog) {
        self.catalog = catalog
        if let key = shelf.peekKey, catalog.menuBarHidden {
            shelf.hide()
            state.record(key, wantsPeek: true)
        }
        render()
    }

    func update(_ snapshot: BartopSnapshot, watched: Set<ItemKey>) {
        preferences = RevealPreferences(settings: snapshot.settings)
        self.watched = watched
        state.retain(watched: watched)
        if let key = shelf.peekKey, !watched.contains(key) { shelf.hide() }
        render()
    }

    func changed(_ key: ItemKey) {
        guard watched.contains(key) else { return }
        state.record(key, wantsPeek: preferences?.mode == .peek && !shelf.isVisible)
        render()
    }

    func opened(_ key: ItemKey) {
        state.opened(key)
        if shelf.peekKey == key { shelf.hide() }
        render()
    }

    private func shelfOpened() {
        state.shelfOpened()
        render()
    }

    func handleReopen(openSettings: () -> Void) -> Bool {
        guard preferences?.showsOwnIcon == false else { return false }
        openSettings()
        return true
    }

    func dismissPeek() {
        if shelf.peekKey != nil { shelf.hide() }
    }

    private func render() {
        let visible = !catalog.menuBarHidden && catalog.hasAccessibility
        if visible, let key = state.pendingPeek {
            if preferences?.mode != .peek || shelf.isVisible || catalog[key]?.isRunning != true {
                _ = state.takePeek()
                state.record(key, wantsPeek: false)
            } else if let geometry = catalog.geometry, let item = catalog[key] {
                _ = state.takePeek()
                shelf.showPeek(for: item, on: geometry)
            }
        }
        shelf.revealed = visible ? state.changed : []
        menu.updateIcon(isVisible: preferences?.showsOwnIcon ?? true, badgeCount: visible ? state.badgeCount : 0)
    }
}

extension AppCoordinator {
    /// Forward successful opens from any additional Menu bar item opening path.
    public func itemDidOpen(_ key: ItemKey) { reveal.opened(key) }

    func watchedItemChanged(_ key: ItemKey) {
        reveal.changed(key)
        onItemChanged?(key)
    }
}

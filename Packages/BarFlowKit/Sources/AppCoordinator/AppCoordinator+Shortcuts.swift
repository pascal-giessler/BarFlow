import BartopStore
import Foundation
import Switcher

extension AppCoordinator {
    public func bartopsForShortcuts() -> [(id: UUID, name: String)] {
        shortcutContext().snapshot?.settings.bartops.map { ($0.id, $0.name) } ?? []
    }

    /// The returned task finishes when the store has committed the selection.
    @discardableResult
    public func switchToBartop(id: UUID) throws -> Task<Void, any Error> {
        let context = shortcutContext()
        guard let snapshot = context.snapshot, let store = context.store else { throw ShortcutError.unavailable }
        guard snapshot.settings.bartops.contains(where: { $0.id == id }) else { throw ShortcutError.unknownBartop }
        return bartopActivations.submit(.bartop(id), to: store) { [weak self] in self?.flashShortcutPill($0) }
    }

    @discardableResult
    public func switchToNextBartop() -> Task<Void, any Error> {
        switchToAdjacentBartop(.next)
    }

    @discardableResult
    public func switchToPreviousBartop() -> Task<Void, any Error> {
        switchToAdjacentBartop(.previous)
    }

    private func switchToAdjacentBartop(_ selection: BartopSelection) -> Task<Void, any Error> {
        guard let store = shortcutContext().store else { return Task { throw ShortcutError.unavailable } }
        return bartopActivations.submit(selection, to: store) { [weak self] in self?.flashShortcutPill($0) }
    }

    public func toggleShelf() {
        toggleShortcutShelf()
    }
}

private enum ShortcutError: LocalizedError {
    case unavailable, unknownBartop

    var errorDescription: String? {
        switch self {
        case .unavailable: "Bartops are unavailable. Check Accessibility access in BarFlow and try again."
        case .unknownBartop: "This Bartop no longer exists. Choose another Bartop in Shortcuts."
        }
    }
}

enum BartopSelection: Equatable, Sendable {
    case bartop(UUID), next, previous
}

/// Manual and Shortcuts requests reach the store in the order the coordinator received them.
@MainActor
final class BartopActivations {
    private var last: Task<Void, any Error>?
    private var sequence = 0

    func select(_ number: Int, using switcher: (any SwitcherPresenting)?, settings: SettingsFile?,
                activate: (UUID) -> Void) {
        let pending = last
        switcher?.handle(.number(number))
        // The switcher flashes an already active Bartop without committing it. A switch
        // still in flight would overwrite that choice unless we enqueue it as well.
        if let pending, last == pending, let bartop = settings?.bartop(forShortcut: number) {
            activate(bartop.id)
        }
    }

    func submit(_ selection: BartopSelection, to store: BartopStore,
                onSelected: (@MainActor (UUID) -> Void)? = nil) -> Task<Void, any Error> {
        sequence += 1
        let request = Task { [last, sequence] in
            defer { if sequence == self.sequence { self.last = nil } }
            _ = await last?.result
            let id = try await store.activate(selection)
            if sequence == self.sequence { onSelected?(id) }
        }
        last = request
        return request
    }
}

private extension BartopStore {
    /// Resolve a relative switch against the committed Settings order in the same actor turn as the write.
    func activate(_ selection: BartopSelection) throws -> UUID {
        let id: UUID
        switch selection {
        case .bartop(let chosen):
            id = chosen
        case .next, .previous:
            let current = snapshot
            let bartops = current.settings.bartops
            guard let index = bartops.firstIndex(where: { $0.id == current.activeBartop.id }) else {
                throw ShortcutError.unavailable
            }
            let offset = selection == .next ? 1 : bartops.count - 1
            id = bartops[(index + offset) % bartops.count].id
        }
        do { try activate(id) }
        catch BartopStoreError.unknownBartop { throw ShortcutError.unknownBartop }
        return id
    }
}

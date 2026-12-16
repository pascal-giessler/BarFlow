import Foundation

/// A Bartop switcher interaction in Settings order. The caller supplies its clock's
/// instant with each input and sends a tick at `commitDeadline`, if one is set.
public struct SwitcherSession: Sendable {
    public enum Direction: Sendable {
        case previous, next
    }

    public enum Input: Sendable {
        /// True while both Control and Option are down. Losing either ends the hold.
        case modifiersChanged(held: Bool)
        case arrow(Direction)
        case number(Int)
        case swipe(Direction)
        /// A tap on the Island chip opens on the active Bartop.
        case chipOpened
        case chipSelected(UUID)
        case cardClicked(UUID)
        /// Notification that the caller has already switched (e.g. via Shortcuts).
        case automaticSwitch(UUID)
        case tick, escape
    }

    public enum Effect: Equatable, Sendable {
        case show(highlightedIndex: Int)
        case highlight(Int)
        case hide
        case commit(UUID)
        case cancel
        case flashNamePill(UUID)
    }

    private var ids: [UUID]
    public private(set) var activeID: UUID?
    public private(set) var highlightedIndex: Int?
    public private(set) var commitDeadline: ContinuousClock.Instant?
    private var modifiersHeld = false

    public init(bartopIDs: [UUID], activeID: UUID?) {
        ids = bartopIDs
        self.activeID = activeID.flatMap { bartopIDs.contains($0) ? $0 : nil } ?? bartopIDs.first
    }

    /// Renames and image refreshes preserve the interaction. A changed order or
    /// active Bartop cancels a pending choice before an index can refer to a different card.
    public mutating func update(bartopIDs: [UUID], activeID: UUID?) -> [Effect] {
        let updated = Self(bartopIDs: bartopIDs, activeID: activeID)
        guard ids != updated.ids || self.activeID != updated.activeID else { return [] }
        let effects = cancel()
        ids = updated.ids
        self.activeID = updated.activeID
        return effects
    }

    public mutating func handle(_ input: Input, at now: ContinuousClock.Instant) -> [Effect] {
        switch input {
        case .modifiersChanged(let held):
            guard modifiersHeld != held else { return [] }
            modifiersHeld = held
            commitDeadline = nil
            if !held, let highlightedIndex { return choose(ids[highlightedIndex]) }
        case .arrow(let direction):
            guard modifiersHeld else { return [] }
            return step(direction, at: now)
        case .swipe(let direction):
            return step(direction, at: now)
        case .chipOpened:
            if let index = currentIndex { return highlight(index, at: now) }
        case .chipSelected(let id):
            if let index = ids.firstIndex(of: id) { return highlight(index, at: now) }
        case .cardClicked(let id):
            if highlightedIndex != nil, ids.contains(id) { return choose(id) }
        case .number(let number):
            guard modifiersHeld, (1...9).contains(number), number <= ids.count else { return [] }
            let id = ids[number - 1]
            return choose(id) + [.flashNamePill(id)]
        case .automaticSwitch(let id):
            guard ids.contains(id) else { return [] }
            let effects = dismiss()
            activeID = id
            return effects + [.flashNamePill(id)]
        case .tick:
            if let commitDeadline, now >= commitDeadline, let highlightedIndex {
                return choose(ids[highlightedIndex])
            }
        case .escape:
            return cancel()
        }
        return []
    }

    private var currentIndex: Int? {
        highlightedIndex ?? activeID.flatMap { ids.firstIndex(of: $0) }
    }

    private mutating func step(_ direction: Direction, at now: ContinuousClock.Instant) -> [Effect] {
        guard let index = currentIndex else { return [] }
        let target = switch direction {
        case .next: (index + 1) % ids.count
        case .previous: index == 0 ? ids.count - 1 : index - 1
        }
        return highlight(target, at: now)
    }

    private mutating func highlight(_ index: Int, at now: ContinuousClock.Instant) -> [Effect] {
        let previous = highlightedIndex
        highlightedIndex = index
        commitDeadline = modifiersHeld ? nil : now.advanced(by: .milliseconds(700))
        guard let previous else { return [.show(highlightedIndex: index)] }
        return previous == index ? [] : [.highlight(index)]
    }

    private mutating func choose(_ id: UUID) -> [Effect] {
        let effects = dismiss()
        guard id != activeID else { return effects }
        activeID = id
        return effects + [.commit(id)]
    }

    private mutating func cancel() -> [Effect] {
        guard highlightedIndex != nil else { return [] }
        return dismiss() + [.cancel]
    }

    private mutating func dismiss() -> [Effect] {
        guard highlightedIndex != nil else { return [] }
        highlightedIndex = nil
        commitDeadline = nil
        return [.hide]
    }
}

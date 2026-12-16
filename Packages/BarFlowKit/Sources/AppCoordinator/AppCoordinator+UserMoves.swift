import AppShell
import BartopStore
import Foundation
import ItemEngine
import ItemIdentity
import OSLog

/// Owns the interval in which the physical Menu bar is the source of a Bartop edit.
@MainActor
final class UserMoves {
    typealias MakeObserver = @MainActor () throws -> any MenuBarDragObserving
    private let engine: any ItemEngine
    private let makeObserver: MakeObserver?
    private let invalidate: () -> Void
    var resumeApplying: (() -> Void)?

    private var observer: (any MenuBarDragObserving)?
    private var listening: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var dropTimeout: Task<Void, Never>?
    private var store: BartopStore?
    private var bartop: Bartop?
    private var catalog = ItemCatalog.empty
    private var drags: [UserDrag] = []
    private var droppedAt: Date?
    private enum SaveState { case idle, writing, waitingForSnapshot }
    private var saveState = SaveState.idle

    var isEditing: Bool { !drags.isEmpty || saveState != .idle }

    init(engine: any ItemEngine, makeObserver: MakeObserver?, invalidate: @escaping () -> Void) {
        self.engine = engine
        self.makeObserver = makeObserver
        self.invalidate = invalidate
    }

    func observe(_ value: ItemCatalog, enabled: Bool) {
        catalog = value
        guard enabled, let makeObserver else { stop(); return }
        if value.menuBarHidden { clearEdit() }
        guard observer == nil else { return }
        do {
            let observer = try makeObserver()
            self.observer = observer
            listening = Task { [weak self, events = observer.events] in
                for await event in events {
                    guard !Task.isCancelled else { return }
                    self?.receive(event)
                }
            }
        } catch { coordinatorLog.error("Listening for Menu bar drags: \(String(describing: error))") }
    }

    func received(_ snapshot: BartopSnapshot, in store: BartopStore?) async {
        let previous = bartop
        self.store = store
        bartop = snapshot.fileStatus == .writable ? snapshot.activeBartop : nil
        if previous?.id != bartop?.id { clearEdit() }
        // The coordinator reconciles this snapshot immediately after this call.
        await resumeIfPublished(refresh: false)
    }

    private func receive(_ event: MenuBarDragEvent) {
        guard bartop != nil, !catalog.menuBarHidden else { return }
        switch event {
        case .userDragBegan(let point):
            if saveState == .idle { cancelDropRead() }
            droppedAt = nil
            drags.append(UserDrag(point: point, before: catalog))
            invalidate()
        case .userDragEnded(let time):
            guard !drags.isEmpty else { return }
            droppedAt = time
            readAfterDrop()
        case .cancelled:
            guard !drags.isEmpty else { return }
            drags.removeLast()
            if drags.isEmpty { clearEdit(); resumeApplying?() }
            else { droppedAt = .now; readAfterDrop() }
        }
    }

    private func readAfterDrop() {
        guard let droppedAt, saveState == .idle else { return }
        cancelDropRead()
        let deadline = ContinuousClock.now + .seconds(max(0, 7 + droppedAt.timeIntervalSinceNow))
        dropTimeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearEdit()
            self?.resumeApplying?()
        }
        settling = Task { [weak self, engine] in
            let sample = await engine.refreshNow()
            guard !Task.isCancelled, let self, ContinuousClock.now < deadline, sample.takenAt >= droppedAt else { return }
            guard sample.hasAccessibility, !sample.menuBarHidden else {
                clearEdit()
                resumeApplying?()
                return
            }
            dropTimeout?.cancel()
            await save(using: sample)
        }
    }

    private func save(using sample: ItemCatalog) async {
        guard let bartop, let store, !drags.isEmpty else { return }
        let moved = Set(drags.compactMap { $0.movedKey(in: sample) })
        droppedAt = nil
        drags.removeAll()
        saveState = .writing
        do {
            try await store.recordUserMoves(moved, catalog: sample, in: bartop.id)
        } catch { coordinatorLog.error("Saving a Menu bar drag: \(String(describing: error))") }
        saveState = .waitingForSnapshot
        await resumeIfPublished(refresh: true)
    }

    /// The store and catalog streams arrive independently. Hold the applier until the
    /// coordinator sees the committed Bartop, including any intervening switch or external edit.
    private func resumeIfPublished(refresh: Bool) async {
        guard let store, saveState == .waitingForSnapshot else { return }
        let latest = await store.snapshot
        guard saveState == .waitingForSnapshot, bartop == (latest.fileStatus == .writable ? latest.activeBartop : nil) else { return }
        saveState = .idle
        if drags.isEmpty {
            if refresh { resumeApplying?() }
        } else if droppedAt != nil {
            readAfterDrop()
        }
    }

    private func cancelDropRead() {
        dropTimeout?.cancel()
        dropTimeout = nil
        settling?.cancel()
        settling = nil
    }

    private func clearEdit() {
        cancelDropRead()
        drags.removeAll()
        droppedAt = nil
    }

    func stop() {
        clearEdit()
        listening?.cancel()
        listening = nil
        observer?.stop()
        observer = nil
    }
}

private extension MenuBarItem {
    var isInMenuBar: Bool { side.map { $0 == .menuBar } ?? (zone == .visible) }
}

private struct UserDrag {
    let point: CGPoint
    let before: ItemCatalog

    func movedKey(in after: ItemCatalog) -> ItemKey? {
        let old = before.items.filter(\.isRunning)
        let new = after.items.filter(\.isRunning)
        let oldBar = old.filter(\.isInMenuBar).map(\.key)
        let newBar = new.filter(\.isInMenuBar).map(\.key)
        let shared = Set(oldBar).intersection(newBar)
        let from = oldBar.filter(shared.contains)
        let to = newBar.filter(shared.contains)
        func changed(_ key: ItemKey) -> Bool {
            guard !key.isLocked, let a = before[key], let b = after[key], a.isRunning, b.isRunning else { return false }
            if a.isInMenuBar != b.isInMenuBar { return true }
            guard let i = from.firstIndex(of: key), let j = to.firstIndex(of: key) else { return false }
            return Set(from[..<i]) != Set(to[..<j])
        }
        if let item = old.first(where: { $0.frame.contains(point) }) {
            return changed(item.key) ? item.key : nil
        }
        if let geometry = before.geometry, geometry.screenFrame.contains(point) {
            // AX frames can be vertically inset. A press at the screen edge still belongs
            // to the item below it. A press in another app's menus has no item to edit.
            let item = old.first {
                $0.frame.minX <= point.x && point.x < $0.frame.maxX
                    && abs($0.frame.midY - point.y) < geometry.menuBarHeight
            }
            return item.flatMap { changed($0.key) ? $0.key : nil }
        }
        // AX may give us the item's frame on a different display. Infer a single insertion
        // only when the surviving items explain the drop without other changes.
        let crossings = old.map(\.key).filter { !shared.contains($0) && changed($0) }
        if crossings.count == 1 { return crossings[0] }
        guard crossings.isEmpty, from != to else { return nil }
        return from.first { key in
            !key.isLocked && from.filter { $0 != key } == to.filter { $0 != key }
        }
    }
}

private extension BartopStore {
    /// Compare and edit on the store actor so a Bartop switch cannot retarget a late drop.
    func recordUserMoves(_ keys: Set<ItemKey>, catalog: ItemCatalog, in bartopID: UUID) throws {
        guard !Task.isCancelled, snapshot.activeBartop.id == bartopID, !keys.isEmpty else { return }
        let items = catalog.items.filter(\.isRunning)
        for item in items where keys.contains(item.key) && !item.isInMenuBar {
            if !snapshot.activeBartop.shelf.contains(item.key) { try move(item.key, to: .shelf) }
        }
        let visible = items.filter(\.isInMenuBar).map(\.key)
        let present = Set(visible)
        // Place the right neighbour first when two quick drags share a settling window.
        for (index, key) in visible.enumerated().reversed() where keys.contains(key) {
            let row = snapshot.activeBartop.menuBar.filter(present.contains)
            let right = visible.dropFirst(index + 1).first(where: row.contains)
            let others = row.filter { $0 != key }
            let target = right.flatMap { others.firstIndex(of: $0) } ?? others.count
            if row.firstIndex(of: key) != target { try move(key, to: .menuBar, at: target, present: present) }
        }
    }
}

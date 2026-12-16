import BartopStore
import Foundation
import Observation

enum BartopDetailChange {
    case name(String), icon(String)
}

extension BartopStore {
    /// The public name/icon setters target the active Bartop. Import a modified in-memory
    /// snapshot for an inactive row so editing never publishes an intermediate activation.
    func editDetails(of id: UUID, change: BartopDetailChange, documents: any SettingsDocuments) throws {
        let current = snapshot
        guard current.fileStatus == .writable else { throw BartopStoreError.readOnly(current.fileStatus) }
        var file = current.settings
        guard let index = file.bartops.firstIndex(where: { $0.id == id }) else {
            throw BartopStoreError.unknownBartop(id)
        }
        switch change {
        case .name(let name):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != file.bartops[index].name else { return }
            if current.activeBartop.id == id { try renameActive(to: trimmed); return }
            file.bartops[index].name = trimmed
        case .icon(let icon):
            guard file.bartops[index].icon != icon else { return }
            if current.activeBartop.id == id { try setActiveIcon(icon); return }
            file.bartops[index].icon = icon
        }
        try documents.withImportFile(file.encoded()) { try importSettings(from: $0) }
    }

    func createCopy() throws {
        try create(name: "New Bartop", icon: snapshot.activeBartop.icon)
    }

    func moveBartop(_ id: UUID, before next: UUID?) throws {
        let others = snapshot.settings.bartops.filter { $0.id != id }
        let index: Int
        if let next {
            guard next != id, let destination = others.firstIndex(where: { $0.id == next }) else { return }
            index = destination
        } else {
            index = others.count
        }
        try reorder(id, to: index)
    }
}

@MainActor @Observable
final class BartopsSettingsModel {
    let store: BartopStore
    let documents: any SettingsDocuments
    var pendingDeletion: Bartop?

    init(store: BartopStore, documents: any SettingsDocuments) {
        self.store = store
        self.documents = documents
    }

    func edit(_ id: UUID, _ change: BartopDetailChange) async throws {
        try await store.editDetails(of: id, change: change, documents: documents)
    }

    func add() async throws { try await store.createCopy() }

    func move(_ from: IndexSet, to offset: Int, in rows: [Bartop]) async throws {
        // The list has no multi-selection. Resolve the visible drop edge by identity.
        guard from.count == 1, let index = from.first, rows.indices.contains(index),
              (0...rows.count).contains(offset), index != offset, index + 1 != offset else { return }
        try await store.moveBartop(rows[index].id, before: offset < rows.count ? rows[offset].id : nil)
    }

    func requestDeletion(_ row: Bartop, count: Int) {
        if count > 1 { pendingDeletion = row }
    }

    func confirmDeletion(_ id: UUID) async throws {
        try await store.delete(id)
    }
}

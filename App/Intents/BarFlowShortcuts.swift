import AppCoordinator
import AppIntents
import Foundation

@MainActor
enum BarFlowShortcuts {
    static weak var coordinator: AppCoordinator?

    static func runningCoordinator() throws -> AppCoordinator {
        guard let coordinator else { throw BarFlowNotRunning() }
        return coordinator
    }

    private struct BarFlowNotRunning: LocalizedError {
        var errorDescription: String? { "BarFlow isn’t running. Open BarFlow, then run this shortcut again." }
    }
}

struct BartopEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Bartop"
    static let defaultQuery = BartopQuery()

    let id: UUID
    let name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct BartopQuery: EntityQuery {
    @MainActor
    func suggestedEntities() async throws -> [BartopEntity] {
        try BarFlowShortcuts.runningCoordinator().bartopsForShortcuts().map {
            BartopEntity(id: $0.id, name: $0.name)
        }
    }

    func entities(for identifiers: [UUID]) async throws -> [BartopEntity] {
        let bartops = try await suggestedEntities()
        let byID = Dictionary(uniqueKeysWithValues: bartops.map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }
}

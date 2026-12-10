import Foundation
import NeoAnkiCore

public struct DeckBuilderDescriptor: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let systemImage: String

    public init(id: String, title: String, subtitle: String, systemImage: String) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
    }
}

public struct DeckBuilderDeckOption: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

public struct DeckBuilderHostContext: Sendable, Equatable {
    public let rootDecks: [DeckBuilderDeckOption]

    public init(rootDecks: [DeckBuilderDeckOption]) {
        self.rootDecks = rootDecks
    }
}

/// A validated native creation and its stable operation identity. Retain this
/// value while recovering an uncertain result; generating again is a new action.
public struct GeneratedDeckCreation: Sendable {
    public let prepared: PreparedGeneratedDeck
    public let parentDeckID: UUID
    public let command: NativeCommandContext
    public init(prepared: PreparedGeneratedDeck, parentDeckID: UUID) {
        self.prepared = prepared; self.parentDeckID = parentDeckID
        command = NativeCommandContext(operation: "create-generated-deck",
            input: Data((prepared.contentHash + ":" + parentDeckID.uuidString).utf8),
            expectedCount: prepared.itemCount)
    }
    public static func preparing(_ operation: @escaping @Sendable () throws -> Self) async throws -> Self {
        let worker = Task.detached(priority: .userInitiated, operation: operation)
        return try await withTaskCancellationHandler {
            let result = try await worker.value
            try Task.checkCancellation()
            return result
        } onCancel: { worker.cancel() }
    }
}

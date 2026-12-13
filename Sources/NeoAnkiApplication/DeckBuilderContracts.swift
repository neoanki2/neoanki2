import Foundation
import NeoAnkiCore
import Observation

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

/// The form a text-based deck builder edits: a destination root deck, the
/// work's author and title, and its source text. Poem and prose builders share it.
public struct DeckBuilderTextInput: Sendable, Equatable {
    public var destinationDeckID: UUID?
    public var author: String
    public var title: String
    public var text: String

    public init(
        destinationDeckID: UUID? = nil,
        author: String = "",
        title: String = "",
        text: String = ""
    ) {
        self.destinationDeckID = destinationDeckID
        self.author = author
        self.title = title
        self.text = text
    }

    /// Whether the user has entered anything worth protecting from dismissal.
    public var hasDraft: Bool { !title.isEmpty || !author.isEmpty || !text.isEmpty }
}

/// Prepares a builder's deck off the main actor and hands the host one stable
/// creation per content and destination.
///
/// Generating the same content for the same parent again reuses the pending
/// creation, so its command identity lets the host recover an uncertain earlier
/// attempt instead of creating a duplicate. Changed content or a different
/// parent is a new action with a new identity.
@MainActor @Observable
public final class GeneratedDeckCreationController {
    public private(set) var isGenerating = false
    @ObservationIgnored private var pending: GeneratedDeckCreation?
    @ObservationIgnored private var task: Task<Void, Never>?

    public init() {}

    /// Returns the pending creation when `creation` matches it; otherwise keeps `creation`.
    public func stabilize(_ creation: GeneratedDeckCreation) -> GeneratedDeckCreation {
        if let pending, pending.prepared.contentHash == creation.prepared.contentHash,
           pending.parentDeckID == creation.parentDeckID { return pending }
        pending = creation
        return creation
    }

    /// Prepares in the background. A result is delivered only while `isCurrent`
    /// still holds (the input has not changed); cancellation discards it.
    public func generate(
        prepare: @escaping @Sendable () throws -> GeneratedDeckCreation,
        isCurrent: @escaping @MainActor () -> Bool,
        onPrepared: @escaping @MainActor (GeneratedDeckCreation) -> Void,
        onError: @escaping @MainActor (any Error) -> Void
    ) {
        guard !isGenerating else { return }
        isGenerating = true
        task = Task {
            defer { isGenerating = false }
            do {
                let creation = try await GeneratedDeckCreation.preparing(prepare)
                guard isCurrent() else { return }
                onPrepared(stabilize(creation))
            } catch is CancellationError {
                // Dismissal cancels detached validation and discards its result.
            } catch { onError(error) }
        }
    }

    public func cancel() { task?.cancel() }
}

import Foundation

public enum VocabularyBatchError: Error, Equatable, LocalizedError, Sendable {
    case knownWordsChanged

    public var errorDescription: String? {
        "Some selected words are now known or ignored. Find words again to refresh the list."
    }
}

public enum VocabularyBatchDestination: Codable, Equatable, Sendable {
    case newDeck(name: String)
    case existingDeck(UUID)

    public func deckID(for batchID: UUID) -> UUID {
        switch self {
        case .newDeck: batchID
        case let .existingDeck(id): id
        }
    }
}

public struct VocabularyBatchExample: Codable, Equatable, Sendable {
    public let draft: VocabularySetDraft
    public let itemSource: ItemSource?
    public let cloze: Bool

    public init(draft: VocabularySetDraft, itemSource: ItemSource? = nil, cloze: Bool) {
        self.draft = draft
        self.itemSource = itemSource
        self.cloze = cloze
    }
}

public struct VocabularyBatchWord: Codable, Equatable, Sendable {
    /// The source occurrence comes first, followed by any optional examples.
    public let examples: [VocabularyBatchExample]

    public init(examples: [VocabularyBatchExample]) { self.examples = examples }
}

public struct VocabularyBatchRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let destination: VocabularyBatchDestination
    public let words: [VocabularyBatchWord]

    public init(id: UUID = UUID(), destination: VocabularyBatchDestination, words: [VocabularyBatchWord]) {
        self.id = id
        self.destination = destination
        self.words = words
    }

    public var deckID: UUID { destination.deckID(for: id) }
}

import Foundation

/// A language the learner studies and the language they want its meanings in, such as
/// Japanese → English. Pairs are set once in Known Words → Languages, sync between devices,
/// and are used wherever a learning language needs a meaning language: Add Word in Known
/// Words, and Chrome Reading Mode through the local API (`GET /v1/language-pairs`). Each
/// learning language has at most one pair.
public struct LanguagePair: Codable, Sendable, Hashable, Identifiable {
    /// The language being learned, as a lowercase BCP 47 tag such as `ja` or `pt-br`.
    public let learningLanguage: String
    /// The language meanings are shown in, as a lowercase BCP 47 tag.
    public let meaningLanguage: String

    public var id: String { learningLanguage }

    /// Lowercases and trims both tags and writes `_` as `-`, so `pt_BR` and `pt-br` are one language.
    public init(learningLanguage: String, meaningLanguage: String) {
        self.learningLanguage = Self.normalized(learningLanguage)
        self.meaningLanguage = Self.normalized(meaningLanguage)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            learningLanguage: try container.decode(String.self, forKey: .learningLanguage),
            meaningLanguage: try container.decode(String.self, forKey: .meaningLanguage)
        )
    }

    /// The most pairs a library keeps; far more than anyone studies at once.
    public static let maximumCount = 50

    public static func normalized(_ tag: String) -> String {
        tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// A tag of 2–8 letters, optionally followed by `-` subtags of 1–8 letters or digits.
    public static func isValidTag(_ tag: String) -> Bool {
        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...8).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return false }
        return parts.dropFirst().allSatisfy { part in
            (1...8).contains(part.count) && part.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber) }
        }
    }

    /// Pairs as they are stored: valid tags only, one pair per learning language (the first
    /// wins), in the given order, at most `maximumCount`. Throws for an invalid tag.
    public static func validated(_ pairs: [LanguagePair]) throws -> [LanguagePair] {
        var seen = Set<String>()
        var result: [LanguagePair] = []
        for pair in pairs {
            guard isValidTag(pair.learningLanguage), isValidTag(pair.meaningLanguage) else {
                throw LanguagePairError.invalidLanguage(pair.isValidLearningTag ? pair.meaningLanguage : pair.learningLanguage)
            }
            guard seen.insert(pair.learningLanguage).inserted else { continue }
            result.append(pair)
        }
        guard result.count <= maximumCount else { throw LanguagePairError.tooMany }
        return result
    }

    /// The meaning language paired with `learningLanguage`, matching a regional tag such as
    /// `pt-br` to a `pt` pair when there is no exact one.
    public static func meaningLanguage(for learningLanguage: String, in pairs: [LanguagePair]) -> String? {
        let tag = normalized(learningLanguage)
        if let exact = pairs.first(where: { $0.learningLanguage == tag }) { return exact.meaningLanguage }
        let primary = VocabularyTerm.primaryLanguage(tag)
        guard !primary.isEmpty else { return nil }
        return pairs.first { $0.learningLanguage == primary }?.meaningLanguage
    }

    private var isValidLearningTag: Bool { Self.isValidTag(learningLanguage) }
}

public enum LanguagePairError: Error, LocalizedError, Equatable {
    case invalidLanguage(String)
    case tooMany

    public var errorDescription: String? {
        switch self {
        case let .invalidLanguage(tag): "“\(tag)” is not a language code."
        case .tooMany: "Keep at most \(LanguagePair.maximumCount) language pairs."
        }
    }
}

/// One edit of the language pairs. Edits never change once made; they sync between devices
/// with Known Words, and the latest edit wins on every device.
public struct LanguagePairsChange: Codable, Sendable, Equatable {
    public let id: UUID
    public let pairs: [LanguagePair]
    public let changedAt: Date

    public init(id: UUID = UUID(), pairs: [LanguagePair], changedAt: Date = .now) {
        self.id = id
        self.pairs = pairs
        self.changedAt = changedAt
    }

    /// Whether this edit replaces `other`. The later edit wins; the id breaks a tie so every
    /// device settles on the same pairs.
    public func supersedes(_ other: LanguagePairsChange?) -> Bool {
        guard let other else { return true }
        return (changedAt, id.uuidString) > (other.changedAt, other.id.uuidString)
    }
}

public extension ItemStore {
    static let languagePairsMetadataKey = "language_pairs"
    /// The id of the stored edit that iCloud already has, whether this device sent it or received it.
    static let languagePairsSyncedMetadataKey = "language_pairs_synced"

    /// The library's language pairs, in the order the learner set them. An unreadable stored
    /// value reads as no pairs.
    func languagePairs() async throws -> [LanguagePair] {
        try await languagePairsChange()?.pairs ?? []
    }

    /// The edit that set the current pairs, or nil if pairs were never set.
    func languagePairsChange() async throws -> LanguagePairsChange? {
        guard let stored = try await database.metadataValue(forKey: Self.languagePairsMetadataKey),
              let change = try? JSONDecoder().decode(LanguagePairsChange.self, from: Data(stored.utf8)),
              let pairs = try? LanguagePair.validated(change.pairs) else { return nil }
        return LanguagePairsChange(id: change.id, pairs: pairs, changedAt: change.changedAt)
    }

    /// Replace the pairs with a new edit, which syncs to the learner's other devices.
    @discardableResult
    func setLanguagePairs(_ pairs: [LanguagePair], now: Date = .now) async throws -> LanguagePairsChange {
        let valid = try LanguagePair.validated(pairs)
        // An edit made here must win over the one it replaces even if this clock runs behind.
        let changedAt = max(now, (try await languagePairsChange()?.changedAt ?? .distantPast).addingTimeInterval(0.001))
        let change = LanguagePairsChange(pairs: valid, changedAt: changedAt)
        try await database.storeLanguagePairsChange(try Self.encodedLanguagePairs(change), synced: nil)
        return change
    }

    /// The current edit while iCloud does not have it yet.
    func unsyncedLanguagePairsChange() async throws -> LanguagePairsChange? {
        guard let change = try await languagePairsChange() else { return nil }
        let synced = try await database.metadataValue(forKey: Self.languagePairsSyncedMetadataKey)
        return synced == change.id.uuidString ? nil : change
    }

    /// Record that iCloud has the edit `id`. A newer local edit stays unsynced.
    func markLanguagePairsChangeSynced(_ id: UUID) async throws {
        try await database.setMetadataValue(id.uuidString, forKey: Self.languagePairsSyncedMetadataKey)
    }

    /// Adopt the latest of `changes` received from another device if it is newer than the
    /// stored edit. Invalid pairs are skipped. Returns whether the pairs changed.
    @discardableResult
    func mergeLanguagePairsChanges(_ changes: [LanguagePairsChange]) async throws -> Bool {
        var latest = try await languagePairsChange()
        var adopted: LanguagePairsChange?
        for change in changes {
            guard let pairs = try? LanguagePair.validated(change.pairs) else { continue }
            let candidate = LanguagePairsChange(id: change.id, pairs: pairs, changedAt: change.changedAt)
            if candidate.supersedes(latest) { latest = candidate; adopted = candidate }
        }
        guard let adopted else { return false }
        try await database.storeLanguagePairsChange(try Self.encodedLanguagePairs(adopted), synced: adopted.id.uuidString)
        return true
    }

    private static func encodedLanguagePairs(_ change: LanguagePairsChange) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(change), as: UTF8.self)
    }
}

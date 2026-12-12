import Foundation

/// A language the learner studies and the language they want its meanings in, such as
/// Japanese → English. Pairs are set once in Settings and used wherever a learning language
/// needs a meaning language: Add Word in Known Words, and Chrome Reading Mode through the
/// local API (`GET /v1/language-pairs`). Each learning language has at most one pair.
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
        let primary = tag.split(separator: "-").first.map(String.init) ?? tag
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

public extension ItemStore {
    static let languagePairsMetadataKey = "language_pairs"

    /// The library's language pairs, in the order the learner set them. Kept in this
    /// library on this device; an unreadable stored value reads as no pairs.
    func languagePairs() async throws -> [LanguagePair] {
        guard let stored = try await database.metadataValue(forKey: Self.languagePairsMetadataKey),
              let pairs = try? JSONDecoder().decode([LanguagePair].self, from: Data(stored.utf8)),
              let valid = try? LanguagePair.validated(pairs) else { return [] }
        return valid
    }

    func setLanguagePairs(_ pairs: [LanguagePair]) async throws {
        let valid = try LanguagePair.validated(pairs)
        let data = try JSONEncoder().encode(valid)
        try await database.setMetadataValue(String(decoding: data, as: UTF8.self), forKey: Self.languagePairsMetadataKey)
    }
}

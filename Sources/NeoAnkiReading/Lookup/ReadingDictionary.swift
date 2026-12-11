import Foundation
import NeoAnkiVocabularyKit

/// A dictionary Reading Mode looks words up in: an installed vocabulary pack, searched in place.
public protocol ReadingDictionary: Sendable {
    var id: String { get }
    var languages: [String] { get }
    var capabilities: Set<VocabularyCapability> { get }
    /// The pack's exact-lookup entries for `query` (headwords and listed forms, any case), in
    /// `language` when one is given.
    func exactEntries(for query: String, language: String?) async throws -> [LexicalEntry]
    /// The dictionary forms the pack resolves each word to, keyed by the word as given; words it
    /// does not contain are left out.
    func dictionaryForms(of words: [String], language: String) async throws -> [String: [String]]
}

extension ReadingDictionary {
    func covers(_ language: String) -> Bool {
        let primary = LookupText.primaryCode(language)
        return languages.contains { LookupText.primaryCode($0) == primary }
    }
}

/// An installed `.neovocab` pack as a Reading Mode dictionary.
///
/// The Chrome companion asked the local API for at most 20 exact entries, which the pack sorts
/// alphabetically before it truncates, so a word with many entries could lose the one it needed
/// (am: be). Here the pack is asked for up to `exactLimit` entries, 500 by default, the most a
/// search returns.
public struct VocabularyPackReadingDictionary: ReadingDictionary {
    public let pack: VocabularyPack
    public let exactLimit: Int

    public init(pack: VocabularyPack, exactLimit: Int = 500) {
        self.pack = pack
        self.exactLimit = exactLimit
    }

    public var id: String { pack.manifest.id }
    public var languages: [String] { pack.manifest.languages }
    public var capabilities: Set<VocabularyCapability> { pack.manifest.capabilities }

    public func exactEntries(for query: String, language: String?) async throws -> [LexicalEntry] {
        try await pack.search(query: query, mode: .exact, limit: exactLimit, language: language)
    }

    public func dictionaryForms(of words: [String], language: String) async throws -> [String: [String]] {
        var forms: [String: [String]] = [:]
        for start in stride(from: 0, to: words.count, by: VocabularyPack.maximumResolvedWords) {
            let chunk = Array(words[start ..< min(words.count, start + VocabularyPack.maximumResolvedWords)])
            forms.merge(try await pack.resolveDictionaryForms(of: chunk, language: language)) { first, _ in first }
        }
        return forms
    }
}

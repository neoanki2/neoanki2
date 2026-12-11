import Foundation
import NeoAnkiCore

/// The learner's Known Words in one language, by match key: what `GET /v1/known-words/snapshot`
/// reports and Reading Mode highlights with.
public struct ReadingKnownWords: Equatable, Sendable {
    public var language: String
    /// Combined state of each spelling, by match key.
    public var expressions: [String: VocabularyReadingState]
    /// Combined state of each dictionary form, by match key.
    public var lemmas: [String: VocabularyReadingState]

    public init(language: String, expressions: [String: VocabularyReadingState] = [:], lemmas: [String: VocabularyReadingState] = [:]) {
        self.language = language
        self.expressions = expressions
        self.lemmas = lemmas
    }

    public init(_ snapshot: VocabularySnapshot) {
        self.init(language: snapshot.language, expressions: snapshot.expressions, lemmas: snapshot.lemmas)
    }

    private func state(ofKey key: String) -> VocabularyReadingState {
        lemmas[key] ?? expressions[key] ?? .unassessed
    }

    /// The state of a word in text, given the dictionary forms a pack resolves it to
    /// (reading-model.js `stateFor`, which extends `VocabularySnapshot.state(of:lemmas:)`).
    /// Every pack form must be known or ignored, which keeps ambiguous forms unassessed, except in
    /// Japanese, where the first of the ranked forms decides. In English, a regular inflection of
    /// a known (or learning) word is known (or learning) too.
    public func state(of text: String, forms candidates: [String] = []) -> VocabularyReadingState {
        let key = ReadingText.matchKey(text, language: language)
        if let own = expressions[key] { return own }
        let ranked = candidates.map { state(ofKey: ReadingText.matchKey($0, language: language)) }
        let states = Set(ranked)
        let primary = ReadingText.primaryLanguage(language)
        // Japanese packs list a word's dictionary forms best first (ある: 有る, then 或る): the word
        // reads as its first form unless another form is marked not known.
        if primary == "ja", let first = ranked.first, [.known, .ignored, .learning].contains(first), !states.contains(.unfamiliar) {
            return first
        }
        if !states.isEmpty, states.allSatisfy({ $0 == .known || $0 == .ignored }) {
            return states.contains(.known) ? .known : .ignored
        }
        if states.contains(.learning) { return .learning }
        if primary != "en" || states.contains(.unfamiliar) { return .unassessed }
        // An English form a pack lists under several entries (said: the adjective and "say") is
        // known when any of them is known and none is marked not known.
        if states.contains(.known) { return .known }
        let bases = Set(EnglishMorphology.bases(key).map(state(ofKey:)))
        return bases.contains(.known) ? .known : bases.contains(.learning) ? .learning : .unassessed
    }
}

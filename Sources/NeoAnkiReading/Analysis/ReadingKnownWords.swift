import Foundation
import NeoAnkiCore

/// How Reading Mode shows one word: its Known Words state, and whether the vocabulary that decides
/// that state has cards (reviewed or not). A learning word always has cards.
public struct ReadingWordStatus: Equatable, Sendable {
    public var state: VocabularyReadingState
    public var cards: Bool

    public init(state: VocabularyReadingState, cards: Bool = false) {
        self.state = state
        self.cards = cards || state == .learning
    }
}

/// The learner's Known Words in one language, by match key: what `GET /v1/known-words/snapshot`
/// reports and Reading Mode highlights with.
public struct ReadingKnownWords: Equatable, Sendable {
    public var language: String
    /// Combined state of each spelling, by match key.
    public var expressions: [String: VocabularyReadingState]
    /// Combined state of each dictionary form, by match key.
    public var lemmas: [String: VocabularyReadingState]
    /// Spellings with cards, by match key.
    public var expressionsWithCards: Set<String>
    /// Dictionary forms with cards under any of their forms, by match key.
    public var lemmasWithCards: Set<String>

    public init(language: String, expressions: [String: VocabularyReadingState] = [:], lemmas: [String: VocabularyReadingState] = [:],
                expressionsWithCards: Set<String> = [], lemmasWithCards: Set<String> = []) {
        self.language = language
        self.expressions = expressions
        self.lemmas = lemmas
        self.expressionsWithCards = expressionsWithCards
        self.lemmasWithCards = lemmasWithCards
    }

    public init(_ snapshot: VocabularySnapshot) {
        self.init(language: snapshot.language, expressions: snapshot.expressions, lemmas: snapshot.lemmas,
                  expressionsWithCards: snapshot.expressionsWithCards, lemmasWithCards: snapshot.lemmasWithCards)
    }

    /// A dictionary form's state and cards, else those of the spelling with that key.
    private func status(ofKey key: String) -> ReadingWordStatus {
        if let state = lemmas[key] { return ReadingWordStatus(state: state, cards: lemmasWithCards.contains(key)) }
        if let state = expressions[key] { return ReadingWordStatus(state: state, cards: expressionsWithCards.contains(key)) }
        return ReadingWordStatus(state: .unassessed)
    }

    /// The state of a word in text, given the dictionary forms a pack resolves it to
    /// (reading-model.js `stateFor`, which extends `VocabularySnapshot.state(of:lemmas:)`).
    public func state(of text: String, forms candidates: [String] = []) -> VocabularyReadingState {
        status(of: text, forms: candidates).state
    }

    /// The state of a word in text, and whether it has cards, by the same rules: `cards` comes from
    /// the spelling or dictionary forms that decide the state. Every pack form must be known or
    /// ignored, which keeps ambiguous forms unassessed, except in Japanese, where the first of the
    /// ranked forms decides. In English, a regular inflection of a known (or learning) word is known
    /// (or learning) too. A word that reads as unassessed has no cards: a form that is only marked
    /// not known, or only has cards not yet reviewed, does not decide an inflected word's state.
    public func status(of text: String, forms candidates: [String] = []) -> ReadingWordStatus {
        let key = ReadingText.matchKey(text, language: language)
        if let own = expressions[key] { return ReadingWordStatus(state: own, cards: expressionsWithCards.contains(key)) }
        let ranked = candidates.map { status(ofKey: ReadingText.matchKey($0, language: language)) }
        let states = Set(ranked.map(\.state))
        // The result `state`, with cards when a form in that state has them.
        func deciding(_ state: VocabularyReadingState, among forms: [ReadingWordStatus]) -> ReadingWordStatus {
            ReadingWordStatus(state: state, cards: forms.contains { $0.state == state && $0.cards })
        }
        let primary = ReadingText.primaryLanguage(language)
        // Japanese packs list a word's dictionary forms best first (ある: 有る, then 或る): the word
        // reads as its first form unless another form is marked not known.
        if primary == "ja", let first = ranked.first, [.known, .ignored, .learning].contains(first.state), !states.contains(.unfamiliar) {
            return first
        }
        if !states.isEmpty, states.allSatisfy({ $0 == .known || $0 == .ignored }) {
            return deciding(states.contains(.known) ? .known : .ignored, among: ranked)
        }
        if states.contains(.learning) { return deciding(.learning, among: ranked) }
        if primary != "en" || states.contains(.unfamiliar) { return ReadingWordStatus(state: .unassessed) }
        // An English form a pack lists under several entries (said: the adjective and "say") is
        // known when any of them is known and none is marked not known.
        if states.contains(.known) { return deciding(.known, among: ranked) }
        let bases = EnglishMorphology.bases(key).map(status(ofKey:))
        for state in [VocabularyReadingState.known, .learning] where bases.contains(where: { $0.state == state }) {
            return deciding(state, among: bases)
        }
        return ReadingWordStatus(state: .unassessed)
    }
}

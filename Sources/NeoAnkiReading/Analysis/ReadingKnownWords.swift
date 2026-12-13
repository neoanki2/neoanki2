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
    /// Unfamiliar spellings that only have cards not yet reviewed, with no not-known judgment.
    public var expressionsUnfamiliarFromCards: Set<String>
    /// Unfamiliar dictionary forms that only have cards not yet reviewed, with no not-known judgment.
    public var lemmasUnfamiliarFromCards: Set<String>

    public init(language: String, expressions: [String: VocabularyReadingState] = [:], lemmas: [String: VocabularyReadingState] = [:],
                expressionsWithCards: Set<String> = [], lemmasWithCards: Set<String> = [],
                expressionsUnfamiliarFromCards: Set<String> = [], lemmasUnfamiliarFromCards: Set<String> = []) {
        self.language = language
        self.expressions = expressions
        self.lemmas = lemmas
        self.expressionsWithCards = expressionsWithCards
        self.lemmasWithCards = lemmasWithCards
        self.expressionsUnfamiliarFromCards = expressionsUnfamiliarFromCards
        self.lemmasUnfamiliarFromCards = lemmasUnfamiliarFromCards
    }

    public init(_ snapshot: VocabularySnapshot) {
        self.init(language: snapshot.language, expressions: snapshot.expressions, lemmas: snapshot.lemmas,
                  expressionsWithCards: snapshot.expressionsWithCards, lemmasWithCards: snapshot.lemmasWithCards,
                  expressionsUnfamiliarFromCards: snapshot.expressionsUnfamiliarFromCards,
                  lemmasUnfamiliarFromCards: snapshot.lemmasUnfamiliarFromCards)
    }

    /// A dictionary form's state and cards, else those of the spelling with that key, as a form
    /// that decides another word: one unfamiliar only from cards not yet reviewed is not marked not
    /// known, so it reads as unassessed (keeping its cards).
    private func status(ofKey key: String) -> ReadingWordStatus {
        if let state = lemmas[key] {
            return ReadingWordStatus(state: lemmasUnfamiliarFromCards.contains(key) ? .unassessed : state,
                                     cards: lemmasWithCards.contains(key))
        }
        if let state = expressions[key] {
            return ReadingWordStatus(state: expressionsUnfamiliarFromCards.contains(key) ? .unassessed : state,
                                     cards: expressionsWithCards.contains(key))
        }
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
    /// (or learning) too.
    ///
    /// The word's own spelling decides first, except when it is unfamiliar only because it has cards
    /// not yet reviewed (spoke, mined as the noun): then a known or learning dictionary form (speak)
    /// decides, and otherwise it stays unfamiliar. A not-known judgment always decides. A form that
    /// is only marked not known, or only has cards not yet reviewed, does not make an inflected word
    /// known or learning; an unassessed word has cards when the forms that would decide it have them
    /// (ran, with cards for run), which never changes its state.
    public func status(of text: String, forms candidates: [String] = []) -> ReadingWordStatus {
        let key = ReadingText.matchKey(text, language: language)
        guard let own = expressions[key] else { return status(of: key, decidedBy: candidates) }
        let cards = expressionsWithCards.contains(key)
        if expressionsUnfamiliarFromCards.contains(key) {
            let forms = status(of: key, decidedBy: candidates)
            if forms.state == .known || forms.state == .learning { return ReadingWordStatus(state: forms.state, cards: cards) }
        }
        return ReadingWordStatus(state: own, cards: cards)
    }

    /// The state of the word with match key `key` from its dictionary forms alone.
    private func status(of key: String, decidedBy candidates: [String]) -> ReadingWordStatus {
        let ranked = candidates.map { status(ofKey: ReadingText.matchKey($0, language: language)) }
        let states = Set(ranked.map(\.state))
        // The result `state`, with cards when a form in that state has them.
        func deciding(_ state: VocabularyReadingState, among forms: [ReadingWordStatus]) -> ReadingWordStatus {
            ReadingWordStatus(state: state, cards: forms.contains { $0.state == state && $0.cards })
        }
        // Unassessed, with cards when every form that would decide the word has them.
        func unassessed(_ forms: [ReadingWordStatus]) -> ReadingWordStatus {
            ReadingWordStatus(state: .unassessed, cards: !forms.isEmpty && forms.allSatisfy(\.cards))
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
        if primary == "ja" { return unassessed(Array(ranked.prefix(1))) }
        if primary != "en" || states.contains(.unfamiliar) { return unassessed(ranked) }
        // An English form a pack lists under several entries (said: the adjective and "say") is
        // known when any of them is known and none is marked not known.
        if states.contains(.known) { return deciding(.known, among: ranked) }
        let bases = EnglishMorphology.bases(key).map(status(ofKey:))
        for state in [VocabularyReadingState.known, .learning] where bases.contains(where: { $0.state == state }) {
            return deciding(state, among: bases)
        }
        // Without a deciding pack form, a regular inflection has the cards of any of its bases.
        return ranked.isEmpty ? ReadingWordStatus(state: .unassessed, cards: bases.contains(where: \.cards)) : unassessed(ranked)
    }
}

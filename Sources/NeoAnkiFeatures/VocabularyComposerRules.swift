import CryptoKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// The rules of the Add Word composer: which languages it starts with, how the word is found in
/// the sentence, the draft its cards are made from, and what a changed word clears. The view owns
/// the state and applies these results; none of them reads settings or touches storage.
public enum VocabularyComposerRules {
    // MARK: Languages

    /// The learning languages Add Word offers: the paired ones from Known Words → Languages, or,
    /// with no pairs, the languages that already have words in Known Words. With neither, the
    /// picker offers every language.
    public static func learningLanguageChoices(pairs: [LanguagePair], knownWordLanguages: [String]) -> [String] {
        pairs.isEmpty ? knownWordLanguages : pairs.map(\.learningLanguage)
    }

    /// The learning language Add Word opens with when none was given: the last one used when it is
    /// paired, else the first pair; with no pairs, the last one used, else the first offered.
    public static func initialLearningLanguage(pairs: [LanguagePair], knownWordLanguages: [String],
                                               lastUsed: String) -> String {
        let paired = pairs.map(\.learningLanguage)
        if !paired.isEmpty { return paired.contains(lastUsed) ? lastUsed : paired[0] }
        let offered = learningLanguageChoices(pairs: pairs, knownWordLanguages: knownWordLanguages)
        return lastUsed.isEmpty ? offered.first ?? "" : lastUsed
    }

    /// The meaning language Add Word opens with when none was given. Known Words → Languages decides
    /// first; then the last meaning language used here; then the learning language itself, or the
    /// system language when there is no learning language yet.
    public static func initialMeaningLanguage(learningLanguage: String, pairs: [LanguagePair], lastUsed: String,
                                              systemLanguage: String) -> String {
        LanguagePair.meaningLanguage(for: learningLanguage, in: pairs)
            ?? (lastUsed.isEmpty ? (learningLanguage.isEmpty ? systemLanguage : learningLanguage) : lastUsed)
    }

    /// The system's language code, the meaning language of last resort.
    public static var systemLanguage: String { Locale.current.language.languageCode?.identifier ?? "en" }

    /// The meaning language after the learning language changes, or nil to keep it. A meaning
    /// already entered keeps its language. Otherwise the new language's pair decides; without one,
    /// and with no meaning language used before, the meaning language follows the learning language
    /// unless the learner chose another.
    public static func meaningLanguage(changingLanguageFrom previous: String, to next: String, meaning: String,
                                       meaningLanguage: String, pairs: [LanguagePair], lastUsed: String) -> String? {
        guard meaning.isEmpty else { return nil }
        if let paired = LanguagePair.meaningLanguage(for: next, in: pairs) { return paired }
        if lastUsed.isEmpty, !next.isEmpty, previous.isEmpty || meaningLanguage == previous { return next }
        return nil
    }

    // MARK: The word in its sentence

    /// What locating the word in the sentence depends on. The composer locates again whenever it changes.
    public struct PlacementInput: Equatable, Sendable {
        public let word: String, sentence: String, language: String, exactForm: String, forms: [String]

        public init(word: String, sentence: String, language: String, exactForm: String, forms: [String]) {
            self.word = word; self.sentence = sentence; self.language = language
            self.exactForm = exactForm; self.forms = forms
        }
    }

    public static func hasSentence(_ sentence: String) -> Bool {
        !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The sentence the cards use. Without one, the word or phrase stands alone, which suits set
    /// phrases that are sentences by themselves (ごちそうさまでした, Thank you).
    public static func cardSentence(sentence: String, word: String) -> String {
        hasSentence(sentence) ? sentence : word
    }

    /// The spellings a dictionary meaning lists for the word: its lemma, then its forms. None without a meaning.
    public static func forms(of meaning: VocabularyExampleLookup.Meaning?) -> [String] {
        meaning.map { [$0.lemma] + $0.forms } ?? []
    }

    /// Where the sentence uses the word. A typed form is searched for instead of the word, and is
    /// what the sentence writes even when it is also the word itself.
    public static func placement(for input: PlacementInput,
                                 packForms: [String: [String]]) -> VocabularySentenceForms.Placement? {
        let typed = input.exactForm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            return VocabularySentenceForms.locate(input.word, in: input.sentence, language: input.language,
                                                  forms: input.forms, dictionaryForms: packForms)
        }
        guard let found = VocabularySentenceForms.locate(typed, in: input.sentence, language: input.language,
                                                         dictionaryForms: packForms) else { return nil }
        return .init(sentenceForm: found.sentenceForm ?? typed, occurrence: found.occurrence,
                     count: found.count, display: found.display)
    }

    /// The form field appears only when it matters: there is a sentence, and either a form is typed,
    /// the word was not found, or the sentence writes it another way.
    public static func showsFormField(sentence: String, exactForm: String, word: String,
                                      placement: VocabularySentenceForms.Placement?) -> Bool {
        guard hasSentence(sentence) else { return false }
        guard exactForm.isEmpty, let placement else { return true }
        return VocabularyTerm.normalized(placement.display) != VocabularyTerm.normalized(word)
    }

    // MARK: The cards' draft

    /// The word or phrase as entered: the set is about *take off*, even when its sentence says
    /// "took … off". A chosen dictionary meaning supplies the lemma, and the sense when the
    /// dictionary had several to choose from; otherwise the draft's own sense and lemma carry over
    /// while the term is still the draft's.
    public static func term(word: String, language: String, draftTerm: VocabularyTerm,
                            selectedMeaning: VocabularyExampleLookup.Meaning?, meaningChoiceCount: Int) -> VocabularyTerm {
        let sameTerm = language == draftTerm.language
            && VocabularyTerm.normalized(word) == VocabularyTerm.normalized(draftTerm.expression)
        return .init(language: language, expression: word,
                     sense: selectedMeaning.flatMap { meaningChoiceCount > 1 ? $0.text : nil }
                        ?? (sameTerm ? draftTerm.sense : nil),
                     lemma: selectedMeaning?.lemma ?? (sameTerm ? draftTerm.lemma : nil))
    }

    /// The draft the cards would be made from: the composer's draft with the term, the card
    /// sentence, and where the sentence uses the word. Production sentences are never set here.
    public static func candidate(draft: VocabularySetDraft, term: VocabularyTerm, sentence: String,
                                 placement: VocabularySentenceForms.Placement?) -> VocabularySetDraft {
        var candidate = draft
        candidate.term = term
        candidate.sentence = sentence
        candidate.sentenceForm = placement?.sentenceForm
        candidate.occurrence = placement?.occurrence ?? 0
        candidate.productionSentence = nil
        candidate.productionForm = nil
        candidate.productionOccurrence = nil
        return candidate
    }

    /// The meaning checked before one is entered, so the preview reports only sentence problems.
    public static let placeholderMeaning = "…"

    /// The cards' preview, or why the sentence cannot make them; nil without a word or language.
    /// An empty meaning is checked as `placeholderMeaning`, and a meaning language that is not a
    /// language code as the learning language.
    public static func preview(of candidate: VocabularySetDraft, word: String, language: String,
                               cloze: Bool) -> Result<VocabularySetPreview, Error>? {
        guard !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !language.isEmpty else { return nil }
        var checked = candidate
        if checked.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { checked.meaning = placeholderMeaning }
        if !VocabularyTerm.isLanguageCode(checked.meaningLanguage) { checked.meaningLanguage = language }
        return Result { try VocabularySet.preview(checked, cloze: cloze) }
    }

    /// The meaning's first example that uses the word and makes valid cards, using the example's
    /// own form when it records one.
    public static func firstUsableExample(for meaning: VocabularyExampleLookup.Meaning, word: String, language: String,
                                          meaningLanguage: String, packForms: [String: [String]],
                                          cloze: Bool) -> VocabularyExampleLookup.Example? {
        meaning.examples.first { example in
            let input = PlacementInput(word: word, sentence: example.sentence, language: language,
                                       exactForm: example.form ?? "", forms: forms(of: meaning))
            guard let found = placement(for: input, packForms: packForms) else { return false }
            let candidate = VocabularySetDraft(term: .init(language: language, expression: word),
                meaning: meaning.text, meaningLanguage: meaningLanguage, sentence: example.sentence,
                occurrence: found.occurrence, sentenceForm: found.sentenceForm)
            return (try? VocabularySet.preview(candidate, cloze: cloze)) != nil
        }
    }

    // MARK: Editing

    /// What a changed word clears. Typing a new word over an example found for the previous one
    /// clears the typed form and, while it is unedited, that example. Entering the first word, or
    /// returning to the word the example was found for, clears nothing.
    public struct WordChangeReset: Equatable, Sendable {
        public let clearsForm: Bool
        /// Clears the sentence and its source.
        public let clearsSourcedSentence: Bool

        public static let none = Self(clearsForm: false, clearsSourcedSentence: false)

        public init(clearsForm: Bool, clearsSourcedSentence: Bool) {
            self.clearsForm = clearsForm; self.clearsSourcedSentence = clearsSourcedSentence
        }
    }

    public static func reset(changingWordFrom previous: String, to next: String, sourcedWord: String?,
                             sentence: String, sourcedSentence: String?) -> WordChangeReset {
        guard sourcedWord != next, !previous.isEmpty else { return .none }
        return .init(clearsForm: true, clearsSourcedSentence: sentence == sourcedSentence)
    }

    // MARK: Drafts from the original context authoring flow

    /// The file name of an unfinished draft from the original context authoring flow, or nil when
    /// the composer opened with a word of its own. A blank composer reads the general draft; one
    /// opened from an editor draft reads the draft saved for that word and deck.
    public static func legacyDraftFileName(word: String, editorDraft: VocabularySetDraft?) -> String? {
        guard word.isEmpty || word == editorDraft?.term.expression else { return nil }
        guard let seed = editorDraft, !word.isEmpty else { return "draft.json" }
        let key = "\(seed.term.expression)||\(seed.deckID?.uuidString ?? "")"
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return "draft-\(digest).json"
    }

    /// An unfinished draft as the original context authoring flow saved it.
    public struct LegacyContextDraft: Decodable, Sendable {
        public let target: ContextTarget
        public let sourceSentence: String
        public let deckID: UUID?
        public let examples: [ContextExample]
        public let groupID: UUID
    }

    /// What the composer fills in from a legacy draft.
    public struct LegacyDraftRestoration: Equatable, Sendable {
        /// A selected example, applied as a sentence with a source.
        public struct Example: Equatable, Sendable {
            public let sentence: String
            public let form: String?
            public let source: String
        }

        public let word: String
        public let language: String
        /// The draft's deck, when it is still one of the composer's decks.
        public let deckID: UUID?
        /// The selected example; without one, `sentence` is restored as typed.
        public let example: Example?
        public let sentence: String
        public let meaning: String
        /// Set to the learning language when a meaning is restored; nil keeps the current one.
        public let meaningLanguage: String?
    }

    /// The draft's word, deck, meaning, and its first selected example that needs no meaning check,
    /// or nil for a draft without a word.
    public static func restoration(of saved: LegacyContextDraft, deckIDs: Set<UUID>) -> LegacyDraftRestoration? {
        let word = saved.target.expression, language = saved.target.language
        guard !word.isEmpty else { return nil }
        let deckID = saved.deckID.flatMap { deckIDs.contains($0) ? $0 : nil }
        let example: LegacyDraftRestoration.Example?
        let sentence: String
        let meaning: String
        if let selected = saved.examples.first(where: { $0.isSelected && !$0.needsMeaningCheck }) {
            let form = VocabularySentenceForms.locate(word, in: selected.sentence, language: language,
                                                      forms: saved.target.forms)?.sentenceForm
            let source = [selected.provenance.sourceName, selected.provenance.attribution, selected.provenance.sourceURL]
                .compactMap { $0 }.joined(separator: " · ")
            example = .init(sentence: selected.sentence, form: form, source: source)
            sentence = selected.sentence
            meaning = selected.meaning ?? saved.target.meaning
        } else {
            example = nil
            sentence = saved.sourceSentence
            meaning = saved.target.meaning
        }
        return .init(word: word, language: language, deckID: deckID, example: example, sentence: sentence,
                     meaning: meaning, meaningLanguage: meaning.isEmpty ? nil : language)
    }
}

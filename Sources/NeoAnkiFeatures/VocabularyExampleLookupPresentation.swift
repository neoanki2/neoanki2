import NeoAnkiApplication

/// What the Add Word composer shows after Find Examples: dictionary meanings,
/// a missing-example notice, and either Generate Example or the reason it is
/// unavailable. The sentence field always remains for a manual example.
public enum VocabularyExampleLookupPresentation {
    public static let noDictionaryExample = "Your dictionaries have no example sentence for this meaning."
    public static let noDictionaryMatch = "No dictionary match. You can enter a meaning and sentence."

    public enum Generation: Equatable, Sendable {
        case hidden
        case offer
        case unavailable(String)
    }

    public static func canFindExamples(word: String, language: String, meaningLanguage: String, isSearching: Bool) -> Bool {
        !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !language.isEmpty
            && !meaningLanguage.isEmpty && !isSearching
    }

    /// Use dictionary rank for an empty draft. Keep an existing meaning and reconnect its
    /// examples if the dictionary still offers the same gloss.
    public static func automaticMeaningID(in choices: [VocabularyExampleLookup.Meaning], currentMeaning: String = "") -> String? {
        let current = currentMeaning.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty { return choices.first?.id }
        return choices.first { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == current }?.id
    }

    public static func message(for choices: [VocabularyExampleLookup.Meaning]) -> String? {
        choices.isEmpty ? noDictionaryMatch : nil
    }

    public static func showsExamples(isSearching: Bool, message: String?, choiceCount: Int,
                                     capability: ContextCapability?) -> Bool {
        isSearching || message != nil || choiceCount > 0 || capability != nil
    }

    /// A dictionary example as the composer lists it: the sentence, then its translation.
    public static func label(for example: VocabularyExampleLookup.Example) -> String {
        guard let translation = example.translation, !translation.isEmpty else { return example.sentence }
        return "\(example.sentence) — \(translation)"
    }

    public static func showsMissingDictionaryExample(for meaning: VocabularyExampleLookup.Meaning?) -> Bool {
        meaning?.examples.isEmpty == true
    }

    /// Generation is offered only when no usable dictionary example exists and
    /// any dictionary meaning has been chosen.
    public static func generation(hasUsableDictionaryExample: Bool, choiceCount: Int, hasSelectedMeaning: Bool,
                                  capability: ContextCapability?) -> Generation {
        guard !hasUsableDictionaryExample, choiceCount == 0 || hasSelectedMeaning else { return .hidden }
        if capability == .available { return .offer }
        if let reason = capability?.reason { return .unavailable("\(reason) Enter an example sentence below.") }
        return .hidden
    }
}

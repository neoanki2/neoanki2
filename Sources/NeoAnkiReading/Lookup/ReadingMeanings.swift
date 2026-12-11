import Foundation
import NeoAnkiVocabularyKit

/// A meaning the word panel offers: the gloss, its language, and the examples of its sense that
/// are in the learning language and mark their target.
public struct ReadingMeaning: Codable, Hashable, Sendable {
    public var meaning: String
    public var language: String
    public var examples: [ReadingExample]

    public init(meaning: String, language: String, examples: [ReadingExample] = []) {
        self.meaning = meaning
        self.language = language
        self.examples = examples
    }
}

/// An example sentence with the form of the word it uses and its source line
/// ("Open English WordNet · attribution · URL").
public struct ReadingExample: Codable, Hashable, Sendable {
    public var sentence: String
    public var form: String
    public var source: String

    public init(sentence: String, form: String, source: String) {
        self.sentence = sentence
        self.form = form
        self.source = source
    }
}

/// Meanings and card text from exact-lookup entries. A port of `readingDefinitions`,
/// `renderEntry`, and `applyAutofill` (core.js) and `meaningFromEntry` (creator-model.js).
public enum ReadingMeanings {
    /// Meanings Reading Mode shows for exact-lookup entries in `meaningLanguage`, each once, with
    /// the examples of its sense that are in `language` and mark their target. Form-of senses
    /// ("genitive of м'я́со") are shown only when no entry gives a meaning, and letter senses only
    /// when no other sense does.
    public static func definitions(_ entries: [LexicalEntry], language: String, meaningLanguage: String) -> [ReadingMeaning] {
        let meaningPrimary = LookupText.primaryCode(meaningLanguage)
        let hasText = { (sense: LexicalSense) in sense.definitions.contains { !LookupText.trim($0.text.value).isEmpty } }
        let glossed = entries.contains { $0.senses.contains { !ReadingEntryRanking.isFormOf($0) && hasText($0) } }
        // Letter senses ("the 1st letter of the Roman alphabet") too, when another sense has a meaning.
        let worded = entries.contains { $0.senses.contains {
            !ReadingEntryRanking.isFormOf($0) && !ReadingEntryRanking.isLetter($0) && hasText($0)
        } }
        // Keyed by code units: JavaScript tells canonically equivalent spellings apart.
        var meanings: [ReadingMeaning] = []
        var seen = Set<[UInt16]>()
        for entry in entries {
            for sense in entry.senses {
                if (glossed && ReadingEntryRanking.isFormOf(sense)) || (worded && ReadingEntryRanking.isLetter(sense)) { continue }
                let definitions = sense.definitions.filter { definition in
                    let code = LookupText.primaryCode(definition.text.language)
                    return (code.isEmpty ? meaningPrimary : code) != "uk" || ReadingEntryRanking.isUkrainianDefinition(definition.text.value)
                }
                guard let gloss = definitions.first(where: { LookupText.primaryCode($0.text.language) == meaningPrimary })
                    ?? definitions.first(where: { ($0.text.language ?? "").isEmpty }) else { continue }
                let meaning = LookupText.trim(gloss.text.value)
                guard !meaning.isEmpty, !seen.contains(Array(meaning.utf16)) else { continue }
                let examples = sense.examples.compactMap { example -> ReadingExample? in
                    guard let target = example.target, !target.exactText.isEmpty,
                          (example.text.language ?? "").isEmpty
                          || LookupText.primaryCode(example.text.language) == LookupText.primaryCode(language) else { return nil }
                    let provenance = example.provenance
                    let name = provenance?.sourceName.flatMap { $0.isEmpty ? nil : $0 } ?? provenance?.sourceID
                    let source = [name, provenance?.attribution, provenance?.sourceURL]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    return ReadingExample(sentence: example.text.value, form: target.exactText, source: source)
                }
                let tag = LookupText.languageTag(gloss.text.language)
                seen.insert(Array(meaning.utf16))
                meanings.append(ReadingMeaning(meaning: meaning, language: tag.isEmpty ? meaningLanguage : tag, examples: examples))
            }
        }
        return meanings
    }

    /// The meaning One-Click fills in from an entry: its first three distinct definitions.
    public static func oneClickMeaning(_ entry: LexicalEntry?) -> String {
        guard let entry else { return "" }
        var seen = Set<[UInt16]>()
        let definitions = entry.senses.flatMap(\.definitions).map { LookupText.trim($0.text.value) }
            .filter { !$0.isEmpty && seen.insert(Array($0.utf16)).inserted }
        return definitions.prefix(3).joined(separator: "; ")
    }

    /// An entry as the Card Creator's dictionary search fills a card's back: its spellings, then
    /// its pronunciations, then each definition, each once.
    public static func renderedText(_ entry: LexicalEntry) -> String {
        var seen = Set<[UInt16]>()
        func unique(_ values: [String]) -> [String] {
            values.filter { !LookupText.trim($0).isEmpty && seen.insert(Array($0.utf16)).inserted }
        }
        let spellings = unique([entry.canonicalForm.text.value] + entry.forms.map(\.text.value))
        let annotations = unique(entry.pronunciations.flatMap { pronunciation in
            pronunciation.representations.compactMap { representation -> String? in
                if case let .text(text) = representation, !text.value.isEmpty { return text.value }
                return nil
            }
        })
        let definitions = unique(entry.senses.flatMap { $0.definitions.map(\.text.value) })
        return ([spellings.joined(separator: "\n"), annotations.joined(separator: "\n")] + definitions)
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The card back after a dictionary suggestion `value`: replaced when it is empty or still the
    /// last suggestion (`lastAutomatic`), so a learner's own edits are kept. Returns nil when kept.
    public static func autofilled(back: String, lastAutomatic: String?, value: String) -> String? {
        guard LookupText.trim(back).isEmpty || lastAutomatic.map({ LookupText.same(back, $0) }) == true else { return nil }
        return value
    }
}

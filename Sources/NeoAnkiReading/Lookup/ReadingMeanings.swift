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
    /// The sentence in the meaning's language, when the dictionary translates it.
    public var translation: String?
    /// Whether Mine sentence offers the example beside the page's sentence
    /// (`ReadingMeanings.offers`); nil until a lookup with the page's sentence decides.
    public var minable: Bool?

    public init(sentence: String, form: String, source: String, translation: String? = nil, minable: Bool? = nil) {
        self.sentence = sentence
        self.form = form
        self.source = source
        self.translation = translation
        self.minable = minable
    }
}

/// Meanings from exact-lookup entries, ported from the Chrome companion's former JavaScript
/// (pinned by LookupParityTests' goldens).
public enum ReadingMeanings {
    /// Meanings Reading Mode shows for exact-lookup entries in `meaningLanguage`, each once, with
    /// the examples of its sense that are in `language` and mark their target. Form-of senses
    /// ("genitive of м'я́со") are shown only when no entry gives a meaning, and letter senses only
    /// when no other sense does.
    public static func definitions(_ entries: [LexicalEntry], language: String, meaningLanguage: String) -> [ReadingMeaning] {
        let meaningPrimary = LookupText.primaryCode(meaningLanguage)
        let hasText = { (sense: LexicalSense) in sense.definitions.contains { !LookupText.trim($0.text.value).isEmpty } }
        let glossed = entries.contains { $0.senses.contains { !DictionaryEntryRanking.isFormOf($0) && hasText($0) } }
        // Letter senses ("the 1st letter of the Roman alphabet") too, when another sense has a meaning.
        let worded = entries.contains { $0.senses.contains {
            !DictionaryEntryRanking.isFormOf($0) && !DictionaryEntryRanking.isLetter($0) && hasText($0)
        } }
        // Keyed by code units: JavaScript tells canonically equivalent spellings apart.
        var meanings: [ReadingMeaning] = []
        var seen = Set<[UInt16]>()
        for entry in entries {
            for sense in entry.senses {
                if (glossed && DictionaryEntryRanking.isFormOf(sense)) || (worded && DictionaryEntryRanking.isLetter(sense)) { continue }
                let definitions = sense.definitions.filter { definition in
                    let code = LookupText.primaryCode(definition.text.language)
                    return (code.isEmpty ? meaningPrimary : code) != "uk" || ReadingEntryRanking.isUkrainianDefinition(definition.text.value)
                }
                guard let gloss = definitions.first(where: { LookupText.primaryCode($0.text.language) == meaningPrimary })
                    ?? definitions.first(where: { ($0.text.language ?? "").isEmpty }) else { continue }
                let meaning = LookupText.trim(gloss.text.value)
                guard !meaning.isEmpty, !seen.contains(Array(meaning.utf16)) else { continue }
                let tag = LookupText.languageTag(gloss.text.language)
                let examples = sense.examples.compactMap { example -> ReadingExample? in
                    guard let target = example.target, !target.exactText.isEmpty,
                          (example.text.language ?? "").isEmpty
                          || LookupText.primaryCode(example.text.language) == LookupText.primaryCode(language) else { return nil }
                    let provenance = example.provenance
                    let name = provenance?.sourceName.flatMap { $0.isEmpty ? nil : $0 } ?? provenance?.sourceID
                    let source = [name, provenance?.attribution, provenance?.sourceURL]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    return ReadingExample(sentence: example.text.value, form: target.exactText, source: source,
                                          translation: translation(of: example, into: tag.isEmpty ? meaningLanguage : tag))
                }
                seen.insert(Array(meaning.utf16))
                meanings.append(ReadingMeaning(meaning: meaning, language: tag.isEmpty ? meaningLanguage : tag, examples: examples))
            }
        }
        return meanings
    }

    /// The example's translation into `language`, or its only translation of unstated language.
    static func translation(of example: UsageExample, into language: String) -> String? {
        let primary = LookupText.primaryCode(language)
        let usable = example.translations.compactMap { text -> LocalizedText? in
            let value = LookupText.trim(text.value)
            return value.isEmpty ? nil : LocalizedText(value, language: text.language)
        }
        if let match = usable.first(where: { !($0.language ?? "").isEmpty && LookupText.primaryCode($0.language) == primary }) {
            return match.value
        }
        let unstated = usable.filter { ($0.language ?? "").isEmpty }
        return unstated.count == 1 ? unstated[0].value : nil
    }

    // MARK: - Mine sentence

    /// Whether Mine sentence can blank `form` in `sentence` and leave a sentence: removing its first
    /// occurrence, as written, leaves a letter. A sentence that is only the word is not one.
    public static func leavesLetter(_ sentence: String, removing form: String) -> Bool {
        guard let index = sentence.jsIndex(of: form, from: 0) else { return ReadingText.hasLetter(sentence) }
        let units = Array(sentence.utf16)
        return ReadingText.hasLetter(String(decoding: units[..<index] + units[(index + form.utf16.count)...], as: UTF16.self))
    }

    /// Whether Mine sentence offers a dictionary example for the word on the page: its form appears
    /// in it exactly once, ignoring case in `language`, with a letter beside it, and it is not the
    /// page's own sentence (`pageSentence`, compared ignoring case and spacing).
    public static func offers(_ example: ReadingExample, pageSentence: String, language: String) -> Bool {
        let locale = Locale(identifier: language)
        let sentence = example.sentence.lowercased(with: locale), form = example.form.lowercased(with: locale)
        guard !form.isEmpty, let first = sentence.jsIndex(of: form, from: 0),
              sentence.jsIndex(of: form, from: first + form.utf16.count) == nil else { return false }
        return leavesLetter(example.sentence, removing: example.form) && !sameSentence(example.sentence, pageSentence, locale: locale)
    }

    /// `meanings` with each example's `minable` set for the page's sentence (`offers`).
    public static func markingMinable(_ meanings: [ReadingMeaning], pageSentence: String, language: String) -> [ReadingMeaning] {
        meanings.map { meaning in
            var meaning = meaning
            meaning.examples = meaning.examples.map { example in
                var example = example
                example.minable = offers(example, pageSentence: pageSentence, language: language)
                return example
            }
            return meaning
        }
    }

    /// The same sentence, ignoring case and spacing.
    static func sameSentence(_ left: String, _ right: String, locale: Locale) -> Bool {
        let plain = { (value: String) in
            ReadingSegmenter.trim(ReadingSegmenter.collapse(value.precomposedStringWithCanonicalMapping.lowercased(with: locale)))
        }
        return plain(left).jsEquals(plain(right))
    }
}

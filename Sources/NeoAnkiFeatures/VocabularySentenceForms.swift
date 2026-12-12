import Foundation
import NaturalLanguage
import NeoAnkiCore

/// How an example sentence writes the word or phrase a learner adds: "took" for *take*, "took … off"
/// for *take off*, "rufe … an" for *anrufen*. The result is what a `VocabularySetDraft` records, so
/// the set's cards bold and blank exactly those words.
public enum VocabularySentenceForms {
    public struct Placement: Equatable, Sendable {
        /// The draft's `sentenceForm`: nil when the sentence writes the expression as entered.
        public let sentenceForm: String?
        /// The draft's `occurrence`.
        public let occurrence: Int
        /// How many times the sentence uses the expression.
        public let count: Int
        /// The words the sentence uses, with " … " between separated parts.
        public let display: String

        public init(sentenceForm: String?, occurrence: Int, count: Int, display: String) {
            self.sentenceForm = sentenceForm; self.occurrence = occurrence; self.count = count; self.display = display
        }
    }

    /// Finds the expression in the sentence as entered, then as any of `forms` (the spellings a
    /// dictionary lists for it), then through each word's dictionary form, from Apple's lemmatizer and
    /// from `dictionaryForms` (what installed packs resolve words to). German and Dutch separable
    /// verbs are also found with their prefix moved to the end of the clause.
    public static func locate(_ expression: String, in sentence: String, language: String,
                              forms: [String] = [], dictionaryForms: [String: [String]] = [:]) -> Placement? {
        let expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty, !sentence.isEmpty else { return nil }
        var tried: Set<String> = []
        for candidate in [expression] + forms {
            let key = VocabularyTerm.matchKey(candidate, language: language)
            guard !candidate.isEmpty, tried.insert(key).inserted else { continue }
            let found = VocabularySet.placements(of: candidate, in: sentence, language: language)
            if let first = found.first {
                return Placement(sentenceForm: candidate == expression ? nil : candidate, occurrence: 0,
                                 count: found.count, display: VocabularySet.form(of: first, in: sentence))
            }
        }
        let lemmas = self.lemmas(in: [sentence, expression], language: language)
        let resolve: (String) -> [String] = { word in
            let lower = word.lowercased()
            return (lemmas[lower] ?? []) + (dictionaryForms[word] ?? []) + (word == lower ? [] : dictionaryForms[lower] ?? [])
        }
        for candidate in [expression] + separableVerbPhrases(expression, language: language) {
            let found = VocabularySet.placements(of: candidate, in: sentence, language: language, dictionaryForms: resolve)
            guard let first = found.first else { continue }
            // Record the words as written, and where the exact search finds them, so saving needs no lemmatizer.
            let form = VocabularySet.form(of: first, in: sentence)
            guard let occurrence = VocabularySet.placements(of: form, in: sentence, language: language)
                .firstIndex(of: first) else { continue }
            return Placement(sentenceForm: form, occurrence: occurrence, count: found.count, display: form)
        }
        return nil
    }

    /// Words of the texts that installed packs may resolve to dictionary forms.
    public static func words(in texts: [String]) -> [String] {
        var seen: Set<String> = [], result: [String] = []
        for text in texts {
            for word in text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") })
            where seen.insert(String(word)).inserted {
                result.append(String(word))
            }
        }
        return result
    }

    /// Each word's dictionary form in context, lowercased, where Apple's lemmatizer knows the language.
    static func lemmas(in texts: [String], language: String) -> [String: [String]] {
        let base = Locale(identifier: language).language.languageCode?.identifier ?? language
        var result: [String: [String]] = [:]
        for text in texts where !text.isEmpty {
            let tagger = NLTagger(tagSchemes: [.lemma])
            tagger.string = text
            tagger.setLanguage(NLLanguage(rawValue: base), range: text.startIndex..<text.endIndex)
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma,
                                 options: [.omitPunctuation, .omitWhitespace]) { tag, range in
                let word = text[range].lowercased()
                if let lemma = tag?.rawValue.lowercased(), lemma != word, !(result[word]?.contains(lemma) ?? false) {
                    result[word, default: []].append(lemma)
                }
                return true
            }
        }
        return result
    }

    /// Separable prefixes, longest first, that main clauses move to the end: *anrufen* → "rufe … an".
    static let separablePrefixes: [String: [String]] = [
        "de": ["zusammen", "zurück", "weiter", "vorbei", "heraus", "herein", "hinaus", "hinein", "nach", "fest",
               "fort", "her", "hin", "los", "mit", "vor", "weg", "auf", "aus", "bei", "ein", "ab", "an", "zu"],
        "nl": ["terug", "door", "over", "voor", "aan", "bij", "mee", "uit", "weg", "toe", "af", "in", "na", "om", "op"],
    ]

    static func separableVerbPhrases(_ expression: String, language: String) -> [String] {
        let primary = String(VocabularyTerm.languageCode(language).split(separator: "-").first ?? "")
        guard let prefixes = separablePrefixes[primary], !expression.contains(where: \.isWhitespace) else { return [] }
        let lower = expression.lowercased()
        guard let prefix = prefixes.first(where: { lower.hasPrefix($0) && lower.count - $0.count >= 3 }) else { return [] }
        return [String(expression.dropFirst(prefix.count)) + VocabularySet.partSeparator + prefix]
    }
}

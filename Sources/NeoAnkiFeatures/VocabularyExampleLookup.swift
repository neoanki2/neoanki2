import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiVocabularyKit

public actor VocabularyExampleLookup {
    public static let shared = VocabularyExampleLookup()

    public struct Example: Identifiable, Sendable {
        public let id: Int
        public let sentence: String
        public let form: String?
        public let citation: String?
        /// The example in the meaning language, when the dictionary translates it.
        public let translation: String?

        public init(id: Int, sentence: String, form: String?, citation: String?, translation: String? = nil) {
            self.id = id; self.sentence = sentence; self.form = form; self.citation = citation
            self.translation = translation
        }
    }

    public struct Meaning: Identifiable, Sendable {
        public let id: String
        public let lemma: String
        public let headword: String
        public let text: String
        public let language: String
        public let forms: [String]
        public let examples: [Example]
    }

    private let generator: any ContextGenerating
    private var openedPacks: [URL: Task<VocabularyPack, Error>] = [:]

    public init(generator: any ContextGenerating = PreferredContextGenerator()) {
        self.generator = generator
    }

    /// The installed packs that teach a language, opened: those whose target and host languages
    /// fit `meaningLanguage` first, otherwise in installed order.
    private func packs(language: String, meaningLanguage: String? = nil, root: URL) async throws -> [VocabularyPack] {
        let packs = try await InstalledVocabularyPackStore(rootURL: root).installedPacks()
        let installedURLs = Set(packs.map(\.packageURL))
        openedPacks = openedPacks.filter { installedURLs.contains($0.key) }
        let scores: [Int] = packs.map { $0.pairScore(learning: language, meaning: meaningLanguage) }
        let order: [Int] = packs.indices.filter { scores[$0] > 0 }
            .sorted { left, right in scores[left] == scores[right] ? left < right : scores[left] > scores[right] }
        var opened: [VocabularyPack] = []
        for installed in order.map({ packs[$0] }) {
            try Task.checkCancellation()
            let url = installed.packageURL
            // Managed replacements install at a new URL. Reuse each validated handle
            // while it remains installed, including during overlapping lookups.
            let opening = openedPacks[url] ?? Task { try await VocabularyPack.open(at: url) }
            openedPacks[url] = opening
            do { opened.append(try await opening.value) }
            catch {
                openedPacks.removeValue(forKey: url)
                throw error
            }
        }
        return opened
    }

    /// The dictionary forms installed packs resolve each word to ("took" → "take"), for finding
    /// an inflected word in an example sentence. Words no pack knows are omitted.
    public func dictionaryForms(of words: [String], language: String, root: URL) async throws -> [String: [String]] {
        let words = Array(Set(words.filter { !$0.isEmpty }).prefix(VocabularyPack.maximumResolvedWords))
        guard !words.isEmpty else { return [:] }
        var forms: [String: [String]] = [:]
        for pack in try await packs(language: language, root: root) {
            try Task.checkCancellation()
            forms.merge(try await pack.resolveDictionaryForms(of: words, language: language), uniquingKeysWith: +)
        }
        return forms
    }

    /// The meanings installed packs give `expression`: packs that fit the meaning language first,
    /// each pack's entries in Reading Mode's order (`DictionaryEntryRanking`).
    public func meanings(for expression: String, language: String, meaningLanguage: String, root: URL) async throws -> [Meaning] {
        let primary = VocabularyTerm.primaryLanguage(language)
        var choices: [Meaning] = []
        for pack in try await packs(language: language, meaningLanguage: meaningLanguage, root: root) {
            try Task.checkCancellation()
            // Each pack's entries in Reading Mode's order, so its default meaning comes first.
            let entries = DictionaryEntryRanking.ranked(try await pack.search(query: expression, mode: .exact, limit: 20), for: expression)
            for entry in entries where VocabularyTerm.primaryLanguage(entry.language) == primary {
                let lemma = entry.canonicalForm.text.value
                let forms = entry.forms.map(\.text.value)
                for sense in entry.senses {
                    guard let definition = sense.definitions.first(where: {
                        !$0.text.value.isEmpty &&
                            VocabularyTerm.primaryLanguage($0.text.language ?? meaningLanguage) == VocabularyTerm.primaryLanguage(meaningLanguage)
                    }) else { continue }
                    let text = definition.text.value
                    let id = VocabularyTerm.matchKey(lemma, language: primary) + "\u{1F}" + text
                    let examples = sense.examples.filter {
                        VocabularyTerm.primaryLanguage($0.text.language ?? language) == primary
                    }.enumerated().map { index, example in
                        let sentence = example.text.value
                        let form = example.target?.exactText
                        return Example(id: index, sentence: sentence, form: form,
                                       citation: Self.citation(for: example.provenance),
                                       translation: Self.translation(of: example, into: meaningLanguage))
                    }
                    let choice = Meaning(id: id, lemma: lemma,
                                         headword: entry.forms.first(where: { $0.kind == "stressed" })?.text.value ?? lemma,
                                         text: text, language: definition.text.language ?? meaningLanguage, forms: forms, examples: examples)
                    if let duplicate = choices.firstIndex(where: { $0.id == id }) {
                        if choices[duplicate].examples.count < examples.count { choices[duplicate] = choice }
                    } else {
                        choices.append(choice)
                    }
                }
            }
        }
        return choices
    }

    public func generationAvailability(language: String) async -> ContextCapability {
        await generator.availability(language: language)
    }

    public func generate(target: ContextTarget) async throws -> ContextExample? {
        try await generator.examples(for: target, count: 1, excluding: [], simpler: false).first {
            $0.language.map { VocabularyTerm.primaryLanguage($0) == VocabularyTerm.primaryLanguage(target.language) } ?? true
        }
    }

    /// The example's translation into `language`, or its only translation of unstated language.
    public static func translation(of example: UsageExample, into language: String) -> String? {
        let primary = VocabularyTerm.primaryLanguage(language)
        let usable = example.translations.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let match = usable.first(where: { $0.language.map { VocabularyTerm.primaryLanguage($0) == primary } ?? false }) {
            return match.value
        }
        let unstated = usable.filter { ($0.language ?? "").isEmpty }
        return unstated.count == 1 ? unstated[0].value : nil
    }

    public static func citation(for provenance: Provenance?) -> String? {
        guard let provenance else { return nil }
        return [provenance.sourceName ?? provenance.sourceID, provenance.attribution, provenance.sourceURL]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

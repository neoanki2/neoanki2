import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiReading
import NeoAnkiVocabularyKit

// Reading Mode over the local API: the language work the Chrome companion used to do in
// JavaScript (segmentation, dictionary forms, Known Words states, coverage, "mark the rest",
// word-panel meanings, and sentence context) done by NeoAnkiReading, with the installed packs
// and Known Words read in place.

// MARK: - Limits

enum APIReadingLimits {
    /// Blocks in one analysis: a few screens' worth, or one long page at once.
    static let maximumBlocks = 10_000
    /// UTF-16 code units of text in one analysis, across its blocks.
    static let maximumCharacters = 1_000_000
    static let maximumBlockIDBytes = 256
    /// Expressions in `restOfPage.touched`.
    static let maximumTouched = 10_000
    /// UTF-8 bytes of one touched expression or of a looked-up expression (the page caps
    /// selections at 250 UTF-16 code units).
    static let maximumExpressionBytes = 1_024
    /// UTF-16 code units of a lookup's sentence context or block.
    static let maximumContextCharacters = 100_000
}

// MARK: - Inputs

struct ReadingBlockInput: Decodable {
    let id: String
    let text: String
}

struct ReadingRestOfPageInput: Decodable {
    let touched: [String]?
}

struct ReadingAnalysisInput: Decodable {
    let language: String
    let packId: String?
    let blocks: [ReadingBlockInput]
    let restOfPage: ReadingRestOfPageInput?
}

struct ReadingLookupBlockInput: Decodable {
    let text: String
    let start: Int
    let end: Int
}

struct ReadingLookupContextInput: Decodable {
    let before: String?
    let initial: Bool?
    let block: ReadingLookupBlockInput?
}

struct ReadingLookupInput: Decodable {
    let text: String
    let language: String
    let meaningLanguage: String?
    let packId: String?
    let context: ReadingLookupContextInput?
}

// MARK: - Representations

struct APIReadingAnalysis: Encodable, Sendable {
    let language: String
    /// The Known Words snapshot version the states and cards come from.
    let version: String
    /// The packs dictionary forms came from, in the order they were merged.
    let packIds: [String]
    let blocks: [ReadingBlockAnalysis]
    let coverage: ReadingCoverage
    let restOfPage: [ReadingRestEntry]?
}

struct APIReadingLookup: Encodable, Sendable {
    let key: String
    let forms: [String]
    let lemma: String?
    let judgmentLemma: String?
    let meanings: [ReadingMeaning]
    let note: String?
    let automatic: Bool
    let state: VocabularyReadingState?
    /// Whether the vocabulary that decides `state` has cards; present with `state`.
    let cards: Bool?
    /// The word panel's status line and what its buttons need; present with `state`.
    let status: APIReadingLookupStatus?
    let context: APIReadingLookupContext?
    let packIds: [String]
}

/// The word panel's status for a looked-up word (`ReadingRules.describe`): the lookup's `state`,
/// with its label and, for a known word, why; and the facts about the spelling that the panel's
/// judgments need.
struct APIReadingLookupStatus: Encodable, Sendable {
    let state: VocabularyReadingState
    let label: String
    let detail: String?
    /// A meaning of the spelling is mature in Cloze recall.
    let clozeMature: Bool
    /// The spelling as a whole has a judgment of yours (known, not known, or ignored), which Use
    /// review history clears.
    let explicit: Bool
    let hasCards: Bool
    let hasReviewedCards: Bool
    /// The dictionary form a judgment from the panel saves: the lookup's `judgmentLemma`, else the
    /// one the spelling's Known Words row already records.
    let judgmentLemma: String?

    init(_ description: ReadingDescription, judgmentLemma: String?) {
        state = description.state
        label = description.label
        detail = description.detail.isEmpty ? nil : description.detail
        clozeMature = description.clozeMature
        explicit = description.explicit
        hasCards = description.hasCards
        hasReviewedCards = description.hasReviewedCards
        self.judgmentLemma = judgmentLemma ?? description.lemma
    }
}

/// The sentence context of a lookup's block, and whether Mine sentence can use the sentence: the
/// expression leaves a letter in it (`ReadingMeanings.leavesLetter`).
struct APIReadingLookupContext: Encodable, Sendable {
    let sentence: String
    let occurrence: Int
    let prefix: String
    let suffix: String
    let initial: Bool
    let minable: Bool

    init(_ context: ReadingContext, expression: String) {
        sentence = context.sentence
        occurrence = context.occurrence
        prefix = context.prefix
        suffix = context.suffix
        initial = context.initial
        minable = ReadingMeanings.leavesLetter(context.sentence, removing: expression)
    }
}

// MARK: - Caches

/// Dictionary forms and analyzers kept warm across requests. Forms are cached per language and
/// per set of packs, each at its database revision, so analyzing again after a judgment, or the
/// next screen of a page, asks the packs only about new words. An analyzer is kept per Known
/// Words snapshot version, so its tracked phrases are found once per change.
actor APIReadingCaches {
    static let maximumFormsCaches = 8
    static let maximumAnalyzers = 4

    struct FormsKey: Hashable, Sendable {
        let language: String
        /// `id@databaseSha256` of each pack, in merge order.
        let packs: [String]
    }

    private struct AnalyzerKey: Hashable {
        let language: String
        let version: String
        let forms: FormsKey
        /// The open packs its resolver reads: a pack installed again is a new instance.
        let packs: [ObjectIdentifier]
    }

    private var forms: [FormsKey: ReadingFormsCache] = [:]
    private var formsOrder: [FormsKey] = []
    private var analyzers: [AnalyzerKey: ReadingAnalyzer] = [:]
    private var analyzerOrder: [AnalyzerKey] = []

    /// Dictionary-form answers held across every cache, for tests that check caches stay warm.
    func cachedFormCount() -> Int { forms.values.reduce(0) { $0 + $1.count } }

    func formsCache(_ key: FormsKey) -> ReadingFormsCache {
        if let cache = forms[key] {
            formsOrder.removeAll { $0 == key }
            formsOrder.append(key)
            return cache
        }
        let cache = ReadingFormsCache()
        forms[key] = cache
        formsOrder.append(key)
        while formsOrder.count > Self.maximumFormsCaches {
            forms.removeValue(forKey: formsOrder.removeFirst())
        }
        return cache
    }

    func analyzer(language: String, snapshot: VocabularySnapshot, packs: APIReadingPacks) -> ReadingAnalyzer {
        let formsKey = packs.formsKey
        let key = AnalyzerKey(language: language, version: snapshot.version, forms: formsKey,
                              packs: packs.forms.map { ObjectIdentifier($0.pack) })
        if let analyzer = analyzers[key] {
            analyzerOrder.removeAll { $0 == key }
            analyzerOrder.append(key)
            return analyzer
        }
        let analyzer = ReadingAnalyzer(language: language, knownWords: ReadingKnownWords(snapshot),
                                       cache: formsCache(formsKey), resolveForms: packs.resolver(language: language))
        analyzers[key] = analyzer
        analyzerOrder.append(key)
        while analyzerOrder.count > Self.maximumAnalyzers {
            analyzers.removeValue(forKey: analyzerOrder.removeFirst())
        }
        return analyzer
    }
}

/// The packs Reading Mode reads for one request: every installed pack, the selected one, and
/// the ones dictionary forms come from (`ReadingRules.formsPacks`).
struct APIReadingPacks: Sendable {
    let installed: [(pack: VocabularyPack, representation: APIVocabularyPack)]
    let selected: VocabularyPack?
    let forms: [(pack: VocabularyPack, representation: APIVocabularyPack)]
    let formsKey: APIReadingCaches.FormsKey

    /// `meaningLanguage`, when the request has one, orders the packs by how well their target
    /// and host languages fit the learner's pair, and chooses the best one when the client
    /// selected none (Let NeoAnki2 choose) or one that is not installed.
    init(installed: [(pack: VocabularyPack, representation: APIVocabularyPack)], selectedID: String?, language: String,
         meaningLanguage: String? = nil) {
        let installed = meaningLanguage.map { Self.ordered(installed, language: language, meaningLanguage: $0) } ?? installed
        self.installed = installed
        let explicit = installed.first { $0.representation.id == selectedID }?.pack
        selected = explicit ?? meaningLanguage.flatMap { _ in
            installed.first { $0.pack.manifest.pairScore(learning: language, meaning: meaningLanguage) > 0
                && $0.pack.manifest.capabilities.contains(.lexicon) }?.pack
        }
        // A pack that declares its target language teaches only that one; its other languages
        // (the Ukrainian of a Russian–Ukrainian pack) give no dictionary forms.
        let ids = ReadingRules.formsPacks(
            installed.map { ($0.representation.id, $0.pack.manifest.targetLanguage.map { [$0] } ?? $0.representation.languages,
                             $0.representation.capabilities) },
            selectedID: selectedID, language: language
        )
        forms = ids.compactMap { id in installed.first { $0.representation.id == id } }
        formsKey = .init(language: language, packs: forms.map { "\($0.representation.id)@\($0.representation.databaseSha256)" })
    }

    var formsPackIDs: [String] { forms.map(\.representation.id) }

    /// The packs best fitted to the pair first (target and host, then target alone), otherwise in
    /// installed order.
    static func ordered(_ installed: [(pack: VocabularyPack, representation: APIVocabularyPack)], language: String,
                        meaningLanguage: String) -> [(pack: VocabularyPack, representation: APIVocabularyPack)] {
        installed.enumerated().sorted { left, right in
            let leftScore = left.element.pack.manifest.pairScore(learning: language, meaning: meaningLanguage)
            let rightScore = right.element.pack.manifest.pairScore(learning: language, meaning: meaningLanguage)
            return leftScore == rightScore ? left.offset < right.offset : leftScore > rightScore
        }.map(\.element)
    }

    /// Dictionary forms of match keys, merged from the forms packs in order, each form once.
    /// A pack that fails is skipped; when every pack fails, the request fails.
    func resolver(language: String) -> ReadingFormsResolver {
        let packs = forms.map(\.pack)
        return { keys in
            var merged: [String: [String]] = [:]
            var failure: Error?
            var answered = false
            for pack in packs {
                do {
                    var found: [String: [String]] = [:]
                    for start in stride(from: 0, to: keys.count, by: VocabularyPack.maximumResolvedWords) {
                        try Task.checkCancellation()
                        let chunk = Array(keys[start ..< min(keys.count, start + VocabularyPack.maximumResolvedWords)])
                        found.merge(try await pack.resolveDictionaryForms(of: chunk, language: language)) { first, _ in first }
                    }
                    answered = true
                    for (key, values) in found {
                        var list = merged[key] ?? []
                        for value in values where !list.contains(where: { $0.utf16.elementsEqual(value.utf16) }) {
                            list.append(value)
                        }
                        merged[key] = list
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failure = failure ?? error
                }
            }
            if !answered, let failure { throw failure }
            return merged
        }
    }

    var dictionaries: (selected: (any ReadingDictionary)?, installed: [any ReadingDictionary]) {
        (selected.map { VocabularyPackReadingDictionary(pack: $0) },
         installed.map { VocabularyPackReadingDictionary(pack: $0.pack) })
    }
}

// MARK: - Handlers

extension NeoAnkiAPIService {
    private func readingInput<T: Decodable>(_ type: T.Type, request: APIRequest, allowedKeys: Set<String>) throws -> T {
        do {
            return try APIJSON.decodeStrict(type, from: request.body, allowedKeys: allowedKeys)
        } catch let error as APIServiceError {
            throw error
        } catch {
            throw APIServiceError.validation("The request body must be a JSON object.")
        }
    }

    private func readingLanguage(_ language: String, pointer: String = "/language") throws {
        guard isVocabularyLanguageCode(language) else {
            throw APIServiceError.validation("Choose a learning language.", pointer: pointer)
        }
    }

    private func readingPackID(_ packID: String?, pointer: String = "/packId") throws {
        guard let packID else { return }
        guard !packID.isEmpty, packID.utf8.count <= 65_536 else {
            throw APIServiceError.validation("Choose an installed vocabulary pack.", pointer: pointer)
        }
    }

    private static func readingTooLarge(_ detail: String) -> APIServiceError {
        .problem(status: 413, code: "payload_too_large", title: "Payload too large", detail: detail)
    }

    /// The packs for a request. Without a meaning language of its own, the request uses the
    /// learner's pair for `language` (Known Words → Languages), when there is one.
    private func readingPacks(selectedID: String?, language: String, meaningLanguage: String? = nil) async throws -> APIReadingPacks {
        var meaning = meaningLanguage
        if meaning == nil, let pairs = try? await learnerLanguagePairs() {
            let primary = ReadingText.primaryLanguage(language)
            meaning = pairs.first { ReadingText.primaryLanguage($0.learningLanguage) == primary }?.meaningLanguage
        }
        return APIReadingPacks(installed: try await vocabularyLibrary.readingPacks(), selectedID: selectedID, language: language,
                               meaningLanguage: meaning)
    }

    /// When every pack that gives dictionary forms fails, nothing can be analyzed.
    private static func readingFailure(_ error: Error) -> Error {
        if error is APIServiceError || error is CancellationError { return error }
        return APIServiceError.problem(
            status: 503, code: "dictionary_unavailable", title: "Dictionary unavailable",
            detail: "The installed vocabulary packs could not be read. Try again."
        )
    }

    /// The match keys an opened expression shields from "mark the rest": its own, and each of
    /// its words'.
    static func touchedKeys(_ expressions: [String], language: String) -> Set<String> {
        let segmenter = ReadingSegmenter(language: language)
        var keys = Set<String>()
        for expression in expressions {
            keys.insert(ReadingText.matchKey(expression, language: language))
            let units = Array(expression.utf16)
            for word in segmenter.wordLike(expression) {
                keys.insert(ReadingText.matchKey(String(decoding: units[word.index ..< word.end], as: UTF16.self), language: language))
            }
        }
        return keys
    }

    func readingAnalysis(_ request: APIRequest) async throws -> APIResponse {
        let input = try readingInput(ReadingAnalysisInput.self, request: request,
                                     allowedKeys: ["language", "packId", "blocks", "restOfPage"])
        try readingLanguage(input.language)
        try readingPackID(input.packId)
        guard !input.blocks.isEmpty else {
            throw APIServiceError.validation("Send at least one block of text.", pointer: "/blocks")
        }
        guard input.blocks.count <= APIReadingLimits.maximumBlocks else {
            throw Self.readingTooLarge("Send at most \(APIReadingLimits.maximumBlocks) blocks in one analysis.")
        }
        var ids = Set<String>()
        var characters = 0
        for (index, block) in input.blocks.enumerated() {
            guard !block.id.isEmpty, block.id.utf8.count <= APIReadingLimits.maximumBlockIDBytes else {
                throw APIServiceError.validation(
                    "Each block id must be 1 to \(APIReadingLimits.maximumBlockIDBytes) UTF-8 bytes.", pointer: "/blocks/\(index)/id"
                )
            }
            guard ids.insert(block.id).inserted else {
                throw APIServiceError.validation("Each block id must be unique.", pointer: "/blocks/\(index)/id")
            }
            characters += block.text.utf16.count
        }
        guard characters <= APIReadingLimits.maximumCharacters else {
            throw Self.readingTooLarge(
                "Send at most \(APIReadingLimits.maximumCharacters) characters (UTF-16 code units) of text in one analysis."
            )
        }
        let touched = input.restOfPage?.touched ?? []
        guard touched.count <= APIReadingLimits.maximumTouched else {
            throw Self.readingTooLarge("Send at most \(APIReadingLimits.maximumTouched) touched expressions.")
        }
        if let index = touched.firstIndex(where: { $0.utf8.count > APIReadingLimits.maximumExpressionBytes }) {
            throw APIServiceError.validation(
                "Each touched expression must be at most \(APIReadingLimits.maximumExpressionBytes) UTF-8 bytes.",
                pointer: "/restOfPage/touched/\(index)"
            )
        }

        let language = input.language
        let snapshot = try await personalVocabulary().vocabularySnapshot(language: language)
        let packs = try await readingPacks(selectedID: input.packId, language: language)
        let analyzer = await readingCaches.analyzer(language: language, snapshot: snapshot, packs: packs)
        let blocks = input.blocks.map { ReadingBlock(id: $0.id, text: $0.text) }
        // Analysis runs off this actor, so other requests are answered meanwhile.
        let analysis: ReadingAnalysis
        do { analysis = try await analyzer.analyze(blocks) } catch { throw Self.readingFailure(error) }
        var rest: [ReadingRestEntry]?
        if input.restOfPage != nil {
            let units = analysis.blocks.flatMap(\.units)
            var formsOf: [String: [String]] = [:]
            var lemmaOf: [String: String] = [:]
            for unit in units where unit.countable {
                formsOf[unit.key] = unit.forms
                if let lemma = unit.judgmentLemma { lemmaOf[unit.key] = lemma }
            }
            rest = ReadingRules.restOfPage(units, language: language, touched: Self.touchedKeys(touched, language: language),
                                           formsOf: { formsOf[$0] ?? [] }, lemmaOf: { lemmaOf[$0] })
        }
        return try .json(APIReadingAnalysis(
            language: language, version: snapshot.version, packIds: packs.formsPackIDs,
            blocks: analysis.blocks, coverage: analysis.coverage, restOfPage: rest
        ))
    }

    func readingLookup(_ request: APIRequest, grant: APIClientGrant) async throws -> APIResponse {
        let input = try readingInput(ReadingLookupInput.self, request: request,
                                     allowedKeys: ["text", "language", "meaningLanguage", "packId", "context"])
        try readingLanguage(input.language)
        if let meaningLanguage = input.meaningLanguage { try readingLanguage(meaningLanguage, pointer: "/meaningLanguage") }
        try readingPackID(input.packId)
        let text = ReadingSegmenter.trim(input.text)
        guard !text.isEmpty, input.text.utf8.count <= APIReadingLimits.maximumExpressionBytes else {
            throw APIServiceError.validation(
                "Enter a word or phrase of at most \(APIReadingLimits.maximumExpressionBytes) UTF-8 bytes.", pointer: "/text"
            )
        }
        if let before = input.context?.before, before.utf16.count > APIReadingLimits.maximumContextCharacters {
            throw Self.readingTooLarge("The sentence before the expression may be at most \(APIReadingLimits.maximumContextCharacters) characters.")
        }
        let language = input.language
        var context: ReadingContext?
        if let block = input.context?.block {
            guard block.text.utf16.count <= APIReadingLimits.maximumContextCharacters else {
                throw Self.readingTooLarge("The block may be at most \(APIReadingLimits.maximumContextCharacters) characters.")
            }
            guard block.start >= 0, block.start <= block.end, block.end <= block.text.utf16.count else {
                throw APIServiceError.validation(
                    "start and end must be UTF-16 offsets into the block text, start first.", pointer: "/context/block"
                )
            }
            context = ReadingSegmenter(language: language).context(in: block.text, start: block.start, end: block.end, expression: text)
        }
        // An explicit `initial` wins, then the block's sentence, then the text before.
        let lookupContext = ReadingLookupContext(before: input.context?.before, initial: input.context?.initial ?? context?.initial)
        let packs = try await readingPacks(selectedID: input.packId, language: language,
                                           meaningLanguage: input.meaningLanguage)
        let dictionaries = packs.dictionaries
        let lookup = ReadingLookup(selected: dictionaries.selected, installed: dictionaries.installed)
        let result = await lookup.lookUp(ReadingLookupRequest(
            text: text, language: language, meaningLanguage: input.meaningLanguage ?? "en", context: lookupContext
        ))
        let key = ReadingText.matchKey(text, language: language)
        let cache = await readingCaches.formsCache(packs.formsKey)
        let forms: [String]
        do { forms = try await Self.forms(of: key, language: language, cache: cache, resolve: packs.resolver(language: language)) }
        catch { forms = [] }
        let japanese = ReadingText.primaryLanguage(language) == "ja"
        // The panel saves the entries' lemma, else the word's one dictionary form.
        let judgmentLemma = result.lemma
            ?? ReadingAnalyzer.judgmentLemma(ReadingAnalyzer.lemma(of: forms, japanese: japanese), key: key, language: language)
        var status: ReadingWordStatus?
        var panel: APIReadingLookupStatus?
        if grant.scopes.contains(.knownWordsRead) {
            let vocabulary = try personalVocabulary()
            let snapshot = try await vocabulary.vocabularySnapshot(language: language)
            let word = ReadingKnownWords(snapshot).status(of: key, forms: forms)
            let rows = try await vocabulary.vocabularyStatuses(language: language, expression: text)
            status = word
            panel = APIReadingLookupStatus(ReadingRules.describe(rows, state: word.state), judgmentLemma: judgmentLemma)
        }
        // Mine sentence offers the examples it can blank that are not the page's own sentence.
        let meanings = ReadingMeanings.markingMinable(result.meanings, pageSentence: context?.sentence ?? "", language: language)
        return try .json(APIReadingLookup(
            key: key, forms: forms, lemma: result.lemma, judgmentLemma: judgmentLemma, meanings: meanings,
            note: result.note, automatic: result.automatic, state: status?.state, cards: status?.cards, status: panel,
            context: context.map { APIReadingLookupContext($0, expression: text) }, packIds: packs.formsPackIDs
        ))
    }

    /// One key's dictionary forms through the shared cache.
    private static func forms(of key: String, language: String, cache: ReadingFormsCache,
                              resolve: @escaping ReadingFormsResolver) async throws -> [String] {
        let analyzer = ReadingAnalyzer(language: language, knownWords: ReadingKnownWords(language: language), cache: cache,
                                       resolveForms: resolve)
        return try await analyzer.forms(ofKeys: [key])[key] ?? []
    }
}

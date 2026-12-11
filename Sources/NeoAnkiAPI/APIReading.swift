import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiReading
import NeoAnkiVocabularyKit

// Reading Mode over the local API: the language work the Chrome companion used to do in
// JavaScript (segmentation, dictionary forms, Known Words states, coverage, "mark the rest",
// word-panel meanings, One-Click, sentence context, and placement) done by NeoAnkiReading,
// with the installed packs and Known Words read in place.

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
    static let maximumPlacementBands = 64
    static let maximumPlacementWords = 20_000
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

struct ReadingPlacementBandInput: Decodable {
    let end: Int
    let sample: Int
    let known: Int
    let unknown: [String]?
}

struct ReadingPlacementInput: Decodable {
    let language: String
    let packId: String
    let bands: [ReadingPlacementBandInput]
}

// MARK: - Representations

struct APIReadingAnalysis: Encodable, Sendable {
    let language: String
    /// The Known Words snapshot version the states come from.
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
    let oneClick: ReadingOneClick?
    let oneClickMeaning: String?
    let state: VocabularyReadingState?
    let context: ReadingContext?
    let packIds: [String]
}

struct APIReadingPlacementTerm: Encodable, Sendable {
    let language: String
    let expression: String
    let lemma: String
}

struct APIReadingPlacementEntry: Encodable, Sendable {
    let term: APIReadingPlacementTerm
    let judgment: VocabularyJudgment
}

struct APIReadingPlacement: Encodable, Sendable {
    let target: Int
    let total: Int
    let entries: [APIReadingPlacementEntry]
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

    init(installed: [(pack: VocabularyPack, representation: APIVocabularyPack)], selectedID: String?, language: String) {
        self.installed = installed
        selected = installed.first { $0.representation.id == selectedID }?.pack
        let ids = ReadingRules.formsPacks(
            installed.map { ($0.representation.id, $0.representation.languages, $0.representation.capabilities) },
            selectedID: selectedID, language: language
        )
        forms = ids.compactMap { id in installed.first { $0.representation.id == id } }
        formsKey = .init(language: language, packs: forms.map { "\($0.representation.id)@\($0.representation.databaseSha256)" })
    }

    var formsPackIDs: [String] { forms.map(\.representation.id) }

    /// Dictionary forms of match keys, merged from the forms packs in order, each form once
    /// (reading-worker.js `dictionaryForms`). A pack that fails is skipped; when every pack
    /// fails, the request fails.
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

    private func readingPacks(selectedID: String?, language: String) async throws -> APIReadingPacks {
        APIReadingPacks(installed: try await vocabularyLibrary.readingPacks(), selectedID: selectedID, language: language)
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
    /// its words' (reading-page.js `touch`).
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
        let packs = try await readingPacks(selectedID: input.packId, language: language)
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
        // The panel saves the entries' lemma, else the word's one dictionary form (reading-page.js `lemmaFor`).
        let judgmentLemma = result.lemma
            ?? ReadingAnalyzer.judgmentLemma(ReadingAnalyzer.lemma(of: forms, japanese: japanese), key: key, language: language)
        var state: VocabularyReadingState?
        if grant.scopes.contains(.knownWordsRead) {
            let snapshot = try await personalVocabulary().vocabularySnapshot(language: language)
            state = ReadingKnownWords(snapshot).state(of: key, forms: forms)
        }
        return try .json(APIReadingLookup(
            key: key, forms: forms, lemma: result.lemma, judgmentLemma: judgmentLemma, meanings: result.meanings,
            note: result.note, automatic: result.automatic, oneClick: result.oneClick, oneClickMeaning: result.oneClickMeaning,
            state: state, context: context, packIds: packs.formsPackIDs
        ))
    }

    /// One key's dictionary forms through the shared cache.
    private static func forms(of key: String, language: String, cache: ReadingFormsCache,
                              resolve: @escaping ReadingFormsResolver) async throws -> [String] {
        let analyzer = ReadingAnalyzer(language: language, knownWords: ReadingKnownWords(language: language), cache: cache,
                                       resolveForms: resolve)
        return try await analyzer.forms(ofKeys: [key])[key] ?? []
    }

    func readingPlacement(_ request: APIRequest) async throws -> APIResponse {
        let input = try readingInput(ReadingPlacementInput.self, request: request, allowedKeys: ["language", "packId", "bands"])
        try readingLanguage(input.language)
        try readingPackID(input.packId)
        guard (1 ... APIReadingLimits.maximumPlacementBands).contains(input.bands.count) else {
            throw APIServiceError.validation("Send 1 to \(APIReadingLimits.maximumPlacementBands) bands.", pointer: "/bands")
        }
        var previous = 0
        for (index, band) in input.bands.enumerated() {
            guard band.end > previous, band.end <= APIReadingLimits.maximumPlacementWords,
                  band.sample >= 0, band.known >= 0, band.known <= band.sample,
                  (band.unknown?.count ?? 0) <= band.sample else {
                throw APIServiceError.validation(
                    "Bands must end in increasing order, at most \(APIReadingLimits.maximumPlacementWords), with known and unknown words within their sample.",
                    pointer: "/bands/\(index)"
                )
            }
            if let word = band.unknown?.firstIndex(where: { $0.isEmpty || $0.utf8.count > 256 }) {
                throw APIServiceError.validation("Each word must be 1 to 256 UTF-8 bytes.", pointer: "/bands/\(index)/unknown/\(word)")
            }
            previous = band.end
        }
        let language = input.language
        let (pack, _) = try await vocabularyLibrary.pack(id: input.packId)
        let total: Int
        do { total = try await pack.frequencyBand(language: language, offset: 0, limit: 1).total }
        catch { throw APIServiceError.validation("This vocabulary pack has no word frequencies for this language.", pointer: "/packId") }
        let target = ReadingRules.placementTarget(input.bands.map { ($0.end, $0.sample, $0.known) }, total: total)
        guard target > 0 else { return try .json(APIReadingPlacement(target: 0, total: total, entries: [])) }
        let words = try await pack.frequencyBand(language: language, offset: 0, limit: target).words
        let snapshot = try await personalVocabulary().vocabularySnapshot(language: language)
        // Sample words left unticked in the bands marked, and words with a status, are skipped.
        var skipped = Set(input.bands.filter { $0.end <= target }.flatMap { $0.unknown ?? [] }
            .map { ReadingText.matchKey($0, language: language) })
        let has: ([String: VocabularyReadingState], String) -> Bool = { map, key in map[key].map { $0 != .unassessed } ?? false }
        var entries: [APIReadingPlacementEntry] = []
        for word in words {
            let key = ReadingText.matchKey(word, language: language)
            if skipped.contains(key) || has(snapshot.expressions, key) || has(snapshot.lemmas, key) { continue }
            skipped.insert(key)
            // Pack words are dictionary forms, which can carry stress marks; the lemma keeps them.
            entries.append(APIReadingPlacementEntry(
                term: APIReadingPlacementTerm(language: language, expression: ReadingText.withoutStress(word, language: language), lemma: word),
                judgment: .known
            ))
        }
        return try .json(APIReadingPlacement(target: target, total: total, entries: entries))
    }
}

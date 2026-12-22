import CryptoKit
import Foundation

public struct VocabularyTerm: Codable, Hashable, Sendable, Identifiable {
    public let language: String
    public let expression: String
    public let sense: String?
    /// The dictionary form this spelling belongs to, such as *книга* for *книжки*. It groups
    /// inflected forms without changing the term's identity.
    public let lemma: String?

    public init(language: String, expression: String, sense: String? = nil, lemma: String? = nil) {
        self.language = Self.languageCode(language)
        self.expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sense = sense?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lemma = lemma?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lemma = lemma?.isEmpty == false ? lemma : nil
    }

    public var id: String {
        let parts = [language, Self.normalized(expression), Self.normalized(sense ?? "")]
        return parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// The same term without a meaning, which is what a reading judgment applies to.
    public var withoutSense: Self { Self(language: language, expression: expression, lemma: lemma) }

    public static func languageCode(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-").lowercased()
    }

    /// The primary language subtag: "en-GB", "en_GB" and " EN " are "en". Empty subtags are
    /// skipped, so "-en" is "en" (Reading Mode's JavaScript-compatible rule differs there).
    public static func primaryLanguage(_ language: String) -> String {
        languageCode(language).split(separator: "-").first.map(String.init) ?? ""
    }

    /// The text without combining grave and acute accents (U+0300, U+0301), which dictionaries use
    /// to mark stress (кни́жка), in NFC. Case is kept.
    public static func withoutStressMarks(_ text: String) -> String {
        let scalars = text.decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.value != 0x301 && $0.value != 0x300 }
        return String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
    }

    /// Stress marks removed for languages whose dictionaries mark stress; other text is unchanged.
    public static func withoutStressMarks(_ text: String, language: String) -> String {
        stressMarkedLanguages.contains(primaryLanguage(language)) ? withoutStressMarks(text) : text
    }

    public static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Languages whose dictionaries mark stress with combining accents that ordinary text omits.
    public static let stressMarkedLanguages: Set<String> = ["uk", "ru", "be"]
    /// Languages that write the same apostrophe with several characters.
    public static let apostropheLanguages: Set<String> = ["uk", "be"]

    /// Compare spellings as a reader would. Matching ignores case, spacing, and, for some languages,
    /// stress marks and apostrophe variants. NeoAnkiVocabularyKit keys packs with it; keep it in sync
    /// with `matchKey` in the Chrome companion (`NeoAnkiCore/Tests/Fixtures/vocabulary-match-keys.json`).
    public static func matchKey(_ text: String, language: String) -> String {
        let primary = primaryLanguage(language)
        // Lowercasing maps a final capital sigma to σ in Swift but to ς in JavaScript; use σ everywhere.
        var value = normalized(text).replacingOccurrences(of: "\u{3C2}", with: "\u{3C3}")
        if stressMarkedLanguages.contains(primary) { value = withoutStressMarks(value) }
        if apostropheLanguages.contains(primary) {
            value = value.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{02BC}", with: "'")
        }
        return value
    }

    public var matchKey: String { Self.matchKey(expression, language: language) }
    public var lemmaKey: String { Self.matchKey(lemma ?? expression, language: language) }

    public func validated() throws -> Self {
        let value = Self(language: language, expression: expression, sense: sense, lemma: lemma)
        guard Self.isLanguageCode(value.language), !value.expression.isEmpty, value.expression.count <= 250,
              (value.sense?.count ?? 0) <= 250, (value.lemma?.count ?? 0) <= 250 else { throw VocabularySetError.invalidTerm }
        return value
    }

    public static func isLanguageCode(_ code: String) -> Bool {
        let canonical = languageCode(code)
        let parts = canonical.split(separator: "-", omittingEmptySubsequences: false)
        guard let primary = parts.first, (2...8).contains(primary.count),
              primary.utf8.allSatisfy({ (97...122).contains($0) }), canonical != "und" else { return false }
        return parts.allSatisfy { (1...8).contains($0.count) && $0.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0)
        } }
    }
}

public enum VocabularyJudgment: String, Codable, Sendable, CaseIterable {
    case known, unfamiliar, reviewHistory
    /// Hide the term from reading highlights and word counts, for names, brands, and loanwords.
    case ignored
    /// A judgment written by a newer NeoAnki2 version. It is stored unchanged and read as no judgment.
    case unrecognized

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unrecognized
    }

    /// Values a person or client may record. `unrecognized` exists only to read newer data.
    public static let recordable: [Self] = [.known, .unfamiliar, .ignored, .reviewHistory]

    /// A judgment that overrides the estimate from reviews.
    public var isExplicit: Bool { self == .known || self == .unfamiliar || self == .ignored }
}

public struct VocabularyJudgmentChange: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let term: VocabularyTerm
    public let judgment: VocabularyJudgment
    public let changedAt: Date
    /// Groups the changes of one bulk action so it can be undone together.
    public let batchID: UUID?
    /// Why the judgment was recorded when a person did not record it directly.
    public let origin: VocabularyJudgmentOrigin?

    public init(id: UUID, term: VocabularyTerm, judgment: VocabularyJudgment, changedAt: Date,
                batchID: UUID? = nil, origin: VocabularyJudgmentOrigin? = nil) {
        self.id = id
        self.term = term
        self.judgment = judgment
        self.changedAt = changedAt
        self.batchID = batchID
        self.origin = origin
    }

    private enum CodingKeys: String, CodingKey {
        case id, term, judgment, changedAt, batchID, origin, ignored
    }

    // Releases before Ignored reject unknown judgment values and would stop syncing. Ignored is
    // therefore written as `unfamiliar` plus a flag those releases skip, so they show the term
    // as not known instead of failing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        term = try container.decode(VocabularyTerm.self, forKey: .term)
        let decoded = try container.decode(VocabularyJudgment.self, forKey: .judgment)
        judgment = try container.decodeIfPresent(Bool.self, forKey: .ignored) == true ? .ignored : decoded
        changedAt = try container.decode(Date.self, forKey: .changedAt)
        batchID = try container.decodeIfPresent(UUID.self, forKey: .batchID)
        origin = try? container.decodeIfPresent(VocabularyJudgmentOrigin.self, forKey: .origin)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(term, forKey: .term)
        try container.encode(judgment == .ignored ? .unfamiliar : judgment, forKey: .judgment)
        if judgment == .ignored { try container.encode(true, forKey: .ignored) }
        try container.encode(changedAt, forKey: .changedAt)
        try container.encodeIfPresent(batchID, forKey: .batchID)
        try container.encodeIfPresent(origin, forKey: .origin)
    }
}

public enum VocabularyJudgmentOrigin: String, Codable, Sendable {
    /// Kept from review evidence when the cards that supplied it were deleted.
    case archivedReviews
}

/// What a learner sees for a term while reading.
public enum VocabularyReadingState: String, Codable, Sendable, CaseIterable {
    case known, learning, unfamiliar, unassessed, ignored
}

public struct VocabularyStatus: Codable, Equatable, Identifiable, Sendable {
    public let term: VocabularyTerm
    public var judgment: VocabularyJudgment?
    public var readingMature = false
    public var clozeMature = false
    public var hasCards = false
    public var hasReviewedCards = false
    /// The state used when this spelling appears in text, combining every meaning of the term.
    public var expressionState: VocabularyReadingState?
    public var origin: VocabularyJudgmentOrigin?
    /// When the latest explicit judgment was recorded.
    public var judgedAt: Date?
    public var id: String { term.id }

    public init(term: VocabularyTerm, judgment: VocabularyJudgment? = nil, readingMature: Bool = false,
                clozeMature: Bool = false, hasCards: Bool = false, hasReviewedCards: Bool = false,
                expressionState: VocabularyReadingState? = nil,
                origin: VocabularyJudgmentOrigin? = nil, judgedAt: Date? = nil) {
        self.term = term
        self.judgment = judgment
        self.readingMature = readingMature
        self.clozeMature = clozeMature
        self.hasCards = hasCards
        self.hasReviewedCards = hasReviewedCards
        self.expressionState = expressionState
        self.origin = origin
        self.judgedAt = judgedAt
    }

    /// The learner's explicit judgment, ignoring review-history resets and values from newer releases.
    public var explicitJudgment: VocabularyJudgment? {
        judgment.flatMap { $0.isExplicit ? $0 : nil }
    }

    public var isKnown: Bool {
        switch explicitJudgment {
        case .known: true
        case .unfamiliar, .ignored: false
        default: readingMature
        }
    }

    /// The state of this exact term, before meanings of the same spelling are combined.
    public var state: VocabularyReadingState {
        switch explicitJudgment {
        case .ignored: .ignored
        case .known: .known
        case .unfamiliar: hasReviewedCards ? .learning : .unfamiliar
        default: readingMature ? .known : hasReviewedCards ? .learning : hasCards ? .unfamiliar : .unassessed
        }
    }

    /// One rule for every surface: an explicit judgment of the word as a whole wins; otherwise the
    /// spelling is known if any meaning is known and learning if any meaning has reviewed cards.
    public static func combinedState(of statuses: [VocabularyStatus]) -> VocabularyReadingState {
        switch latestGeneral(in: statuses)?.explicitJudgment {
        case .known: return .known
        case .ignored: return .ignored
        case .unfamiliar: return statuses.contains(where: \.hasReviewedCards) ? .learning : .unfamiliar
        default: break
        }
        let states = statuses.map(\.state)
        if states.contains(.known) { return .known }
        if states.contains(.learning) { return .learning }
        if states.contains(.unfamiliar) { return .unfamiliar }
        return .unassessed
    }

    /// The sense-less row whose explicit judgment is the most recent. Several can exist when spellings
    /// differ only in what matching ignores, such as stress marks.
    static func latestGeneral(in statuses: [VocabularyStatus]) -> VocabularyStatus? {
        statuses.filter { ($0.term.sense ?? "").isEmpty }.max { left, right in
            let l = left.explicitJudgment == nil ? Date.distantPast : left.judgedAt ?? .distantPast
            let r = right.explicitJudgment == nil ? Date.distantPast : right.judgedAt ?? .distantPast
            return l != r ? l < r : left.term.id > right.term.id
        }
    }

    /// The key that groups the meanings of one spelling in one language.
    public var expressionKey: String { term.language + "\u{1F}" + term.matchKey }
    /// The key that groups the inflected forms of one dictionary form in one language.
    public var lemmaKey: String { term.language + "\u{1F}" + term.lemmaKey }

    /// The state of a dictionary form: a judgment written on the dictionary form itself wins;
    /// otherwise the best-supported state among its forms applies. Ignoring a form never hides others.
    public static func lemmaState(of statuses: [VocabularyStatus]) -> VocabularyReadingState {
        lemmaState(of: statuses, own: statuses.filter { $0.term.matchKey == $0.term.lemmaKey })
    }

    /// `own` holds the members whose spelling is the dictionary form itself.
    public static func lemmaState(of statuses: [VocabularyStatus], own: [VocabularyStatus]) -> VocabularyReadingState {
        if latestGeneral(in: own)?.explicitJudgment != nil {
            return combinedState(of: own)
        }
        let states = Set(statuses.map(\.state))
        for state in [VocabularyReadingState.known, .learning, .unfamiliar] where states.contains(state) { return state }
        return states == [.ignored] && !own.isEmpty ? .ignored : .unassessed
    }

    /// Fill `expressionState` for every row.
    public static func combiningExpressions(_ statuses: [VocabularyStatus]) -> [VocabularyStatus] {
        let groups = Dictionary(grouping: statuses, by: \.expressionKey).mapValues(combinedState(of:))
        return statuses.map { status in
            var status = status
            status.expressionState = groups[status.expressionKey]
            return status
        }
    }

    private enum CodingKeys: String, CodingKey {
        case term, judgment, readingMature, clozeMature, hasCards, hasReviewedCards, state, expressionState, origin, judgedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        term = try container.decode(VocabularyTerm.self, forKey: .term)
        judgment = try container.decodeIfPresent(VocabularyJudgment.self, forKey: .judgment)
        readingMature = try container.decodeIfPresent(Bool.self, forKey: .readingMature) ?? false
        clozeMature = try container.decodeIfPresent(Bool.self, forKey: .clozeMature) ?? false
        hasCards = try container.decodeIfPresent(Bool.self, forKey: .hasCards) ?? false
        hasReviewedCards = try container.decodeIfPresent(Bool.self, forKey: .hasReviewedCards) ?? false
        expressionState = try? container.decodeIfPresent(VocabularyReadingState.self, forKey: .expressionState)
        origin = try? container.decodeIfPresent(VocabularyJudgmentOrigin.self, forKey: .origin)
        judgedAt = try container.decodeIfPresent(Date.self, forKey: .judgedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(term, forKey: .term)
        try container.encodeIfPresent(judgment == .unrecognized ? nil : judgment, forKey: .judgment)
        try container.encode(readingMature, forKey: .readingMature)
        try container.encode(clozeMature, forKey: .clozeMature)
        try container.encode(hasCards, forKey: .hasCards)
        try container.encode(hasReviewedCards, forKey: .hasReviewedCards)
        try container.encode(state, forKey: .state)
        try container.encode(expressionState ?? state, forKey: .expressionState)
        try container.encodeIfPresent(origin, forKey: .origin)
        try container.encodeIfPresent(judgedAt, forKey: .judgedAt)
    }
}

/// A compact view of a language's vocabulary for highlighting text. Keys are match keys.
public struct VocabularySnapshot: Codable, Equatable, Sendable {
    /// Changes whenever any vocabulary state may have changed. Compare for equality only.
    public let version: String
    public let language: String
    /// Combined state of each spelling, by `VocabularyTerm.matchKey`.
    public let expressions: [String: VocabularyReadingState]
    /// Combined state of each dictionary form, by `VocabularyTerm.lemmaKey`.
    public let lemmas: [String: VocabularyReadingState]
    /// The spellings, by `VocabularyTerm.matchKey`, that have cards being studied (`hasCards`) under
    /// any of their meanings, reviewed or not. Reading Mode styles words with cards apart from new ones.
    public let expressionsWithCards: Set<String>
    /// The dictionary forms, by `VocabularyTerm.lemmaKey`, with cards under any of their forms.
    public let lemmasWithCards: Set<String>
    /// The unfamiliar spellings, by `VocabularyTerm.matchKey`, that are unfamiliar only because they
    /// have cards not yet reviewed: no judgment marks any of their meanings not known. Reading Mode
    /// lets a known or learning dictionary form decide such a spelling (`ReadingKnownWords`).
    public let expressionsUnfamiliarFromCards: Set<String>
    /// The unfamiliar dictionary forms, by `VocabularyTerm.lemmaKey`, that are unfamiliar only
    /// because they have cards not yet reviewed: no judgment marks any of their forms not known.
    public let lemmasUnfamiliarFromCards: Set<String>

    /// The version is a digest of the language, its states, which of its words have cards, and which
    /// are unfamiliar from cards alone, so it changes only when something a reader would see changes,
    /// and never matches another language's snapshot. A language without cards keeps the version
    /// earlier releases gave it.
    public init(language: String, statuses: [VocabularyStatus]) {
        self.language = language
        // Match keys normalize Unicode and are the dominant cost; compute
        // each row's two keys once instead of once per grouping and test.
        var byExpression: [String: [VocabularyStatus]] = [:]
        var byLemma: [String: [(status: VocabularyStatus, isOwn: Bool)]] = [:]
        var expressionCards: Set<String> = []
        var lemmaCards: Set<String> = []
        for status in statuses where status.term.language == language {
            let expressionKey = status.term.matchKey
            let lemmaKey = status.term.lemma.map { VocabularyTerm.matchKey($0, language: status.term.language) }
                ?? expressionKey
            byExpression[expressionKey, default: []].append(status)
            byLemma[lemmaKey, default: []].append((status, expressionKey == lemmaKey))
            if status.hasCards {
                expressionCards.insert(expressionKey)
                lemmaCards.insert(lemmaKey)
            }
        }
        expressionsWithCards = expressionCards
        lemmasWithCards = lemmaCards
        let expressionStates = byExpression.mapValues(VocabularyStatus.combinedState(of:))
        let lemmaStates = byLemma.mapValues { members in
            VocabularyStatus.lemmaState(of: members.map(\.status), own: members.filter(\.isOwn).map(\.status))
        }
        expressions = expressionStates
        lemmas = lemmaStates
        // Unfamiliar without a not-known judgment: a combined state is unfamiliar only from a row's
        // explicit not-known judgment or from cards not yet reviewed.
        func fromCards(_ state: VocabularyReadingState, _ members: [VocabularyStatus]) -> Bool {
            state == .unfamiliar && !members.contains { $0.explicitJudgment == .unfamiliar }
        }
        expressionsUnfamiliarFromCards = Set(expressionStates.compactMap { key, state in
            fromCards(state, byExpression[key]!) ? key : nil
        })
        lemmasUnfamiliarFromCards = Set(lemmaStates.compactMap { key, state in
            fromCards(state, byLemma[key]!.map(\.status)) ? key : nil
        })
        var digest = SHA256()
        digest.update(data: Data("v1\u{1F}\(language)".utf8))
        for (name, map) in [("e", expressions), ("l", lemmas)] {
            for key in map.keys.sorted() {
                digest.update(data: Data("\u{1E}\(name)\u{1F}\(key)\u{1F}\(map[key]!.rawValue)".utf8))
            }
        }
        for (name, keys) in [("ce", expressionsWithCards), ("cl", lemmasWithCards),
                             ("ue", expressionsUnfamiliarFromCards), ("ul", lemmasUnfamiliarFromCards)] {
            for key in keys.sorted() { digest.update(data: Data("\u{1E}\(name)\u{1F}\(key)".utf8)) }
        }
        version = digest.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private enum CodingKeys: String, CodingKey {
        case version, language, expressions, lemmas, expressionsWithCards, lemmasWithCards
        case expressionsUnfamiliarFromCards, lemmasUnfamiliarFromCards
    }

    /// A snapshot written before words with cards were reported reads as having none, and one
    /// written before words unfamiliar from cards alone were told apart reads as having none.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(String.self, forKey: .version)
        language = try container.decode(String.self, forKey: .language)
        expressions = try container.decode([String: VocabularyReadingState].self, forKey: .expressions)
        lemmas = try container.decode([String: VocabularyReadingState].self, forKey: .lemmas)
        expressionsWithCards = try container.decodeIfPresent(Set<String>.self, forKey: .expressionsWithCards) ?? []
        lemmasWithCards = try container.decodeIfPresent(Set<String>.self, forKey: .lemmasWithCards) ?? []
        expressionsUnfamiliarFromCards = try container.decodeIfPresent(Set<String>.self, forKey: .expressionsUnfamiliarFromCards) ?? []
        lemmasUnfamiliarFromCards = try container.decodeIfPresent(Set<String>.self, forKey: .lemmasUnfamiliarFromCards) ?? []
    }

    /// The state of a word in text, given the dictionary forms a pack resolves it to.
    public func state(of text: String, lemmas candidates: [String] = []) -> VocabularyReadingState {
        let key = VocabularyTerm.matchKey(text, language: language)
        if let state = expressions[key] { return state }
        let states = Set(candidates.map { VocabularyTerm.matchKey($0, language: language) }
            .map { lemmas[$0] ?? expressions[$0] ?? .unassessed })
        if !states.isEmpty, states.allSatisfy({ $0 == .known || $0 == .ignored }) {
            return states.contains(.known) ? .known : .ignored
        }
        if states.contains(.learning) { return .learning }
        return .unassessed
    }
}

/// One requested change in a bulk judgment.
public struct VocabularyJudgmentEntry: Codable, Equatable, Sendable {
    public var term: VocabularyTerm
    public var judgment: VocabularyJudgment

    public init(term: VocabularyTerm, judgment: VocabularyJudgment) {
        self.term = term
        self.judgment = judgment
    }
}

public struct VocabularyBatchReceipt: Codable, Equatable, Sendable {
    public let batchID: UUID
    /// Judgments written by this batch.
    public let recorded: Int
    /// Requested judgments that already applied and were skipped.
    public let unchanged: Int
    /// The changes the batch wrote, so callers can update local state without a reload.
    public let changes: [VocabularyJudgmentChange]
}

public struct VocabularySetDraft: Codable, Equatable, Sendable {
    public var term: VocabularyTerm
    public var meaning: String
    public var meaningLanguage: String
    public var sentence: String
    /// Which placement of the form in the sentence the set is about, counting from zero.
    public var occurrence: Int
    /// How the sentence writes the term when that differs from its expression: an inflected form
    /// ("took" for *take*) or a phrase's parts joined by " … " ("took … off" for *take off*).
    public var sentenceForm: String?
    public var productionSentence: String?
    public var productionForm: String?
    public var productionOccurrence: Int?
    public var acceptedVariants: [String]?
    public var source: String?
    public var deckID: UUID?

    public init(term: VocabularyTerm, meaning: String, meaningLanguage: String, sentence: String, occurrence: Int = 0,
                sentenceForm: String? = nil, productionSentence: String? = nil, productionForm: String? = nil, productionOccurrence: Int? = nil,
                acceptedVariants: [String]? = nil, source: String? = nil, deckID: UUID? = nil) {
        self.term = term
        self.meaning = meaning
        self.meaningLanguage = meaningLanguage
        self.sentence = sentence
        self.occurrence = occurrence
        self.sentenceForm = sentenceForm
        self.productionSentence = productionSentence
        self.productionForm = productionForm
        self.productionOccurrence = productionOccurrence
        self.acceptedVariants = acceptedVariants
        self.source = source
        self.deckID = deckID
    }
}

/// What a mined set brings besides its text: where it came from, and the video's frame and the
/// sentence's audio. Media are references to reserved assets the set adopts when it is saved.
public struct VocabularySetAttachments: Equatable, Sendable {
    public var source: ItemSource?
    public var screenshot: MediaRef?
    public var audio: MediaRef?

    public init(source: ItemSource? = nil, screenshot: MediaRef? = nil, audio: MediaRef? = nil) {
        self.source = source
        self.screenshot = screenshot
        self.audio = audio
    }

    public static let none = Self()
    public var hasMedia: Bool { screenshot != nil || audio != nil }
}

/// What a draft's cards would show.
public struct VocabularySetPreview: Equatable, Sendable {
    /// The reading sentence, with the term in bold.
    public let reading: [Span]
    /// The cloze sentence with its blanks hidden.
    public let cloze: String
}

public struct VocabularySetMatch: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let exampleCount: Int
    public let firstExample: String
}

public enum VocabularySetError: LocalizedError, Equatable {
    case invalidTerm, missingMeaning, invalidOccurrence, exposedAnswer, changedPreset, idConflict, invalidMedia
    case invalidJudgment, batchTooLarge, batchNotFound
    /// The sentence does not contain the form, which is quoted.
    case notInSentence(String)
    /// The sentence shows the quoted form somewhere besides the blank.
    case repeatedAnswer(String)
    /// The meaning contains the quoted form, the cloze card's answer.
    case meaningRevealsAnswer(String)
    public var errorDescription: String? {
        switch self {
        case .invalidTerm: "Choose a language and enter a word or phrase."
        case .missingMeaning: "Enter a short meaning and choose its language."
        case .invalidOccurrence: "Choose the exact word or phrase in a complete example sentence."
        case .exposedAnswer: "Choose a sentence that shows the missing form only once."
        case let .notInSentence(form): "“\(form)” isn’t in the sentence."
        case let .repeatedAnswer(form): "“\(form)” appears more than once, so the cloze would give it away."
        case let .meaningRevealsAnswer(form): "The meaning gives away “\(form)”."
        case .changedPreset: "The Vocabulary Set card setup was edited. Restore it before adding another set."
        case .idConflict: "This request already created a different vocabulary set."
        case .invalidMedia: "Attach an image as the screenshot and audio as the sentence audio."
        case .invalidJudgment: "Choose Known, Not known, Ignored, or Use review history."
        case .batchTooLarge: "Import at most 20,000 words at a time."
        case .batchNotFound: "That bulk change is no longer available to undo."
        }
    }
}

public enum VocabularySet {
    private static func uuid(_ suffix: String) -> UUID {
        UUID(uuidString: "B9573F82-D098-428F-A54F-DAC7A1DE\(suffix)")!
    }
    public static let legacyTypeID = uuid("1000")
    static let legacyReadingID = uuid("1001")
    static let legacyProductionID = uuid("1002")
    public static let typeID = uuid("1100")
    public static let readingID = uuid("1101")
    public static let productionID = uuid("1102")
    private static let target = FieldDef(id: uuid("1010"), name: "Word or phrase", type: .text, isRequired: true)
    private static let reading = FieldDef(id: uuid("1011"), name: "Reading sentence", type: .richText, isRequired: true)
    private static let meaning = FieldDef(id: uuid("1012"), name: "Meaning", type: .text, isRequired: true)
    private static let cloze = FieldDef(id: uuid("1013"), name: "Production sentence", type: .cloze, isRequired: true)
    private static let metadata = FieldDef(id: uuid("1014"), name: "Vocabulary identity", type: .text, isRequired: true)
    private static let source = FieldDef(id: uuid("1015"), name: "Source", type: .text)

    private struct Identity: Codable {
        let version: Int
        let term: VocabularyTerm
        let acceptedVariants: [String]
    }

    static let legacyItemType = ItemType(id: legacyTypeID, name: "Vocabulary Set",
        fields: [target, reading, meaning, cloze, metadata, source], templates: [
            .init(id: legacyReadingID, name: "Understand in context", layout: .focus, components: [
                .init(id: uuid("1026"), region: .label, purpose: .supporting,
                      source: .literal("What does the highlighted expression mean here?")),
                .init(id: uuid("1020"), region: .primary, purpose: .question, source: .field(reading.id)),
                .init(id: uuid("1021"), region: .secondary, purpose: .expectedAnswer, source: .field(meaning.id),
                      presentation: .init(reveal: .hiddenUntilAnswer)),
                .init(id: uuid("1022"), region: .supporting, purpose: .supporting, source: .field(source.id),
                      presentation: .init(reveal: .hiddenUntilAnswer)),
            ], interaction: .reveal, skill: .init(input: .text, output: .freeResponse, operation: .recall)),
            .init(id: legacyProductionID, name: "Complete the sentence", layout: .focus, components: [
                .init(id: uuid("1023"), region: .primary, purpose: .question, source: .field(cloze.id)),
                .init(id: uuid("1024"), region: .supporting, purpose: .supporting, source: .field(meaning.id)),
                .init(id: uuid("1025"), region: .secondary, purpose: .expectedAnswer, source: .field(cloze.id),
                      presentation: .init(reveal: .hiddenUntilAnswer)),
            ], interaction: .cloze, skill: .init(input: .text, output: .freeResponse, operation: .recall)),
        ])

    private static let wordField = FieldDef(id: uuid("1110"), name: target.name, type: .text, isRequired: true)
    private static let meaningField = FieldDef(id: uuid("1112"), name: meaning.name, type: .text, isRequired: true)
    private static let termField = FieldDef(id: uuid("1114"), name: metadata.name, type: .text, isRequired: true)
    private static let readingColumn = FieldDef(id: uuid("1111"), name: reading.name, type: .richText)
    private static let clozeColumn = FieldDef(id: uuid("1113"), name: cloze.name, type: .cloze)
    private static let sourceColumn = FieldDef(id: uuid("1115"), name: source.name, type: .text)
    private static let acceptedColumn = FieldDef(id: uuid("1116"), name: "Accepted answers", type: .richText)
    private static let recognizeColumn = FieldDef(id: uuid("1117"), name: "Recognition", type: .checkbox)
    private static let produceColumn = FieldDef(id: uuid("1118"), name: "Cloze card", type: .checkbox)
    private static let originalTermColumn = FieldDef(id: uuid("1119"), name: "Original vocabulary identity", type: .text)
    static let courseSentence = FieldDef(id: uuid("1120"), name: "Course sentence", type: .text)
    static let importedRecognitionPrompt = FieldDef(id: uuid("1121"), name: "Imported recognition prompt", type: .text)
    static let examples = ItemList(id: uuid("1130"), name: "Examples", columns: [
        readingColumn, clozeColumn, sourceColumn, acceptedColumn, recognizeColumn, produceColumn, originalTermColumn
    ])

    public static let itemType = ItemType(id: typeID, name: "Vocabulary Set with Examples",
        fields: [wordField, meaningField, termField],
        templates: legacyItemType.templates.map { legacy in
            let reading = legacy.id == legacyReadingID
            let fields = [Self.reading.id: readingColumn.id, cloze.id: clozeColumn.id,
                          meaning.id: meaningField.id, source.id: sourceColumn.id]
            return Template(
                id: reading ? readingID : productionID, name: legacy.name, layout: legacy.layout,
                components: legacy.components.map { component in
                    var mapped = component
                    if case let .field(id) = component.source, let replacement = fields[id] {
                        mapped.source = .field(replacement)
                    }
                    return mapped
                },
                interaction: legacy.interaction, skill: legacy.skill,
                generateWhen: .fieldNotEmpty(reading ? readingColumn.id : clozeColumn.id),
                cardCreation: CardCreation(listIDs: [examples.id],
                                           checkedFieldIDs: [reading ? recognizeColumn.id : produceColumn.id]),
                responseOverride: reading ? nil : .type
            )
        }, lists: [examples])

    // Sets mined from a video add the frame and the sentence's audio. List columns hold text only,
    // so these are fields of the set: a set that has them keeps its one example (see
    // `acceptsExamples`). The Vocabulary Set gains them, and the media layouts, when the first
    // such set is saved; libraries that never mine a video keep the original definition.
    public static let screenshotField = FieldDef(id: uuid("1122"), name: "Screenshot", type: .image)
    public static let audioField = FieldDef(id: uuid("1123"), name: "Sentence audio", type: .audio)

    /// The two setups with the frame beside the sentence and its audio to play. Sets without media
    /// show them exactly as before: the media layout collapses when nothing fills it.
    static let mediaTemplates: [Template] = itemType.templates.map { template in
        let reading = template.id == readingID
        var media = template
        media.layout = .mediaAside
        media.components += [
            .init(id: uuid(reading ? "1131" : "1133"), region: .media, purpose: .supporting,
                  source: .field(screenshotField.id)),
            // The sentence's audio would say the missing word, so the cloze card plays it with the answer.
            .init(id: uuid(reading ? "1132" : "1134"), region: .supporting, purpose: .supporting,
                  source: .field(audioField.id),
                  presentation: .init(reveal: reading ? .always : .hiddenUntilAnswer, media: .playOnTap)),
        ]
        return media
    }

    /// The definition with media, keeping every compatible addition of `type`.
    static func withMedia(_ type: ItemType) -> ItemType? {
        guard supportsDefinition(type) else { return nil }
        if hasMedia(type) { return type }
        var result = type
        for field in [screenshotField, audioField] where result.fields.contains(where: { $0.id == field.id }) == false {
            result.fields.append(field)
        }
        result.templates.replaceSubrange(0..<mediaTemplates.count, with: mediaTemplates)
        guard supportsDefinition(result), (try? ItemTypeValidation.validate(result)) != nil else { return nil }
        return result
    }

    public static func hasMedia(_ type: ItemType) -> Bool {
        type.templates.starts(with: mediaTemplates)
    }

    /// The canonical setup for a template of either definition.
    static func canonicalTemplate(_ id: UUID, in type: ItemType) -> Template? {
        (hasMedia(type) ? mediaTemplates : itemType.templates).first { $0.id == id }
    }

    /// A set with a screenshot or audio belongs to one sentence; more examples would show its media.
    static func acceptsExamples(_ item: Item) -> Bool {
        [screenshotField.id, audioField.id].allSatisfy { item.value(for: $0)?.isEmpty ?? true }
    }

    static let supportedItemTypeIDs = [legacyTypeID, typeID]
    static func isReading(_ templateID: UUID) -> Bool { templateID == readingID || templateID == legacyReadingID }
    static func isProduction(_ templateID: UUID) -> Bool { templateID == productionID || templateID == legacyProductionID }

    static func courseRecognitionTemplate(in type: ItemType) -> Template? {
        guard type.id == typeID, type.sourceField(courseSentence.id)?.type == .text else { return nil }
        return type.templates.first {
            $0.promptFormat == .standard && $0.cardCreation?.listIDs == [examples.id]
                && $0.cardCreation?.checkedFieldIDs == [recognizeColumn.id]
                && $0.generateWhen == .fieldNotEmpty(courseSentence.id)
        }
    }

    static func hasCourseExample(in item: Item) -> Bool {
        item.itemTypeID == typeID && examples.rows(in: item).contains { row in
            row.values.contains { $0.fieldID == courseSentence.id && !$0.value.isEmpty }
        }
    }

    /// The course can add optional fields and a recognition layout while normal
    /// examples continue to use the two standard setups and the same identities.
    static func supportsDefinition(_ type: ItemType) -> Bool {
        let media = type.templates.starts(with: mediaTemplates)
        guard type.id == typeID, type.name == itemType.name,
              type.fields.starts(with: itemType.fields),
              type.fields.dropFirst(itemType.fields.count).allSatisfy({ !$0.isRequired }),
              type.templates.starts(with: itemType.templates) || media,
              !media || [screenshotField, audioField].allSatisfy({ type.fields.contains($0) }),
              type.lists.count == 1, let list = type.lists.first,
              list.id == examples.id, list.name == examples.name, list.sharedRows == nil,
              list.columns.starts(with: examples.columns) else { return false }
        let optionalColumns = list.columns.dropFirst(examples.columns.count)
        let optionalIDs = Set(optionalColumns.map(\.id))
        return optionalColumns.allSatisfy { !$0.isRequired } &&
            type.templates.dropFirst(itemType.templates.count).allSatisfy { template in
                template.cardCreation?.listIDs == [examples.id]
                    && template.generateWhen.map { requiresExtensionValue($0, from: optionalIDs) } == true
            }
    }

    private static func requiresExtensionValue(_ condition: SlotCondition, from fields: Set<UUID>) -> Bool {
        switch condition {
        case let .fieldNotEmpty(id): fields.contains(id)
        case .fieldEmpty: false
        case let .all(conditions): conditions.contains { requiresExtensionValue($0, from: fields) }
        case let .any(conditions): !conditions.isEmpty && conditions.allSatisfy { requiresExtensionValue($0, from: fields) }
        }
    }

    /// Combine compatible additions while preserving existing field and setup identities.
    static func extending(_ existing: ItemType, with incoming: ItemType) -> ItemType? {
        guard supportsDefinition(existing), supportsDefinition(incoming) else { return nil }
        // Either side may already have the media setups; the result has them if either does.
        if hasMedia(existing) != hasMedia(incoming) {
            guard let existing = withMedia(existing), let incoming = withMedia(incoming) else { return nil }
            return extending(existing, with: incoming)
        }
        guard var list = existing.lists.first, let incomingList = incoming.lists.first,
              let fields = merging(existing.fields, with: incoming.fields),
              let templates = merging(existing.templates, with: incoming.templates),
              let columns = merging(list.columns, with: incomingList.columns) else { return nil }
        list.columns = columns
        var result = existing
        result.fields = fields
        result.templates = templates
        result.lists = [list]
        guard (try? ItemTypeValidation.validate(result)) != nil else { return nil }
        return result
    }

    private static func merging<T: Identifiable & Equatable>(_ existing: [T], with incoming: [T]) -> [T]? {
        var result = existing
        let byID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for value in incoming {
            if let prior = byID[value.id] {
                guard prior == value else { return nil }
            } else {
                result.append(value)
            }
        }
        return result
    }

    /// Match complete tokens as well as selections in scripts that do not separate words with spaces.
    /// Matching ignores case, apostrophe and space variants, and dictionary stress marks.
    public static func occurrences(of expression: String, in sentence: String, language: String) -> [Range<String.Index>] {
        FoldedText(sentence, language: language).occurrences(of: expression.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// What a draft's cards would show: the reading sentence with the term in bold, and the cloze
    /// sentence with its blanks. Throws the reason the draft cannot become a set.
    public static func preview(_ draft: VocabularySetDraft, cloze: Bool = true) throws -> VocabularySetPreview {
        let item = try makeLegacyItem(draft, id: UUID(), hidesAnswer: cloze)
        guard case let .rich(reading)? = item.value(for: Self.reading.id),
              case let .cloze(text, blanks)? = item.value(for: Self.cloze.id) else { throw VocabularySetError.invalidOccurrence }
        return VocabularySetPreview(reading: reading,
                                    cloze: ClozeValidation.displayText(from: text, blanks: blanks, revealed: false))
    }

    public static func makeItem(_ draft: VocabularySetDraft, id: UUID) throws -> Item {
        try makeExampleItem(draft, id: id, recognition: true, cloze: true)
    }

    /// A set with what it was mined with. The media references take identities derived from the
    /// set's, so retrying the same request builds the same item.
    static func makeItem(_ draft: VocabularySetDraft, id: UUID, attachments: VocabularySetAttachments) throws -> Item {
        var item = try makeItem(draft, id: id)
        item.source = attachments.source
        for (field, reference, kind) in [(screenshotField, attachments.screenshot, MediaKind.image),
                                         (audioField, attachments.audio, MediaKind.audio)] {
            guard let reference else { continue }
            guard reference.kind == kind else { throw VocabularySetError.invalidMedia }
            var stored = MediaRef(id: derivedID(id, field.id), kind: kind, assetHash: reference.assetHash,
                                  fileExtension: reference.fileExtension, durationMs: reference.durationMs,
                                  altText: reference.altText)
            stored.reservationID = reference.reservationID
            item.fields.append(FieldValue(fieldID: field.id, value: .media(stored)))
        }
        return item
    }

    /// Whether a stored set is what `candidate` would create: a retry. Reservations exist only in
    /// the request, and a source's capture time is the time a request was accepted.
    static func isSameSet(_ stored: Item, as candidate: Item) -> Bool {
        func comparable(_ item: Item) -> Item {
            var item = item
            item.fields = item.fields.map { field in
                guard case let .media(reference) = field.value else { return field }
                var copy = reference
                copy.reservationID = nil
                return FieldValue(fieldID: field.fieldID, value: .media(copy))
            }
            item.source?.capturedAt = .distantPast
            return item
        }
        return comparable(stored) == comparable(candidate)
    }

    private static func derivedID(_ id: UUID, _ role: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("\(id.uuidString)|\(role.uuidString)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func makeExampleItem(_ draft: VocabularySetDraft, id: UUID, recognition: Bool, cloze: Bool) throws -> Item {
        guard recognition || cloze else { throw VocabularySetError.invalidOccurrence }
        let legacy = try makeLegacyItem(draft, id: id, hidesAnswer: cloze)
        return try modernItem(from: legacy, recognition: recognition, production: cloze)
    }

    /// `hidesAnswer` requires a cloze that does not give its answer away elsewhere in the sentence
    /// or in the meaning. A set without a cloze card keeps its cloze text but need not hide it.
    static func makeLegacyItem(_ draft: VocabularySetDraft, id: UUID, hidesAnswer: Bool = true) throws -> Item {
        let term = try draft.term.validated()
        let gloss = draft.meaning.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !gloss.isEmpty, gloss.count <= 1_000,
              VocabularyTerm.isLanguageCode(draft.meaningLanguage)
        else { throw VocabularySetError.missingMeaning }
        let sentence = draft.sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentenceForm = draft.sentenceForm?.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = sentenceForm.flatMap { $0.isEmpty ? nil : $0 } ?? term.expression
        guard sentence.count <= 2_000, !sentence.isEmpty, draft.occurrence >= 0 else { throw VocabularySetError.invalidOccurrence }
        let placements = placements(of: written, in: sentence, language: term.language)
        guard placements.indices.contains(draft.occurrence) else {
            throw placements.isEmpty ? VocabularySetError.notInSentence(written) : VocabularySetError.invalidOccurrence
        }
        // A phrase may be its own sentence ("ごちそうさまでした。", "Thank you!"): the recognition card
        // shows it alone, and the cloze card asks for all of it from its meaning.
        let match = placements[draft.occurrence]
        let production: String
        let blanks: [Range<String.Index>]
        if let productionSentence = draft.productionSentence?.trimmingCharacters(in: .whitespacesAndNewlines) {
            // A separate production sentence names its one blank explicitly.
            let form = draft.productionForm?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? match.map { String(sentence[$0]) }.joined(separator: " ")
            let productionMatches = occurrences(of: form, in: productionSentence, language: term.language)
            let ordinal = draft.productionOccurrence ?? 0
            guard productionSentence.count <= 2_000, !productionSentence.isEmpty,
                  productionMatches.indices.contains(ordinal) else { throw VocabularySetError.invalidOccurrence }
            production = productionSentence
            blanks = [productionMatches[ordinal]]
        } else if let form = draft.productionForm?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let productionMatches = occurrences(of: form, in: sentence, language: term.language)
            let ordinal = draft.productionOccurrence ?? draft.occurrence
            guard productionMatches.indices.contains(ordinal) else { throw VocabularySetError.invalidOccurrence }
            production = sentence
            blanks = [productionMatches[ordinal]]
        } else {
            production = sentence
            blanks = match
        }
        if hidesAnswer {
            for blank in blanks {
                let answer = String(production[blank])
                if occurrences(of: answer, in: production, language: term.language).contains(where: { !blanks.contains($0) }) {
                    throw VocabularySetError.repeatedAnswer(answer)
                }
                if !occurrences(of: answer, in: gloss, language: term.language).isEmpty {
                    throw VocabularySetError.meaningRevealsAnswer(answer)
                }
            }
        }
        let spans = blanks.map { blank in
            ClozeSpan(group: 1, start: production.distance(from: production.startIndex, to: blank.lowerBound),
                      length: production.distance(from: blank.lowerBound, to: blank.upperBound))
        }
        try ClozeValidation.validate(text: production, blanks: spans)
        var readingSpans: [Span] = []
        var cursor = sentence.startIndex
        for part in match {
            readingSpans.append(Span(String(sentence[cursor..<part.lowerBound])))
            readingSpans.append(Span(String(sentence[part]), styles: [.bold]))
            cursor = part.upperBound
        }
        readingSpans.append(Span(String(sentence[cursor...])))
        let variants = (draft.acceptedVariants ?? []).prefix(16)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && $0.count <= 250 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let identity = String(decoding: try encoder.encode(Identity(version: 1, term: term, acceptedVariants: variants)), as: UTF8.self)
        return Item(id: id, itemTypeID: legacyTypeID, fields: [
            .init(fieldID: target.id, value: .text(term.expression, lang: term.language)),
            .init(fieldID: reading.id, value: .rich(readingSpans.filter { !$0.text.isEmpty })),
            .init(fieldID: meaning.id, value: .text(gloss, lang: VocabularyTerm.languageCode(draft.meaningLanguage))),
            .init(fieldID: cloze.id, value: .cloze(production, blanks: spans)),
            .init(fieldID: metadata.id, value: .text(identity)),
            .init(fieldID: source.id, value: draft.source.map { .text(String($0.prefix(2_000))) } ?? .empty),
        ], deckID: draft.deckID)
    }

    static func modernItem(from legacy: Item, recognition: Bool = true, production: Bool = true) throws -> Item {
        guard let identity = identity(in: legacy) else { throw VocabularySetError.invalidTerm }
        let row = ItemListRow(id: legacy.id, values: [
            FieldValue(fieldID: readingColumn.id, value: legacy.value(for: reading.id) ?? .empty),
            FieldValue(fieldID: clozeColumn.id, value: legacy.value(for: cloze.id) ?? .empty),
            FieldValue(fieldID: sourceColumn.id, value: legacy.value(for: source.id) ?? .empty),
            FieldValue(fieldID: acceptedColumn.id, value: .rich(identity.acceptedVariants.enumerated().flatMap { index, answer in
                index == 0 ? [Span(answer, styles: [.code])] : [Span("\n"), Span(answer, styles: [.code])]
            })),
            FieldValue(fieldID: originalTermColumn.id, value: .text(try encodedIdentity(Identity(version: 1, term: identity.term, acceptedVariants: [])))),
            FieldValue(fieldID: recognizeColumn.id, value: .checkbox(recognition)),
            FieldValue(fieldID: produceColumn.id, value: .checkbox(production))
        ])
        return Item(id: legacy.id, itemTypeID: typeID, fields: [
            FieldValue(fieldID: wordField.id, value: legacy.value(for: target.id) ?? .empty),
            FieldValue(fieldID: meaningField.id, value: legacy.value(for: meaning.id) ?? .empty),
            FieldValue(fieldID: termField.id, value: .text(try encodedIdentity(Identity(version: 1, term: identity.term, acceptedVariants: [])))),
            FieldValue(fieldID: examples.id, value: .rows([row]))
        ], tags: legacy.tags, deckID: legacy.deckID)
    }

    static func matches(_ left: Item, _ right: Item) -> Bool {
        guard let termID = term(in: left)?.id else { return false }
        return left.deckID == right.deckID && termID == term(in: right)?.id
            && left.value(for: meaningField.id) == right.value(for: meaningField.id)
    }

    static func sameRecognitionExample(_ left: ItemListRow, _ right: ItemListRow) -> Bool {
        left.values.first { $0.fieldID == readingColumn.id }?.value
            == right.values.first { $0.fieldID == readingColumn.id }?.value
    }

    static func batchKey(in item: Item) -> String? {
        guard let term = term(in: item) else { return nil }
        return VocabularyTerm(language: term.language, expression: term.lemmaKey).id
    }

    static func sameBatchMeaning(_ left: Item, _ right: Item) -> Bool {
        left.value(for: meaningField.id) == right.value(for: meaningField.id)
    }

    static func addingMissingCards(from candidate: ItemListRow, to saved: ItemListRow,
                                   coveredBy existing: [ItemListRow] = []) -> ItemListRow {
        var merged = saved
        let flags = (existing + [saved]).flatMap(\.values)
        for field in [recognizeColumn.id, produceColumn.id] {
            guard candidate.values.contains(where: { $0.fieldID == field && $0.value == .checkbox(true) }),
                  !flags.contains(where: { $0.fieldID == field && $0.value == .checkbox(true) })
            else { continue }
            let replacing = field == produceColumn.id ? [field, clozeColumn.id, acceptedColumn.id] : [field]
            merged.values.removeAll { replacing.contains($0.fieldID) }
            merged.values.append(contentsOf: candidate.values.filter { replacing.contains($0.fieldID) })
        }
        return merged
    }

    static func settingExamples(_ rows: [ItemListRow], in item: Item) -> Item {
        var item = item
        item.fields.removeAll { $0.fieldID == examples.id }
        item.fields.append(FieldValue(fieldID: examples.id, value: .rows(rows)))
        return item
    }

    static func firstExampleLabel(in item: Item) -> String {
        let values = examples.rows(in: item).first?.values ?? []
        for field in [readingColumn, courseSentence] {
            if let value = values.first(where: { $0.fieldID == field.id })?.value, !value.isEmpty {
                return ItemDisplay.plainText(from: value)
            }
        }
        return ""
    }

    private static func encodedIdentity(_ identity: Identity) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(identity), as: UTF8.self)
    }

    private static func acceptedAnswers(in item: Item) -> [String] {
        if item.itemTypeID == legacyTypeID { return identity(in: item)?.acceptedVariants ?? [] }
        guard let value = item.value(for: acceptedColumn.id) else { return [] }
        if case let .rich(spans) = value {
            let originalAnswers = spans.filter { $0.styles == [.code] }.map(\.text)
            if !originalAnswers.isEmpty { return originalAnswers }
        }
        return ItemDisplay.plainText(from: value).components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    public static func authoringFields(in itemType: ItemType) -> [FieldDef] {
        guard supportedItemTypeIDs.contains(itemType.id) else { return itemType.fields }
        return itemType.fields.filter { $0.id != metadata.id && $0.id != termField.id }
    }

    public static func authoringList(_ list: ItemList, in itemType: ItemType) -> ItemList {
        guard itemType.id == typeID, list.id == examples.id else { return list }
        var visible = list
        visible.columns.removeAll { $0.id == originalTermColumn.id || $0.id == importedRecognitionPrompt.id }
        return visible
    }

    public static func term(in item: Item) -> VocabularyTerm? {
        guard let identity = identity(in: item) else { return nil }
        let value = item.value(for: item.itemTypeID == legacyTypeID ? target.id : wordField.id)
        switch value {
        case let .text(expression, language):
            guard VocabularyTerm.normalized(expression) == VocabularyTerm.normalized(identity.term.expression),
                  language == nil || language == identity.term.language else { return nil }
        case let .rich(spans):
            guard VocabularyTerm.normalized(spans.map(\.text).joined()) == VocabularyTerm.normalized(identity.term.expression),
                  spans.allSatisfy({ $0.language == nil || $0.language == identity.term.language }) else { return nil }
        default:
            return nil
        }
        return try? identity.term.validated()
    }

    private static func identity(in item: Item) -> Identity? {
        guard supportedItemTypeIDs.contains(item.itemTypeID),
              let json = item.text(for: item.itemTypeID == legacyTypeID ? metadata.id : termField.id),
              let identity = try? JSONDecoder().decode(Identity.self, from: Data(json.utf8)),
              identity.version == 1 else { return nil }
        return identity
    }

    public static func supportsTypedResponse(_ card: DueCard) -> Bool {
        card.template.interaction == .cloze && isProduction(card.template.id)
            && (card.item.itemTypeID == legacyTypeID || card.template.response == .type) && term(in: card.item) != nil
    }

    public static func productionAnswer(for card: DueCard) -> String? {
        guard supportsTypedResponse(card) else { return nil }
        return productionAnswer(in: card.studyItem, group: card.card.clozeGroup)
    }

    private static func productionAnswer(in item: Item, group: Int?) -> String? {
        guard let group, case let .cloze(sentence, blanks)? = item.value(for: item.itemTypeID == legacyTypeID ? cloze.id : clozeColumn.id)
        else { return nil }
        // A phrase the sentence writes apart has one blank per part: "took … off".
        let parts = ClozeValidation.sanitize(text: sentence, blanks: blanks).filter { $0.group == group }
            .sorted { $0.start < $1.start }.map { String(sentence.dropFirst($0.start).prefix($0.length)) }
        return parts.isEmpty ? nil : parts.joined(separator: partSeparator)
    }

    public static func studyComponents(for template: Template, from item: Item, clozeGroup: Int?) -> [ResolvedTemplateComponent] {
        var components = SideContent.resolvedComponents(for: template, from: item)
        if isProduction(template.id), let answer = productionAnswer(in: item, group: clozeGroup),
           let index = components.firstIndex(where: { $0.purpose == .expectedAnswer }) {
            components[index].value = .text(answer, lang: term(in: item)?.language)
        }
        return components
    }

    /// Move the configured meaning into the visible prompt without modifying
    /// the item, its authored hints, or its Known Words prompt fingerprint.
    public static func applyingStudyMeaningHint(
        to components: [ResolvedTemplateComponent], template: Template, clozeGroup: Int?
    ) -> [ResolvedTemplateComponent] {
        guard let clozeGroup, let cue = meaningCueComponents(in: template),
              let questionIndex = components.firstIndex(where: { $0.id == cue.question.id }),
              let meaningIndex = components.firstIndex(where: { $0.id == cue.meaning.id }),
              case let .cloze(sentence, blanks) = components[questionIndex].value,
              blanks.contains(where: { $0.group == clozeGroup }),
              (try? ClozeValidation.validate(text: sentence, blanks: blanks)) != nil,
              case let .text(gloss, _) = components[meaningIndex].value,
              ClozeValidation.isCue(gloss) else { return components }
        let cuedBlanks = blanks.map { blank in
            var blank = blank
            if blank.group == clozeGroup, !ClozeValidation.isCue(blank.hint) { blank.hint = gloss }
            return blank
        }
        var projected = components
        projected[questionIndex].value = .cloze(sentence, blanks: cuedBlanks)
        projected.remove(at: meaningIndex)
        return projected
    }

    static func clozeFieldCuedByMeaning(in item: Item, type: ItemType) -> UUID? {
        guard type.id == typeID, item.itemTypeID == typeID,
              let template = type.templates.first(where: { $0.id == productionID }),
              meaningCueComponents(in: template) != nil,
              case let .text(gloss, _)? = item.value(for: meaningField.id),
              ClozeValidation.isCue(gloss) else { return nil }
        return clozeColumn.id
    }

    private static func meaningCueComponents(in template: Template) -> (question: TemplateComponent, meaning: TemplateComponent)? {
        guard template.id == productionID, template.response == .type else { return nil }
        let questions = template.components.filter {
            $0.purpose == .question && $0.source == .field(clozeColumn.id) && $0.presentation.reveal == .always
        }
        let meanings = template.components.filter {
            $0.region == .supporting && $0.purpose == .supporting
                && $0.source == .field(meaningField.id) && $0.presentation.reveal == .always
        }
        guard questions.count == 1, meanings.count == 1 else { return nil }
        return (questions[0], meanings[0])
    }

    public static func check(_ response: String, for card: DueCard) -> AnswerEvaluation {
        guard let answer = productionAnswer(for: card) else { return .unavailable }
        let language = term(in: card.studyItem)?.language ?? ""
        let startsSentence = productionAnswerStartsSentence(in: card.studyItem, group: card.card.clozeGroup)
        // The parts of a separated answer may be typed with or without the "…" between them, with
        // either apostrophe, and without the stress marks dictionaries print. An answer that starts
        // the sentence is capitalized only because of where it is.
        func compare(_ value: String) -> String {
            var folded = value.split(whereSeparator: { $0.isWhitespace || $0 == "…" }).filter { $0 != "..." }
                .joined(separator: " ").map { FoldedText.caseKeepingKey($0, language: language) }.joined()
            if startsSentence, let first = folded.first {
                folded = first.lowercased() + folded.dropFirst()
            }
            return folded
        }
        return ([answer] + acceptedAnswers(in: card.studyItem)).contains { compare($0) == compare(response) } ? .correct : .incorrect
    }

    private static func productionAnswerStartsSentence(in item: Item, group: Int?) -> Bool {
        guard let group, case let .cloze(sentence, blanks)? = item.value(for: item.itemTypeID == legacyTypeID ? cloze.id : clozeColumn.id),
              let first = ClozeValidation.sanitize(text: sentence, blanks: blanks).filter({ $0.group == group })
                .min(by: { $0.start < $1.start }) else { return false }
        return !sentence.prefix(first.start).contains { $0.isLetter || $0.isNumber }
    }

    static func prompt(for card: Card, item: Item, type: ItemType) -> String? {
        reviewPrompts(for: card, item: item, type: type)?.current
    }

    struct ReviewPrompts {
        let current: String
        let includingCue: String?

        func matches(_ fingerprint: String?) -> Bool {
            guard let fingerprint else { return false }
            return fingerprint == current || fingerprint == includingCue
        }
    }

    static func reviewPrompts(for card: Card, item: Item, type: ItemType) -> ReviewPrompts? {
        let legacy = item.itemTypeID == legacyTypeID
        guard let term = term(in: item),
              let actual = type.templates.first(where: { $0.id == card.templateID }),
              let bound = CardGenerator.boundItem(item, type: type, selections: card.rowSelections) else { return nil }
        if actual.id == courseRecognitionTemplate(in: type)?.id {
            let values = SideContent.resolvedComponents(for: actual, from: bound).map(\.value)
            guard let current = fingerprint(term: term, content: CoursePrompt(template: actual, values: values)) else {
                return nil
            }
            if let anchor = promptMigration(in: bound), anchor.migrated == current {
                return ReviewPrompts(current: anchor.original, includingCue: nil)
            }
            return ReviewPrompts(current: current, includingCue: nil)
        }
        guard actual == (legacy ? legacyItemType.templates.first(where: { $0.id == card.templateID })
                                : canonicalTemplate(card.templateID, in: type)) else {
            return nil
        }
        let readingCard = isReading(card.templateID)
        if !readingCard, productionAnswer(in: bound, group: card.clozeGroup) == nil { return nil }
        let gloss = bound.value(for: legacy ? meaning.id : meaningField.id)
        let sentence = bound.value(for: readingCard ? (legacy ? reading.id : readingColumn.id) : (legacy ? cloze.id : clozeColumn.id))
        var content: [ContentValue?]
        if readingCard, case let .rich(spans)? = sentence {
            content = [.rich(spans.map { Span($0.text, styles: $0.styles.contains(.bold) ? [.bold] : []) }), gloss]
        } else if readingCard {
            content = [sentence, gloss]
        } else {
            let identityValue: ContentValue?
            if legacy { identityValue = bound.value(for: metadata.id) }
            else {
                let originalTerm = bound.text(for: originalTermColumn.id)
                    .flatMap { try? JSONDecoder().decode(Identity.self, from: Data($0.utf8)) }?.term
                identityValue = (try? encodedIdentity(Identity(version: 1, term: originalTerm ?? term, acceptedVariants: acceptedAnswers(in: bound))))
                    .map { .text($0) }
            }
            content = [sentence, gloss, identityValue]
        }
        // A cue changes presentation without changing the gap or its answer.
        // Also recognize reviews stamped by versions that included the cue.
        var includingCue: String?
        if !readingCard, case let .cloze(text, blanks)? = sentence,
           blanks.contains(where: { $0.hint != nil }) {
            includingCue = fingerprint(term: term, content: content)
            content[0] = .cloze(text, blanks: blanks.map { blank in
                var blank = blank
                blank.hint = nil
                return blank
            })
        }
        guard let current = fingerprint(term: term, content: content) else { return nil }
        return ReviewPrompts(current: current, includingCue: includingCue)
    }

    static func importedPrompt(for card: Card, item: Item, type: ItemType) -> String? {
        guard card.templateID == courseRecognitionTemplate(in: type)?.id,
              let bound = CardGenerator.boundItem(item, type: type, selections: card.rowSelections),
              let prompt = bound.text(for: importedRecognitionPrompt.id) else { return nil }
        if let migration = promptMigration(in: bound) { return migration.noFingerprintFallback }
        return prompt
    }

    /// Anchor earlier releases stored when an edit changed a course prompt's
    /// fingerprint; still read so those cards keep their review identity.
    private struct CoursePromptMigration: Decodable {
        let original: String
        let migrated: String
        let noFingerprintFallback: String?
    }

    private static func promptMigration(in bound: Item) -> CoursePromptMigration? {
        guard let value = bound.text(for: importedRecognitionPrompt.id),
              value.hasPrefix("{") else { return nil }
        return try? JSONDecoder().decode(CoursePromptMigration.self, from: Data(value.utf8))
    }

    private struct CoursePrompt: Encodable {
        let template: Template
        let values: [ContentValue]
    }

    private static func fingerprint(term: VocabularyTerm, content: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let values = try? encoder.encode(content) else { return nil }
        return SHA256.hash(data: Data(term.id.utf8) + values).map { String(format: "%02x", $0) }.joined()
    }
}

import Foundation
import NeoAnkiApplication
import NeoAnkiCore

public struct APIHealth: Codable, Sendable, Equatable {
    public let status: String
}

public struct APIMeta: Codable, Sendable, Equatable {
    public let apiVersion: Int
    public let applicationVersion: String
    public let serverInstanceId: String
    public let pairingAvailable: Bool
    public let capabilities: [String]
}

struct PairingInput: Decodable {
    let displayName: String
    let requestedScopes: [APIScope]
    let origin: String?
}

public struct APIPairingResult: Codable, Sendable, Equatable {
    public let client: APIClient
    public let token: String
}

public struct APIClient: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let origin: String?
    public let scopes: [APIScope]
    public let createdAt: Date
    public let revision: Int

    init(_ grant: APIClientGrant) {
        id = grant.id.uuidString.lowercased()
        displayName = grant.displayName
        origin = grant.origin
        scopes = grant.scopes.sorted { $0.rawValue < $1.rawValue }
        createdAt = grant.createdAt
        revision = grant.revision
    }
}

public struct APIDeck: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let name: String
    public let parentId: String?
    public let newCardsPerDay: Int?
    public let directItemCount: Int
    public let recursiveItemCount: Int
    public let dueCount: Int
    public let maturity: APIMaturity
    public let childIds: [String]
}

public struct APIMaturity: Codable, Sendable, Equatable {
    public let status: String
    public let activeCardCount: Int
    public let maintainingCardCount: Int
    public let notStartedCardCount: Int

    init(_ summary: MaturitySummary) {
        status = summary.status.rawValue
        activeCardCount = summary.activeCardCount
        maintainingCardCount = summary.maintainingCardCount
        notStartedCardCount = summary.notStartedCardCount
    }
}

struct CreateDeckInput: Decodable {
    let id: String?
    let name: String
    let parentId: String?
    let newCardsPerDay: Int?
}

enum OptionalPatch<Value: Decodable>: Decodable {
    case value(Value?)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .value(nil)
        } else {
            self = .value(try container.decode(Value.self))
        }
    }
}

struct UpdateDeckInput: Decodable {
    let name: String?
    let parentId: OptionalPatch<String>?
    let newCardsPerDay: OptionalPatch<Int>?

    private enum CodingKeys: String, CodingKey {
        case name, parentId, newCardsPerDay
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        parentId = container.contains(.parentId)
            ? try OptionalPatch(from: container.superDecoder(forKey: .parentId))
            : nil
        newCardsPerDay = container.contains(.newCardsPerDay)
            ? try OptionalPatch(from: container.superDecoder(forKey: .newCardsPerDay))
            : nil
    }
}

struct CreateDeckDeletionPlanInput: Decodable {
    let deckId: String
    let policy: DeckDeletionPolicy
}

struct CommitDeckDeletionPlanInput: Decodable {
    let confirm: Bool?
}

public struct APIDeckDeletionPlan: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let deckId: String
    public let policy: DeckDeletionPolicy
    public let impact: DeckDeletionImpact
    public let deckRevision: Int
    public let dependencyChangeCursor: Int64
    public let expiresAt: Date
}

struct CreateDeckResetPlanInput: Decodable {
    let deckId: String
}

struct CommitDeckResetPlanInput: Decodable {
    let confirm: Bool
}

public struct APIDeckResetPlan: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let deckId: String
    public let impact: DeckResetImpact
    public let deckRevision: Int
    public let dependencyChangeCursor: Int64
    public let expiresAt: Date
}

public struct APIPlanCommitResult<Impact: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    public let planId: String
    public let committed: Bool
    public let impact: Impact
}

enum APIStudyScopeKind: String, Codable, Sendable {
    case allDecks
    case unassigned
    case deck
}

struct APIStudyScopeInput: Decodable {
    let kind: APIStudyScopeKind
    let deckId: String?
    let includeDescendants: Bool?
}

struct CreateStudySessionInput: Decodable {
    let scope: APIStudyScopeInput
}

public struct APIStudyScope: Codable, Sendable, Equatable {
    public let kind: String
    public let deckId: String?
    public let includeDescendants: Bool?

    init(_ scope: DeckScope) {
        switch scope {
        case .allDecks:
            kind = "allDecks"
            deckId = nil
            includeDescendants = nil
        case .unassigned:
            kind = "unassigned"
            deckId = nil
            includeDescendants = nil
        case let .deck(id, includeDescendants):
            kind = "deck"
            deckId = id.uuidString.lowercased()
            self.includeDescendants = includeDescendants
        }
    }
}

public struct APIStudySession: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let scope: APIStudyScope
    public let state: String
    public let currentCardId: String?
    public let createdAt: Date
    public let lastActivityAt: Date

    init(_ session: StudySessionRecord) {
        id = session.id.uuidString.lowercased()
        revision = session.revision
        scope = APIStudyScope(session.scope)
        state = session.state.rawValue
        currentCardId = session.currentCardID?.uuidString.lowercased()
        createdAt = session.createdAt
        lastActivityAt = session.lastActivityAt
    }
}

public struct APIMemory: Codable, Sendable, Equatable {
    public let stabilityDays: Double
    public let difficulty: Double
    public let dueAt: Date
    public let lastReviewedAt: Date?
    public let repetitions: Int
    public let lapses: Int
    public let phase: String
    public let stepIndex: Int?

    init(_ memory: MemoryState) {
        stabilityDays = memory.stability
        difficulty = memory.difficulty
        dueAt = memory.due
        lastReviewedAt = memory.lastReview
        repetitions = memory.reps
        lapses = memory.lapses
        phase = memory.phase.rawValue
        stepIndex = memory.stepIndex
    }
}

public struct APIResolvedSlot: Codable, Sendable, Equatable {
    public let value: ContentValue
    public let presentation: Presentation

    init(_ slot: ResolvedSlot) {
        value = slot.value
        presentation = slot.presentation
    }
}

public struct APIResolvedComponent: Codable, Sendable, Equatable {
    public let id: String
    public let region: String
    public let purpose: String
    public let value: ContentValue
    public let presentation: Presentation

    init(_ component: ResolvedTemplateComponent) {
        id = component.id.uuidString.lowercased()
        region = component.region.rawValue
        purpose = component.purpose.rawValue
        value = component.value
        presentation = component.presentation
    }
}

public struct APICardRowSelection: Codable, Sendable, Equatable {
    public let listId: String
    public let rowId: String

    init(_ selection: CardRowSelection) {
        listId = selection.listID.uuidString.lowercased()
        rowId = selection.rowID.uuidString.lowercased()
    }
}

public struct APIStudyCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let itemId: String
    public let templateId: String
    public let deckId: String?
    public let occlusionGroup: Int?
    public let clozeGroup: Int?
    public let rowSelections: [APICardRowSelection]?
    public let interaction: String
    public let promptFormat: PromptFormat?
    public let response: ResponseMode?
    public let layout: String
    public let components: [APIResolvedComponent]
    public let prompt: [APIResolvedSlot]
    public let answer: [APIResolvedSlot]
    public let memory: APIMemory

    init(_ due: DueCard, revision: Int) {
        id = due.card.id.uuidString.lowercased()
        self.revision = revision
        itemId = due.item.id.uuidString.lowercased()
        templateId = due.template.id.uuidString.lowercased()
        deckId = due.card.deckID?.uuidString.lowercased()
        occlusionGroup = due.card.occlusionGroup
        clozeGroup = due.card.clozeGroup
        rowSelections = due.card.rowSelections.isEmpty ? nil : due.card.rowSelections.map(APICardRowSelection.init)
        interaction = due.template.interaction.rawValue
        promptFormat = due.template.promptFormat
        response = due.response
        layout = due.template.layout.rawValue
        components = due.studyComponents
            .map(APIResolvedComponent.init)
        prompt = SideContent.resolvedSlots(for: due.template.prompt, from: due.studyItem)
            .map(APIResolvedSlot.init)
        answer = SideContent.resolvedSlots(for: due.template.answer, from: due.studyItem)
            .map(APIResolvedSlot.init)
        memory = APIMemory(due.card.memory)
    }
}

struct SkipStudyCardInput: Decodable {
    let cardId: String
}

enum APIReviewRating: String, Decodable {
    case again, hard, good, easy

    var domain: ReviewRating {
        switch self {
        case .again: .again
        case .hard: .hard
        case .good: .good
        case .easy: .easy
        }
    }
}

struct SubmitReviewInput: Decodable {
    let sessionId: String
    let cardId: String
    let rating: APIReviewRating
    let durationMs: Int
}

public struct APIReviewResult: Codable, Sendable, Equatable {
    public let reviewLogId: String
    public let revision: Int
    public let previousPhase: String
    public let resultingPhase: String
    public let memory: APIMemory
    public let changeCursor: Int64
}

struct RevertReviewInput: Decodable {
    let confirm: Bool
}

public struct APIContentValue: Codable, Sendable, Equatable {
    public let type: String
    public let text: String?
    public let lang: String?
    public let spans: [Span]?
    public let mediaId: String?
    public let kind: String?
    public let sha256: String?
    public let fileExtension: String?
    public let durationMs: Int?
    public let altText: String?
    public let reservationId: String?
    public let occlusionMode: ImageOcclusionMode?
    public let masks: [ImageOcclusionMask]?
    public let nextGroup: Int?
    public let blanks: [ClozeSpan]?
    public let number: Double?
    public let exercise: StudyExercise?
    public let checked: Bool?
    public let rows: [APIListRow]?
    public let document: RichDocument?

    init(_ value: ContentValue) {
        var type = "empty"
        var text: String?
        var lang: String?
        var spans: [Span]?
        var mediaId: String?
        var kind: String?
        var sha256: String?
        var fileExtension: String?
        var durationMs: Int?
        var altText: String?
        var reservationId: String?
        var blanks: [ClozeSpan]?
        var occlusionMode: ImageOcclusionMode?
        var masks: [ImageOcclusionMask]?
        var nextGroup: Int?
        var number: Double?
        var exercise: StudyExercise?
        var checked: Bool?
        var rows: [APIListRow]?
        var document: RichDocument?
        switch value {
        case .empty:
            break
        case let .checkbox(value):
            type = "checkbox"; checked = value
        case let .rows(value):
            type = "rows"; rows = value.map(APIListRow.init)
        case let .text(value, language):
            type = "text"; text = value; lang = language
        case let .rich(value):
            type = "rich"; spans = value
        case let .media(ref):
            type = "media"
            mediaId = ref.id.uuidString.lowercased()
            kind = ref.kind.rawValue
            sha256 = ref.assetHash
            fileExtension = ref.fileExtension
            durationMs = ref.durationMs
            altText = ref.altText
            reservationId = nil
        case let .imageOcclusion(content):
            type = "imageOcclusion"
            let ref = content.image
            mediaId = ref.id.uuidString.lowercased(); kind = ref.kind.rawValue
            sha256 = ref.assetHash; fileExtension = ref.fileExtension; altText = ref.altText
            occlusionMode = content.mode; masks = content.masks; nextGroup = content.nextGroup
        case let .cloze(value, valueBlanks):
            type = "cloze"; text = value; blanks = valueBlanks
        case let .studyExercise(value):
            type = "studyExercise"; exercise = value
        case let .number(value):
            type = "number"; number = value
        case let .document(value):
            type = "document"; document = value
        }
        self.type = type
        self.text = text
        self.lang = lang
        self.spans = spans
        self.mediaId = mediaId
        self.kind = kind
        self.sha256 = sha256
        self.fileExtension = fileExtension
        self.durationMs = durationMs
        self.altText = altText
        self.reservationId = reservationId
        self.occlusionMode = occlusionMode
        self.masks = masks
        self.nextGroup = nextGroup
        self.blanks = blanks
        self.number = number
        self.exercise = exercise
        self.checked = checked
        self.rows = rows
        self.document = document
    }

    package func domain(pointer: String) throws -> ContentValue {
        switch type {
        case "empty":
            return .empty
        case "checkbox":
            guard let checked else { throw APIServiceError.validation("A checkbox value is required.", pointer: pointer) }
            return .checkbox(checked)
        case "rows":
            guard let rows else { throw APIServiceError.validation("List rows are required.", pointer: pointer) }
            return .rows(try rows.map { try $0.domain(pointer: pointer) })
        case "text":
            guard let text else { throw APIServiceError.validation("Text is required.", pointer: pointer + "/text") }
            return .text(text, lang: lang)
        case "rich":
            guard let spans else { throw APIServiceError.validation("Spans are required.", pointer: pointer + "/spans") }
            return .rich(spans)
        case "media", "imageOcclusion":
            guard let mediaId, let id = UUID(uuidString: mediaId),
                  id.uuidString.lowercased() == mediaId,
                  let kind, let mediaKind = MediaKind(rawValue: kind),
                  let sha256, let fileExtension
            else {
                throw APIServiceError.validation("A complete media reference is required.", pointer: pointer)
            }
            var reference = MediaRef(
                id: id,
                kind: mediaKind,
                assetHash: sha256,
                fileExtension: fileExtension,
                durationMs: durationMs,
                altText: altText
            )
            if let reservationId {
                guard let reservationID = UUID(uuidString: reservationId),
                      reservationID.uuidString.lowercased() == reservationId
                else {
                    throw APIServiceError.validation(
                        "Expected a lowercase reservation UUID.",
                        pointer: pointer + "/reservationId"
                    )
                }
                reference = reference.attachingReservation(reservationID)
            }
            if type == "imageOcclusion" {
                guard let occlusionMode, let masks, let nextGroup else { throw APIServiceError.validation("Occlusion mode, masks, and nextGroup are required.", pointer: pointer) }
                let content = ImageOcclusionContent(image: reference, mode: occlusionMode, masks: masks, nextGroup: nextGroup)
                do { try ImageOcclusionValidation.validate(content) }
                catch { throw APIServiceError.validation(error.localizedDescription, pointer: pointer) }
                return .imageOcclusion(content)
            }
            return .media(reference)
        case "studyExercise":
            guard let exercise else { throw APIServiceError.validation("Exercise is required.", pointer: pointer + "/exercise") }
            do { try exercise.validate() }
            catch { throw APIServiceError.validation(error.localizedDescription, pointer: pointer + "/exercise") }
            return .studyExercise(exercise)
        case "cloze":
            guard let text, let blanks else { throw APIServiceError.validation("Cloze text and blanks are required.", pointer: pointer) }
            return .cloze(text, blanks: blanks)
        case "number":
            guard let number, number.isFinite else { throw APIServiceError.validation("A finite number is required.", pointer: pointer + "/number") }
            return .number(number)
        case "document":
            guard let document else { throw APIServiceError.validation("A document is required.", pointer: pointer + "/document") }
            do { try RichDocumentValidation.validate(document) }
            catch let error as RichDocumentValidationError {
                throw APIServiceError.validation(error.message, pointer: pointer + "/document" + error.pointer)
            }
            return .document(document)
        default:
            throw APIServiceError.validation("Unknown content value type.", pointer: pointer + "/type")
        }
    }
}

public struct APIFieldValue: Codable, Sendable, Equatable {
    public let fieldId: String
    public let value: APIContentValue

    package init(_ field: FieldValue) {
        fieldId = field.fieldID.uuidString.lowercased()
        value = APIContentValue(field.value)
    }
}

public struct APIListRow: Codable, Sendable, Equatable {
    public let id: String
    public let values: [APIFieldValue]

    init(_ row: ItemListRow) {
        id = row.id.uuidString.lowercased()
        values = row.values.map(APIFieldValue.init)
    }

    func domain(pointer: String) throws -> ItemListRow {
        guard let rowID = UUID(uuidString: id), rowID.uuidString.lowercased() == id else {
            throw APIServiceError.validation("Expected a lowercase row UUID.", pointer: pointer + "/id")
        }
        return try ItemListRow(id: rowID, values: values.map {
            guard let field = UUID(uuidString: $0.fieldId), field.uuidString.lowercased() == $0.fieldId,
                  $0.value.type != "rows" else {
                throw APIServiceError.validation("Invalid list field.", pointer: pointer + "/values")
            }
            return try FieldValue(fieldID: field, value: $0.value.domain(pointer: pointer + "/values"))
        })
    }
}

public struct APIListDefinition: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let columns: [APIFieldDefinition]
    public let sharedRows: [APIListRow]?

    init(_ list: ItemList) {
        id = list.id.uuidString.lowercased()
        name = list.name
        columns = list.columns.map(APIFieldDefinition.init)
        sharedRows = list.sharedRows?.map(APIListRow.init)
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> ItemList {
        try ItemList(id: parseUUID(id, pointer + "/id"), name: name,
                     columns: columns.map { try $0.domain(parseUUID: parseUUID, pointer: pointer + "/columns") },
                     sharedRows: sharedRows?.map { try $0.domain(pointer: pointer + "/sharedRows") })
    }
}

public struct APIItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let itemTypeId: String
    public let deckId: String?
    public let fields: [APIFieldValue]
    public let tags: [String]
    public let createdAt: Date
    public let updatedAt: Date
    public let cardIds: [String]
    public let source: APIItemSource?

    package func domain() throws -> Item {
        func uuid(_ value: String) throws -> UUID {
            guard let id = UUID(uuidString: value) else {
                throw APIServiceError.validation("Invalid item UUID.")
            }
            return id
        }
        return try Item(
            id: uuid(id), itemTypeID: uuid(itemTypeId),
            fields: fields.map {
                try FieldValue(fieldID: uuid($0.fieldId), value: $0.value.domain(pointer: "/fields"))
            },
            tags: tags, deckID: deckId.map(uuid),
            source: try source?.domain(pointer: "/source")
        )
    }

    init(_ record: LibraryItemRecord, revision: Int) {
        id = record.item.id.uuidString.lowercased()
        self.revision = revision
        itemTypeId = record.item.itemTypeID.uuidString.lowercased()
        deckId = record.item.deckID?.uuidString.lowercased()
        fields = record.item.fields.map(APIFieldValue.init)
        tags = record.item.tags
        createdAt = record.createdAt
        updatedAt = record.updatedAt
        cardIds = record.cardIDs.map { $0.uuidString.lowercased() }
        source = record.item.source.map(APIItemSource.init)
    }
}

/// Where an item's content came from (ADR 0011). Metadata only: it never
/// changes cards or scheduling.
public struct APIItemSource: Codable, Sendable, Equatable {
    public let title: String?
    public let url: String?
    public let excerpt: String?
    public let locator: APIItemSourceLocator?
    public let capturedAt: Date?

    public init(
        title: String? = nil, url: String? = nil, excerpt: String? = nil,
        locator: APIItemSourceLocator? = nil, capturedAt: Date? = nil
    ) {
        self.title = title
        self.url = url
        self.excerpt = excerpt
        self.locator = locator
        self.capturedAt = capturedAt
    }

    init(_ source: ItemSource) {
        title = source.title
        url = source.url?.absoluteString
        excerpt = source.excerpt
        locator = source.locator.map(APIItemSourceLocator.init)
        capturedAt = source.capturedAt
    }

    /// `capturedAt` defaults to the time the request is accepted.
    func domain(pointer: String, now: Date = .now) throws -> ItemSource {
        var parsedURL: URL?
        if let url {
            guard let value = URL(string: url) else {
                throw APIServiceError.validation("A source link must be an http or https URL.", pointer: pointer + "/url")
            }
            parsedURL = value
        }
        let source = ItemSource(
            title: title, url: parsedURL, excerpt: excerpt,
            locator: try locator?.domain(pointer: pointer + "/locator"),
            capturedAt: capturedAt ?? now
        )
        if let failure = source.validationFailure {
            throw APIServiceError.validation(failure, pointer: pointer)
        }
        return source
    }
}

/// A position in the source: `textQuote` (W3C TextQuoteSelector), `page`,
/// or `timestamp` in seconds.
public struct APIItemSourceLocator: Codable, Sendable, Equatable {
    public let kind: String
    public let prefix: String?
    public let exact: String?
    public let suffix: String?
    public let page: Int?
    public let seconds: Double?

    public init(
        kind: String, prefix: String? = nil, exact: String? = nil, suffix: String? = nil,
        page: Int? = nil, seconds: Double? = nil
    ) {
        self.kind = kind
        self.prefix = prefix
        self.exact = exact
        self.suffix = suffix
        self.page = page
        self.seconds = seconds
    }

    init(_ locator: ItemSourceLocator) {
        switch locator {
        case let .textQuote(prefix, exact, suffix):
            self.init(kind: "textQuote", prefix: prefix, exact: exact, suffix: suffix)
        case let .page(number):
            self.init(kind: "page", page: number)
        case let .timestamp(seconds):
            self.init(kind: "timestamp", seconds: seconds)
        }
    }

    func domain(pointer: String) throws -> ItemSourceLocator {
        switch kind {
        case "textQuote":
            guard let exact, page == nil, seconds == nil else {
                throw APIServiceError.validation("A textQuote locator needs exact and accepts only prefix, exact, and suffix.", pointer: pointer)
            }
            return .textQuote(prefix: prefix ?? "", exact: exact, suffix: suffix ?? "")
        case "page":
            guard let page, prefix == nil, exact == nil, suffix == nil, seconds == nil else {
                throw APIServiceError.validation("A page locator accepts only page.", pointer: pointer)
            }
            return .page(page)
        case "timestamp":
            guard let seconds, prefix == nil, exact == nil, suffix == nil, page == nil else {
                throw APIServiceError.validation("A timestamp locator accepts only seconds.", pointer: pointer)
            }
            return .timestamp(seconds: seconds)
        default:
            throw APIServiceError.validation("Unknown locator kind.", pointer: pointer + "/kind")
        }
    }
}

struct CreateItemInput: Decodable {
    let id: String?
    let itemTypeId: String
    let deckId: String?
    let fields: [APIFieldValue]
    let tags: [String]
    let source: APIItemSource?
}

struct PutItemInput: Decodable {
    let itemTypeId: String
    let deckId: String?
    let fields: [APIFieldValue]
    let tags: [String]
    let source: APIItemSource?
}

struct DuplicateCheckInput: Decodable {}

public struct APIDuplicateCandidate: Codable, Sendable, Equatable {
    public let itemId: String
    public let reasonCodes: [String]
}

public struct APIDuplicateCheckResult: Codable, Sendable, Equatable {
    public let candidates: [APIDuplicateCandidate]
}

struct BulkItemOperationInput: Decodable {
    let operationId: String
    let action: String
    let item: CreateItemInput?
    let itemId: String?
}

struct OrderedItemsInput: Decodable {
    let deckId: String
    let expectedItems: [CreateItemInput]
    let orderedItemIds: [String]
}

struct BulkItemsInput: Decodable {
    let atomic: Bool
    let dryRun: Bool
    let operations: [BulkItemOperationInput]
    let order: OrderedItemsInput?
}

public struct APIBulkItemResult: Codable, Sendable, Equatable {
    public let operationId: String
    public let action: String
    public let itemId: String
    public let cardIds: [String]

    init(_ result: ItemBulkOperationResult) {
        operationId = result.operationID
        action = result.action
        itemId = result.itemID.uuidString.lowercased()
        cardIds = result.cardIDs.map { $0.uuidString.lowercased() }
    }
}

public struct APIBulkItemImpact: Codable, Sendable, Equatable {
    public let createdItemCount: Int
    public let replacedItemCount: Int
    public let deletedItemCount: Int
    public let resultingCardCount: Int
}

public struct APIBulkItemsResult: Codable, Sendable, Equatable {
    public let dryRun: Bool
    public let results: [APIBulkItemResult]
    public let impact: APIBulkItemImpact
}

public struct APICard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let itemId: String
    public let templateId: String
    public let deckId: String?
    public let occlusionGroup: Int?
    public let clozeGroup: Int?
    public let rowSelections: [APICardRowSelection]?
    public let skill: Skill
    public let isSuspended: Bool
    public let maturityStatus: String
    public let memory: APIMemory

    init(_ card: Card, revision: Int, maturityStatus: CardMaturityStatus) {
        id = card.id.uuidString.lowercased()
        self.revision = revision
        itemId = card.itemID.uuidString.lowercased()
        templateId = card.templateID.uuidString.lowercased()
        deckId = card.deckID?.uuidString.lowercased()
        occlusionGroup = card.occlusionGroup
        clozeGroup = card.clozeGroup
        rowSelections = card.rowSelections.isEmpty ? nil : card.rowSelections.map(APICardRowSelection.init)
        skill = card.skill
        isSuspended = card.isSuspended
        self.maturityStatus = maturityStatus.rawValue
        memory = APIMemory(card.memory)
    }
}

struct PatchCardInput: Decodable {
    let isSuspended: Bool
}

struct ResetCardInput: Decodable {
    let confirm: Bool
}

public struct APIRatingPreview: Codable, Sendable, Equatable {
    public let rating: String
    public let reviewedAt: Date
    public let intervalSeconds: Double
    public let rawIntervalDays: Double
    public let operationalIntervalSeconds: Int
    public let memoryBefore: APIMemory
    public let memoryAfter: APIMemory
    public let memory: APIMemory
    public let predictedRetrievability: Double
    public let presetId: String?
    public let cohortId: String?
    public let parameterSetId: String?
    public let modelVersion: String
    public let timingPolicyVersion: String
    public let intervalPolicyVersion: String
    public let finalDueAt: Date
    public let constraintReason: String?

    init(rating: String, preview: ReviewSchedulePreview) {
        self.rating = rating
        reviewedAt = preview.reviewedAt
        intervalSeconds = preview.intervalSeconds
        rawIntervalDays = preview.rawIntervalDays
        operationalIntervalSeconds = preview.operationalIntervalSeconds
        memoryBefore = APIMemory(preview.memoryBefore)
        memoryAfter = APIMemory(preview.memoryAfter)
        memory = memoryAfter
        predictedRetrievability = preview.predictedRetrievability
        presetId = preview.presetID?.uuidString.lowercased()
        cohortId = preview.cohortID?.uuidString.lowercased()
        parameterSetId = preview.parameterSetID?.uuidString.lowercased()
        modelVersion = preview.modelVersion
        timingPolicyVersion = preview.timingPolicyVersion
        intervalPolicyVersion = preview.intervalPolicyVersion
        finalDueAt = preview.finalDueAt
        constraintReason = preview.constraintReason
    }
}

public struct APISchedulingExplanation: Codable, Sendable, Equatable {
    public let cardId: String
    public let reviewedAt: Date
    public let elapsedSeconds: Double
    public let elapsedModelDays: Double
    public let previousMemory: APIMemory
    public let desiredRetention: Double
    public let modelIdentifier: String
    public let elapsedTimePolicy: String
    public let intervalPolicy: String
    public let presetId: String?
    public let cohortId: String?
    public let parameterSetId: String?
    public let ratings: [APIRatingPreview]
}

public struct APISchedulingHealth: Codable, Sendable, Equatable {
    public let modelIdentifier: String
    public let desiredRetention: Double
    public let maximumIntervalDays: Int
    public let automaticOptimizationEnabled: Bool
    public let parameterCount: Int
    public let parameterSource: String
    public let activeParameterSetId: String?
    public let activeParameterSource: String?
    public let optimizerParityVerified: Bool
    public let optimizerStatus: String
    public let personalizationStatus: String
    public let lastOptimizationDecision: String?
    public let lastOptimizationReason: String?
    public let lastOptimizationCompletedAt: Date?
    public let migrationStatus: String?
    public let legacyParametersQuarantined: Bool
    public let cohortCount: Int
    public let personalizedCohortCount: Int
    public let inheritedCohortCount: Int
    public let pendingMaintenance: Bool
    public let lastMaintenanceAt: Date?

    init(_ health: LibrarySchedulingHealth) {
        modelIdentifier = health.modelIdentifier
        desiredRetention = health.desiredRetention
        maximumIntervalDays = health.maximumIntervalDays
        automaticOptimizationEnabled = health.automaticOptimizationEnabled
        parameterCount = health.parameterCount
        parameterSource = health.usesPopulationDefaults ? "populationDefaults" : "personalized"
        activeParameterSetId = health.activeParameterSetID?.uuidString.lowercased()
        activeParameterSource = health.activeParameterSource
        optimizerParityVerified = health.optimizerParityVerified
        optimizerStatus = health.optimizerStatus
        personalizationStatus = health.optimizerParityVerified
            ? (health.usesPopulationDefaults ? "populationDefaults" : "personalized")
            : "unavailablePendingVerification"
        lastOptimizationDecision = health.lastOptimizationDecision
        lastOptimizationReason = health.lastOptimizationReason
        lastOptimizationCompletedAt = health.lastOptimizationCompletedAt
        migrationStatus = health.migrationStatus
        legacyParametersQuarantined = health.legacyParametersQuarantined
        cohortCount = health.cohortCount
        personalizedCohortCount = health.personalizedCohortCount
        inheritedCohortCount = health.inheritedCohortCount
        pendingMaintenance = health.pendingMaintenance
        lastMaintenanceAt = health.lastMaintenanceAt
    }
}

public struct APIFSRSParameterSet: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let isActive: Bool
    public let weights: [Double]
    public let modelVersion: String
    public let upstreamCommit: String
    public let sourceChecksum: String
    public let fixtureChecksum: String?
    public let scope: String
    public let cohortId: String?
    public let source: String
    public let inputFingerprint: String?
    public let trainingCutoff: Date?
    public let metrics: [String: Double]
    public let previousParameterSetId: String?
    public let createdAt: Date

    init(_ value: LibraryFSRSParameterSet) {
        id = value.id.uuidString.lowercased()
        isActive = value.isActive
        weights = value.weights
        modelVersion = value.modelVersion
        upstreamCommit = value.upstreamCommit
        sourceChecksum = value.sourceChecksum
        fixtureChecksum = value.fixtureChecksum
        scope = value.scope
        cohortId = value.cohortID?.uuidString.lowercased()
        source = value.source
        inputFingerprint = value.inputFingerprint
        trainingCutoff = value.trainingCutoff
        metrics = value.metrics
        previousParameterSetId = value.previousParameterSetID?.uuidString.lowercased()
        createdAt = value.createdAt
    }
}

public struct APIFSRSOptimizationRun: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let presetId: String
    public let cohortId: String?
    public let startedAt: Date
    public let completedAt: Date
    public let trainingCutoff: Date
    public let inputFingerprint: String
    public let eligibleTargetCount: Int
    public let distinctCardCount: Int
    public let failureCount: Int
    public let studyDayCount: Int
    public let excludedCounts: [String: Int]
    public let foldCount: Int
    public let metrics: [String: Double]
    public let decision: String
    public let reason: String?
    public let candidateParameterSetId: String?

    init(_ value: LibraryFSRSOptimizationRun) {
        id = value.id.uuidString.lowercased()
        presetId = value.presetID.uuidString.lowercased()
        cohortId = value.cohortID?.uuidString.lowercased()
        startedAt = value.startedAt
        completedAt = value.completedAt
        trainingCutoff = value.trainingCutoff
        inputFingerprint = value.inputFingerprint
        eligibleTargetCount = value.eligibleTargetCount
        distinctCardCount = value.distinctCardCount
        failureCount = value.failureCount
        studyDayCount = value.studyDayCount
        excludedCounts = value.excludedCounts
        foldCount = value.foldCount
        metrics = value.metrics
        decision = value.decision
        reason = value.reason
        candidateParameterSetId = value.candidateParameterSetID?.uuidString.lowercased()
    }
}

public struct APITag: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let itemCount: Int
    public let revision: Int
}

struct RenameTagInput: Decodable {
    let from: String
    let to: String
}

public struct APIFieldDefinition: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let type: String
    public let isRequired: Bool

    init(_ field: FieldDef) {
        id = field.id.uuidString.lowercased()
        name = field.name
        type = field.type.rawValue
        isRequired = field.isRequired
    }

    package func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> FieldDef {
        guard let type = FieldType(rawValue: type) else {
            throw APIServiceError.validation("Unknown field type.", pointer: pointer + "/type")
        }
        return FieldDef(
            id: try parseUUID(id, pointer + "/id"),
            name: name,
            type: type,
            isRequired: isRequired
        )
    }
}

public struct APISkill: Codable, Sendable, Equatable {
    public let input: String
    public let output: String
    public let operation: String

    init(_ skill: Skill) {
        input = skill.input.rawValue
        output = skill.output.rawValue
        operation = skill.operation.rawValue
    }

    func domain(pointer: String) throws -> Skill {
        guard let input = Modality(rawValue: input),
              let output = Modality(rawValue: output),
              let operation = Operation(rawValue: operation)
        else {
            throw APIServiceError.validation("Unknown skill member.", pointer: pointer)
        }
        return Skill(input: input, output: output, operation: operation)
    }
}

public struct APISlotSource: Codable, Sendable, Equatable {
    public let kind: String
    public let fieldId: String?
    public let text: String?

    init(_ source: SlotSource) {
        switch source {
        case let .field(id):
            kind = "field"; fieldId = id.uuidString.lowercased(); text = nil
        case let .literal(value):
            kind = "literal"; fieldId = nil; text = value
        }
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> SlotSource {
        switch kind {
        case "field":
            guard let fieldId, text == nil else {
                throw APIServiceError.validation("Field source requires only fieldId.", pointer: pointer)
            }
            return .field(try parseUUID(fieldId, pointer + "/fieldId"))
        case "literal":
            guard let text, fieldId == nil else {
                throw APIServiceError.validation("Literal source requires only text.", pointer: pointer)
            }
            return .literal(text)
        default:
            throw APIServiceError.validation("Unknown slot source.", pointer: pointer + "/kind")
        }
    }
}

public struct APIPresentation: Codable, Sendable, Equatable {
    public let reveal: String
    public let media: String
    /// Present (true) only when the field name is shown as a caption.
    public let showsLabel: Bool?

    init(_ presentation: Presentation) {
        reveal = presentation.reveal.rawValue
        media = presentation.media.rawValue
        showsLabel = presentation.showsLabel ? true : nil
    }

    func domain(pointer: String) throws -> Presentation {
        guard let reveal = RevealMode(rawValue: reveal),
              let media = MediaBehavior(rawValue: media)
        else {
            throw APIServiceError.validation("Unknown presentation member.", pointer: pointer)
        }
        return Presentation(reveal: reveal, media: media, showsLabel: showsLabel ?? false)
    }
}

public struct APISlot: Codable, Sendable, Equatable {
    public let source: APISlotSource
    public let presentation: APIPresentation

    init(_ slot: Slot) {
        source = APISlotSource(slot.source)
        presentation = APIPresentation(slot.presentation)
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> Slot {
        Slot(
            source: try source.domain(parseUUID: parseUUID, pointer: pointer + "/source"),
            presentation: try presentation.domain(pointer: pointer + "/presentation")
        )
    }
}

public struct APITemplateComponent: Codable, Sendable, Equatable {
    public let id: String
    public let region: String
    public let purpose: String
    public let source: APISlotSource
    public let presentation: APIPresentation

    init(_ component: TemplateComponent) {
        id = component.id.uuidString.lowercased()
        region = component.region.rawValue
        purpose = component.purpose.rawValue
        source = APISlotSource(component.source)
        presentation = APIPresentation(component.presentation)
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> TemplateComponent {
        guard let region = ComponentRegion(rawValue: region) else {
            throw APIServiceError.validation("Unknown component region.", pointer: pointer + "/region")
        }
        guard let purpose = ComponentPurpose(rawValue: purpose) else {
            throw APIServiceError.validation("Unknown component purpose.", pointer: pointer + "/purpose")
        }
        return TemplateComponent(
            id: try parseUUID(id, pointer + "/id"),
            region: region,
            purpose: purpose,
            source: try source.domain(parseUUID: parseUUID, pointer: pointer + "/source"),
            presentation: try presentation.domain(pointer: pointer + "/presentation")
        )
    }
}

public struct APICondition: Codable, Sendable, Equatable {
    public let kind: String
    public let fieldId: String?
    public let conditions: [APICondition]?

    init(_ condition: SlotCondition) {
        switch condition {
        case let .fieldNotEmpty(id):
            kind = "fieldNotEmpty"; fieldId = id.uuidString.lowercased(); conditions = nil
        case let .fieldEmpty(id):
            kind = "fieldEmpty"; fieldId = id.uuidString.lowercased(); conditions = nil
        case let .all(values):
            kind = "all"; fieldId = nil; conditions = values.map(APICondition.init)
        case let .any(values):
            kind = "any"; fieldId = nil; conditions = values.map(APICondition.init)
        }
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> SlotCondition {
        switch kind {
        case "fieldNotEmpty":
            guard let fieldId, conditions == nil else { throw APIServiceError.validation("Invalid condition.", pointer: pointer) }
            return .fieldNotEmpty(try parseUUID(fieldId, pointer + "/fieldId"))
        case "fieldEmpty":
            guard let fieldId, conditions == nil else { throw APIServiceError.validation("Invalid condition.", pointer: pointer) }
            return .fieldEmpty(try parseUUID(fieldId, pointer + "/fieldId"))
        case "all":
            guard fieldId == nil, let conditions else { throw APIServiceError.validation("Invalid condition.", pointer: pointer) }
            return .all(try conditions.enumerated().map { try $0.element.domain(parseUUID: parseUUID, pointer: pointer + "/conditions/\($0.offset)") })
        case "any":
            guard fieldId == nil, let conditions else { throw APIServiceError.validation("Invalid condition.", pointer: pointer) }
            return .any(try conditions.enumerated().map { try $0.element.domain(parseUUID: parseUUID, pointer: pointer + "/conditions/\($0.offset)") })
        default:
            throw APIServiceError.validation("Unknown condition.", pointer: pointer + "/kind")
        }
    }
}

public struct APICardCreation: Codable, Sendable, Equatable {
    public let listIds: [String]
    public let startSuspended: Bool
    public let checkedFieldIds: [String]?
    /// Omitted when every selected list is a variation.
    public let progression: APIPracticeProgression?
    /// Omitted for the default, one new card from one item per study day.
    public let newCardsFromOneItem: APIItemIntroductionLimit?

    init(_ creation: CardCreation) {
        listIds = creation.listIDs.map { $0.uuidString.lowercased() }
        startSuspended = creation.startSuspended
        checkedFieldIds = creation.checkedFieldIDs?.map { $0.uuidString.lowercased() }
        progression = creation.progression.map(APIPracticeProgression.init)
        newCardsFromOneItem = creation.newCardsFromOneItem.map(APIItemIntroductionLimit.init)
    }

    func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> CardCreation {
        let lists = try listIds.enumerated().map { try parseUUID($0.element, pointer + "/listIds/\($0.offset)") }
        return try CardCreation(
            listIDs: lists,
            startSuspended: startSuspended,
            checkedFieldIDs: (checkedFieldIds ?? []).enumerated().map {
                try parseUUID($0.element, pointer + "/checkedFieldIds/\($0.offset)")
            },
            progression: progression?.domain(listIDs: lists, parseUUID: parseUUID, pointer: pointer + "/progression"),
            newCardsFromOneItem: newCardsFromOneItem?.domain(pointer: pointer + "/newCardsFromOneItem")
        )
    }
}

/// One selected list whose rows are ordered stages that unlock through performance.
public struct APIPracticeProgression: Codable, Sendable, Equatable {
    public let listId: String
    public let sharedProgressListIds: [String]?
    public let cleanAttempt: String?

    init(_ progression: PracticeProgressionSettings) {
        listId = progression.listID.uuidString.lowercased()
        sharedProgressListIds = progression.sharedProgressListIDs.map { $0.uuidString.lowercased() }
        cleanAttempt = progression.cleanAttempt
    }

    func domain(listIDs: [UUID], parseUUID: (String, String) throws -> UUID,
                pointer: String) throws -> PracticeProgressionSettings {
        let list = try parseUUID(listId, pointer + "/listId")
        guard listIDs.contains(list) else {
            throw APIServiceError.validation("Progression needs one of the setup's selected lists.",
                                             pointer: pointer + "/listId")
        }
        var shared: [UUID] = []
        for (offset, value) in (sharedProgressListIds ?? []).enumerated() {
            let id = try parseUUID(value, pointer + "/sharedProgressListIds/\(offset)")
            guard id != list, listIDs.contains(id), !shared.contains(id) else {
                throw APIServiceError.validation("Only the setup's variation lists can share progress, each once.",
                                                 pointer: pointer + "/sharedProgressListIds/\(offset)")
            }
            shared.append(id)
        }
        let clean = cleanAttempt?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PracticeProgressionSettings(listID: list, sharedProgressListIDs: shared,
                                           cleanAttempt: clean?.isEmpty == false ? cleanAttempt : nil)
    }
}

/// The **New cards from one item** setting of a Card setup.
public struct APIItemIntroductionLimit: Codable, Sendable, Equatable {
    public let mode: String
    public let perStudyDay: Int?

    init(_ limit: ItemIntroductionLimit) {
        switch limit {
        case .onePerStudyDay: mode = "onePerStudyDay"; perStudyDay = nil
        case let .perStudyDay(count): mode = "perStudyDay"; perStudyDay = count
        case .deckLimitOnly: mode = "deckLimitOnly"; perStudyDay = nil
        }
    }

    func domain(pointer: String) throws -> ItemIntroductionLimit {
        switch mode {
        case "onePerStudyDay", "deckLimitOnly":
            guard perStudyDay == nil else {
                throw APIServiceError.validation("Only perStudyDay mode takes a count.", pointer: pointer + "/perStudyDay")
            }
            return mode == "deckLimitOnly" ? .deckLimitOnly : .onePerStudyDay
        case "perStudyDay":
            guard let perStudyDay, (1...ItemIntroductionLimit.maximumPerStudyDay).contains(perStudyDay) else {
                throw APIServiceError.validation(
                    "New cards from one item needs 1 to \(ItemIntroductionLimit.maximumPerStudyDay) cards per study day.",
                    pointer: pointer + "/perStudyDay"
                )
            }
            return .perStudyDay(perStudyDay)
        default:
            throw APIServiceError.validation("Unknown introduction mode.", pointer: pointer + "/mode")
        }
    }
}

public struct APITemplateDefinition: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let layout: String?
    public let components: [APITemplateComponent]?
    public let prompt: [APISlot]
    public let answer: [APISlot]
    public let interaction: String
    public let skill: APISkill
    public let generateWhen: APICondition?
    public let fitStudyArea: Bool?
    public let cardCreation: APICardCreation?
    public let responseOverride: ResponseMode?

    init(_ template: Template) {
        id = template.id.uuidString.lowercased()
        name = template.name
        layout = template.layout.rawValue
        components = template.components.map(APITemplateComponent.init)
        prompt = template.prompt.slots.map(APISlot.init)
        answer = template.answer.slots.map(APISlot.init)
        interaction = template.interaction.rawValue
        skill = APISkill(template.skill)
        generateWhen = template.generateWhen.map(APICondition.init)
        fitStudyArea = template.fitStudyArea
        cardCreation = template.cardCreation.map(APICardCreation.init)
        responseOverride = template.responseOverride
    }

    package func domain(parseUUID: (String, String) throws -> UUID, pointer: String) throws -> Template {
        guard let interaction = Interaction(rawValue: interaction) else {
            throw APIServiceError.validation("Unknown interaction.", pointer: pointer + "/interaction")
        }
        let templateID = try parseUUID(id, pointer + "/id")
        let resolvedSkill = try skill.domain(pointer: pointer + "/skill")
        let condition = try generateWhen?.domain(parseUUID: parseUUID, pointer: pointer + "/generateWhen")
        let creation = try cardCreation?.domain(parseUUID: parseUUID, pointer: pointer + "/cardCreation")
        if let layout, let components {
            guard let layout = CardLayoutID(rawValue: layout) else {
                throw APIServiceError.validation("Unknown layout preset.", pointer: pointer + "/layout")
            }
            return Template(
                id: templateID,
                name: name,
                layout: layout,
                components: try components.enumerated().map {
                    try $0.element.domain(parseUUID: parseUUID, pointer: pointer + "/components/\($0.offset)")
                },
                interaction: interaction,
                skill: resolvedSkill,
                generateWhen: condition,
                fitStudyArea: fitStudyArea ?? false, cardCreation: creation, responseOverride: responseOverride
            )
        }
        guard layout == nil, components == nil else {
            throw APIServiceError.validation(
                "Provide layout and components together.",
                pointer: pointer
            )
        }
        return Template(
            id: templateID,
            name: name,
            prompt: Side(slots: try prompt.enumerated().map { try $0.element.domain(parseUUID: parseUUID, pointer: pointer + "/prompt/\($0.offset)") }),
            answer: Side(slots: try answer.enumerated().map { try $0.element.domain(parseUUID: parseUUID, pointer: pointer + "/answer/\($0.offset)") }),
            interaction: interaction,
            skill: resolvedSkill,
            generateWhen: condition,
            fitStudyArea: fitStudyArea ?? false, cardCreation: creation, responseOverride: responseOverride
        )
    }
}

public struct APIItemType: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let name: String
    public let fields: [APIFieldDefinition]
    public let templates: [APITemplateDefinition]
    public let provenance: String
    public let itemCount: Int
    public let lists: [APIListDefinition]?

    package func domain() throws -> ItemType {
        func uuid(_ value: String, _ pointer: String) throws -> UUID {
            guard let id = UUID(uuidString: value) else {
                throw APIServiceError.validation("Invalid item-type UUID.", pointer: pointer)
            }
            return id
        }
        return try ItemType(
            id: uuid(id, "/id"), name: name,
            fields: fields.map { try $0.domain(parseUUID: uuid, pointer: "/fields") },
            templates: templates.map { try $0.domain(parseUUID: uuid, pointer: "/templates") },
            lists: (lists ?? []).map { try $0.domain(parseUUID: uuid, pointer: "/lists") }
        )
    }

    init(_ itemType: ItemType, revision: Int, itemCount: Int, provenance: String = "library") {
        id = itemType.id.uuidString.lowercased()
        self.revision = revision
        name = itemType.name
        fields = itemType.fields.map(APIFieldDefinition.init)
        templates = itemType.templates.map(APITemplateDefinition.init)
        self.provenance = provenance
        self.itemCount = itemCount
        lists = itemType.lists.isEmpty ? nil : itemType.lists.map(APIListDefinition.init)
    }
}

struct DeckItemTypePolicyInput: Decodable {
    let inherits: Bool
    let itemTypeIds: [String]
    let defaultItemTypeId: String?
}
struct ItemTypeAvailabilityInput: Decodable { let availableEverywhere: Bool }

struct ItemTypeInput: Decodable {
    let deckId: String?
    let availableEverywhere: Bool?
    let id: String?
    let name: String
    let fields: [APIFieldDefinition]
    let templates: [APITemplateDefinition]
    let lists: [APIListDefinition]?
}

struct DuplicateItemTypeInput: Decodable {
    let name: String
}

public struct APIImpactSummary: Codable, Sendable, Equatable {
    public let affectedItemCount: Int
    public let affectedCardCount: Int
    public let affectedStudyResponseCount: Int
}

public struct APIItemTypePolicy: Codable, Sendable, Equatable {
    public let sourceDeckId: String?
    public let defaultItemTypeId: String?
    public let itemTypeIds: [String]
}

public struct APIMediaReservation: Codable, Sendable, Equatable {
    public let assetHash: String
    public let kind: String
    public let fileExtension: String
    public let byteSize: Int
    public let reservationId: String
    public let reservationExpiresAt: Date

    init(_ reserved: ReservedMediaAsset) {
        assetHash = reserved.reference.assetHash
        kind = reserved.reference.kind.rawValue
        fileExtension = reserved.reference.fileExtension
        byteSize = reserved.byteSize
        reservationId = reserved.reservationID.uuidString.lowercased()
        reservationExpiresAt = reserved.reservationExpiresAt
    }
}

public struct APIMediaMetadata: Codable, Sendable, Equatable {
    public let assetHash: String
    public let kind: String
    public let fileExtension: String
    public let byteSize: Int
    public let referenceCount: Int

    init(_ asset: MediaAsset) {
        assetHash = asset.hash
        kind = asset.kind.rawValue
        fileExtension = asset.fileExtension
        byteSize = asset.byteSize
        referenceCount = asset.refCount
    }
}

public struct APIChange: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64 { cursor }
    public let cursor: Int64
    public let transactionId: String
    public let sequence: Int
    public let type: String
    public let resourceType: String
    public let resourceId: String
    public let revision: Int
    public let tombstone: Bool
    public let occurredAt: Date

    init(_ change: LibraryChange) {
        cursor = change.cursor
        transactionId = change.transactionID.uuidString.lowercased()
        sequence = change.sequence
        type = change.eventType
        resourceType = change.resourceType
        resourceId = UUID(uuidString: change.resourceID)?.uuidString.lowercased()
            ?? change.resourceID
        revision = change.revision
        tombstone = change.isTombstone
        occurredAt = change.occurredAt
    }
}

public struct APIStudyResponse: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let cardId: String
    public let itemId: String
    public let assetHash: String
    public let contentType: String
    public let fileExtension: String
    public let byteSize: Int
    public let durationMs: Int
    public let capturedAt: Date
    public let submittedAt: Date
    public let sourceTitle: String

    init(_ response: StudyResponse, revision: Int) {
        id = response.id.uuidString.lowercased()
        self.revision = revision
        cardId = response.cardID.uuidString.lowercased()
        itemId = response.itemID.uuidString.lowercased()
        assetHash = response.mediaHash
        contentType = "audio/mp4"
        fileExtension = response.fileExtension
        byteSize = response.byteSize
        durationMs = response.durationMilliseconds
        capturedAt = response.capturedAt
        submittedAt = response.submittedAt
        sourceTitle = response.sourceTitle
    }
}

enum APIImportFormat: String, Decodable, CaseIterable, Sendable {
    case json, csv, portableDeck
}

struct APIImportFileDeclarationInput: Decodable {
    let relativePath: String
    let byteSize: Int
    let sha256: String
}

struct CreateImportJobInput: Decodable {
    let format: APIImportFormat
    let itemTypeId: String?
    let csvItemTypeName: String?
    let files: [APIImportFileDeclarationInput]
}

struct CommitImportJobInput: Decodable {
    let planToken: String
}

public struct APIImportFile: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let relativePath: String
    public let byteSize: Int
    public let sha256: String
    public let uploaded: Bool
}

public struct APITransferReport: Codable, Sendable, Equatable {
    public let itemCount: Int
    public let deckCount: Int
    public let createdItemTypeCount: Int
    public let reusedItemTypeCount: Int
    public let warnings: [String]
}

public struct APIImportJob: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let format: String
    public let state: String
    public let files: [APIImportFile]
    public let report: APITransferReport?
    public let planToken: String?
    public let createdAt: Date
    public let updatedAt: Date
}

struct CreateExportJobInput: Decodable {
    let format: String
    let deckId: String
}

public struct APIExportJob: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let revision: Int
    public let format: String
    public let deckId: String
    public let state: String
    public let byteSize: Int?
    public let sha256: String?
    public let createdAt: Date
    public let updatedAt: Date
}

struct APICursor: Codable, Sendable, Equatable {
    let route: String
    let offset: Int
    let libraryId: String

    func encoded(secret: String) throws -> String {
        let payload = try APIJSON.encoder.encode(self)
        let envelope = SignedAPICursor(
            payload: payload,
            signature: APICrypto.hmacSHA256Hex(key: Data(secret.utf8), data: payload)
        )
        return try APIJSON.encoder.encode(envelope)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(
        _ value: String,
        route: String,
        libraryId: String,
        secret: String
    ) throws -> APICursor {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard
            let data = Data(base64Encoded: base64),
            let envelope = try? APIJSON.decoder.decode(SignedAPICursor.self, from: data),
            APICrypto.hmacSHA256Hex(key: Data(secret.utf8), data: envelope.payload)
                == envelope.signature,
            let cursor = try? APIJSON.decoder.decode(APICursor.self, from: envelope.payload),
            cursor.route == route,
            cursor.libraryId == libraryId,
            cursor.offset >= 0
        else {
            throw APIServiceError.problem(
                status: 400,
                code: "invalid_cursor",
                title: "Invalid cursor",
                detail: "The cursor does not match this collection request."
            )
        }
        return cursor
    }
}

struct APIStudyResponseCursor: Codable, Sendable, Equatable {
    let route: String
    let submittedBefore: Date
    let submittedBeforeId: String
    let libraryId: String

    func encoded(secret: String) throws -> String {
        let payload = try APIJSON.encoder.encode(self)
        let envelope = SignedStudyResponseCursor(
            payload: payload,
            signature: APICrypto.hmacSHA256Hex(key: Data(secret.utf8), data: payload)
        )
        return try APIJSON.encoder.encode(envelope)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(
        _ value: String,
        route: String,
        libraryId: String,
        secret: String
    ) throws -> APIStudyResponseCursor {
        var base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard
            let data = Data(base64Encoded: base64),
            let envelope = try? APIJSON.decoder.decode(SignedStudyResponseCursor.self, from: data),
            APICrypto.hmacSHA256Hex(key: Data(secret.utf8), data: envelope.payload)
                == envelope.signature,
            let cursor = try? APIJSON.decoder.decode(APIStudyResponseCursor.self, from: envelope.payload),
            cursor.route == route,
            cursor.libraryId == libraryId,
            UUID(uuidString: cursor.submittedBeforeId) != nil
        else {
            throw APIServiceError.problem(
                status: 400,
                code: "invalid_cursor",
                title: "Invalid cursor",
                detail: "The cursor does not match this collection request."
            )
        }
        return cursor
    }
}

private struct SignedAPICursor: Codable {
    let payload: Data
    let signature: String
}

private struct SignedStudyResponseCursor: Codable {
    let payload: Data
    let signature: String
}

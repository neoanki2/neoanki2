import Foundation

/// Columns use the same field definitions and values as the rest of an item.
/// A nil sharedRows means each item supplies its own rows.
public struct ItemList: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var columns: [FieldDef]
    public var sharedRows: [ItemListRow]?

    public init(id: UUID = UUID(), name: String, columns: [FieldDef], sharedRows: [ItemListRow]? = nil) {
        self.id = id
        self.name = name
        self.columns = columns
        self.sharedRows = sharedRows
    }

    public func rows(in item: Item) -> [ItemListRow] {
        if let sharedRows { return sharedRows }
        guard case let .rows(rows)? = item.value(for: id) else { return [] }
        return rows
    }
}

public struct ItemListRow: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var values: [FieldValue]

    public init(id: UUID = UUID(), values: [FieldValue] = []) {
        self.id = id
        self.values = values
    }
}

public struct CardRowSelection: Codable, Equatable, Hashable, Sendable {
    public let listID: UUID
    public let rowID: UUID

    public init(listID: UUID, rowID: UUID) {
        self.listID = listID
        self.rowID = rowID
    }
}

public enum PromptFormat: String, Codable, CaseIterable, Sendable {
    case standard, cloze, imageOcclusion
}

public enum ResponseMode: String, Codable, CaseIterable, Sendable {
    case onYourOwn, type, choose, arrange, record, audioSubmission
}

public struct CardCreation: Codable, Equatable, Sendable {
    public var listIDs: [UUID]
    public var startSuspended: Bool
    public var checkedFieldIDs: [UUID]?
    /// One selected list whose rows are ordered stages that unlock through
    /// performance. Every other selected list is a variation, available from
    /// the start. Nil means every selected list is a variation.
    public var progression: PracticeProgressionSettings?
    /// How many new cards this Card Setup can introduce from one item per
    /// study day. Nil is `.onePerStudyDay`, the shared sibling rule; it is
    /// stored only when it differs, so existing data is unchanged.
    public var newCardsFromOneItem: ItemIntroductionLimit?

    public init(
        listIDs: [UUID] = [],
        startSuspended: Bool = false,
        checkedFieldIDs: [UUID] = [],
        progression: PracticeProgressionSettings? = nil,
        newCardsFromOneItem: ItemIntroductionLimit? = nil
    ) {
        self.listIDs = listIDs
        self.startSuspended = startSuspended
        self.checkedFieldIDs = checkedFieldIDs.isEmpty ? nil : checkedFieldIDs
        self.progression = progression
        self.newCardsFromOneItem = newCardsFromOneItem == .onePerStudyDay ? nil : newCardsFromOneItem
    }

    /// The effective introduction rule; nil storage means one per study day.
    public var introductionLimit: ItemIntroductionLimit { newCardsFromOneItem ?? .onePerStudyDay }

    /// Selected lists that are variations (everything except the progression list).
    public var variationListIDs: [UUID] { listIDs.filter { $0 != progression?.listID } }
}

/// Ordered practice stages within a Card Setup. See
/// `docs/proposals/practice-progression.md`.
public struct PracticeProgressionSettings: Codable, Equatable, Hashable, Sendable {
    /// The selected list whose authored row order is the forward path.
    public var listID: UUID
    /// Variation lists whose rows share one track, so one unlock applies to
    /// every row. Variation lists not listed here advance separately.
    public var sharedProgressListIDs: [UUID]
    /// The author's description of a clean attempt, shown with **Good**.
    public var cleanAttempt: String?

    public init(listID: UUID, sharedProgressListIDs: [UUID] = [], cleanAttempt: String? = nil) {
        self.listID = listID
        self.sharedProgressListIDs = sharedProgressListIDs
        self.cleanAttempt = cleanAttempt
    }

    private enum CodingKeys: String, CodingKey { case listID, sharedProgressListIDs, cleanAttempt }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        listID = try values.decode(UUID.self, forKey: .listID)
        sharedProgressListIDs = try values.decodeIfPresent([UUID].self, forKey: .sharedProgressListIDs) ?? []
        cleanAttempt = try values.decodeIfPresent(String.self, forKey: .cleanAttempt)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(listID, forKey: .listID)
        if !sharedProgressListIDs.isEmpty { try values.encode(sharedProgressListIDs, forKey: .sharedProgressListIDs) }
        try values.encodeIfPresent(cleanAttempt, forKey: .cleanAttempt)
    }
}

/// The **New cards from one item** setting of a Card Setup.
///
/// `.onePerStudyDay` is the shared sibling rule: a new card waits while a
/// relative was reviewed today, a learned relative is due, or an earlier new
/// relative is waiting. The other two cases are practice allowances: the
/// setup's cards for one item form their own introduction group, in which
/// only first grades during the current study day count.
public enum ItemIntroductionLimit: Equatable, Hashable, Sendable, Codable {
    case onePerStudyDay
    case perStudyDay(Int)
    case deckLimitOnly

    /// Suggested when an author enables Progression on a one-per-day setup.
    public static let progressionDefault = ItemIntroductionLimit.perStudyDay(6)
    public static let maximumPerStudyDay = 999

    /// True for the practice allowances that form a separate introduction group.
    public var isPracticeAllowance: Bool { self != .onePerStudyDay }

    /// The daily cap of a practice allowance; nil for deck-limit-only, and 1
    /// for the shared rule.
    public var dailyCap: Int? {
        switch self {
        case .onePerStudyDay: 1
        case let .perStudyDay(count): count
        case .deckLimitOnly: nil
        }
    }

    // Encoded as a bare value: "one", "deck", or an integer per-day count.
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let count = try? value.decode(Int.self) {
            self = .perStudyDay(count)
        } else {
            switch try value.decode(String.self) {
            case "one": self = .onePerStudyDay
            case "deck": self = .deckLimitOnly
            case let other:
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown introduction limit \(other).")
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .onePerStudyDay: try value.encode("one")
        case let .perStudyDay(count): try value.encode(count)
        case .deckLimitOnly: try value.encode("deck")
        }
    }
}

/// Shared by save, dry run and reconciliation. List order changes presentation
/// order, while the selected row for each list remains the same coordinate.
public struct CardGenerationKey: Hashable, Sendable {
    public let templateID: UUID
    public let clozeGroup: Int?
    public let occlusionGroup: Int?
    public let rows: [CardRowSelection]

    public init(_ card: Card) {
        templateID = card.templateID
        clozeGroup = card.clozeGroup
        occlusionGroup = card.occlusionGroup
        rows = card.rowSelections.sorted { $0.listID.uuidString < $1.listID.uuidString }
    }
}

/// Why one generated card starts or stops existing after an edit. Reasons are
/// derived from the same generation keys used by reconciliation, so editors
/// never recompute card identity on their own.
public enum CardCreationChangeReason: Hashable, Sendable {
    /// The Card setup did not exist before this edit.
    case cardSetupAdded
    /// The Card setup was removed from the item type.
    case cardSetupRemoved
    case clozeGroupAdded(Int)
    case clozeGroupRemoved(Int)
    case occlusionGroupAdded(Int)
    case occlusionGroupRemoved(Int)
    /// A list row is 1-based in the item's current row order, or 0 when it is
    /// unknown. `label` is the row's display text, such as "60 BPM", when the
    /// row has a value.
    case listRowAdded(list: String, row: Int, label: String? = nil)
    case listRowRemoved(list: String, row: Int, label: String? = nil)
    /// The Card setup's availability condition now holds for this item.
    case conditionMet
    /// The Card setup's availability condition no longer holds.
    case conditionNoLongerMet
}

public struct CardCreationChange: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case added, retired }

    public let kind: Kind
    public let key: CardGenerationKey
    /// The Card setup name at the time of the edit; nil when no type context was supplied.
    public let cardSetupName: String?
    public let reason: CardCreationChangeReason
    public let startsSuspended: Bool

    public init(kind: Kind, key: CardGenerationKey, cardSetupName: String?,
                reason: CardCreationChangeReason, startsSuspended: Bool = false) {
        self.kind = kind
        self.key = key
        self.cardSetupName = cardSetupName
        self.reason = reason
        self.startsSuspended = startsSuspended
    }
}

/// Optional naming context. Supplying the item types and items lets a preview
/// name each Card setup, blank, mask, and list row it adds or retires.
public struct CardCreationContext: Sendable {
    public let previousType: ItemType?
    public let updatedType: ItemType
    public let original: Item?
    public let updated: Item?

    public init(previousType: ItemType?, updatedType: ItemType, original: Item?, updated: Item?) {
        self.previousType = previousType
        self.updatedType = updatedType
        self.original = original
        self.updated = updated
    }
}

public struct CardCreationPreview: Equatable, Sendable {
    public let kept: Int
    public let added: Int
    public let retired: Int
    public let addedSuspended: Int
    /// Each added card, then each retired card, in generation order.
    public let changes: [CardCreationChange]

    public init(kept: Int = 0, added: Int = 0, retired: Int = 0, addedSuspended: Int = 0,
                changes: [CardCreationChange] = []) {
        self.kept = kept
        self.added = added
        self.retired = retired
        self.addedSuspended = addedSuspended
        self.changes = changes
    }

    /// The counted impact is the authorization contract. Descriptive changes
    /// derive from the same inputs and do not affect equality.
    public static func == (left: Self, right: Self) -> Bool {
        left.kept == right.kept && left.added == right.added
            && left.retired == right.retired && left.addedSuspended == right.addedSuspended
    }

    public static func + (left: Self, right: Self) -> Self {
        Self(kept: left.kept + right.kept, added: left.added + right.added,
             retired: left.retired + right.retired, addedSuspended: left.addedSuspended + right.addedSuspended,
             changes: left.changes + right.changes)
    }

    public init(existing: [Card], desired: [Card], context: CardCreationContext? = nil) {
        let existingKeys = Set(existing.map(CardGenerationKey.init))
        let desiredKeys = Set(desired.map(CardGenerationKey.init))
        var seen: Set<CardGenerationKey> = []
        let additions = desired.filter {
            let key = CardGenerationKey($0)
            return !existingKeys.contains(key) && seen.insert(key).inserted
        }
        seen = []
        let removals = existing.filter {
            let key = CardGenerationKey($0)
            return !desiredKeys.contains(key) && seen.insert(key).inserted
        }
        kept = existingKeys.intersection(desiredKeys).count
        added = additions.count
        retired = removals.count
        addedSuspended = additions.filter(\.isSuspended).count
        changes = additions.map { card in
            let key = CardGenerationKey(card)
            return CardCreationChange(
                kind: .added, key: key,
                cardSetupName: Self.setupName(key.templateID, context?.updatedType, context?.previousType),
                reason: Self.reason(adding: key, against: existingKeys, context: context),
                startsSuspended: card.isSuspended
            )
        } + removals.map { card in
            let key = CardGenerationKey(card)
            return CardCreationChange(
                kind: .retired, key: key,
                cardSetupName: Self.setupName(key.templateID, context?.previousType, context?.updatedType),
                reason: Self.reason(retiring: key, against: desiredKeys, context: context)
            )
        }
    }

    private static func setupName(_ templateID: UUID, _ primary: ItemType?, _ fallback: ItemType?) -> String? {
        (primary?.templates.first { $0.id == templateID } ?? fallback?.templates.first { $0.id == templateID })?.name
    }

    private static func reason(adding key: CardGenerationKey, against others: Set<CardGenerationKey>,
                               context: CardCreationContext?) -> CardCreationChangeReason {
        if let previous = context?.previousType, !previous.templates.contains(where: { $0.id == key.templateID }) {
            return .cardSetupAdded
        }
        return reason(for: key, others: others, type: context?.updatedType, item: context?.updated, adding: true)
    }

    private static func reason(retiring key: CardGenerationKey, against others: Set<CardGenerationKey>,
                               context: CardCreationContext?) -> CardCreationChangeReason {
        if let updated = context?.updatedType, !updated.templates.contains(where: { $0.id == key.templateID }) {
            return .cardSetupRemoved
        }
        return reason(for: key, others: others, type: context?.previousType ?? context?.updatedType,
                      item: context?.original, adding: false)
    }

    private static func reason(for key: CardGenerationKey, others: Set<CardGenerationKey>,
                               type: ItemType?, item: Item?, adding: Bool) -> CardCreationChangeReason {
        let sameSetup = others.filter { $0.templateID == key.templateID }
        for selection in key.rows where !sameSetup.contains(where: { $0.rows.contains(selection) }) {
            let list = type?.lists.first { $0.id == selection.listID }
            // Shared rows name a row even without an item.
            let rows = item.flatMap { list?.rows(in: $0) } ?? list?.sharedRows ?? []
            let index = rows.firstIndex { $0.id == selection.rowID }
            let position = index.map { $0 + 1 } ?? 0
            let label = index.flatMap { index in list.flatMap { rowLabel(rows[index], in: $0) } }
            let name = list?.name ?? "List"
            return adding
                ? .listRowAdded(list: name, row: position, label: label)
                : .listRowRemoved(list: name, row: position, label: label)
        }
        if let group = key.clozeGroup, !sameSetup.contains(where: { $0.clozeGroup == group }) {
            return adding ? .clozeGroupAdded(group) : .clozeGroupRemoved(group)
        }
        if let group = key.occlusionGroup, !sameSetup.contains(where: { $0.occlusionGroup == group }) {
            return adding ? .occlusionGroupAdded(group) : .occlusionGroupRemoved(group)
        }
        return adding ? .conditionMet : .conditionNoLongerMet
    }

    /// The row's display label, such as "60 BPM"; nil for a row without values.
    private static func rowLabel(_ row: ItemListRow, in list: ItemList) -> String? {
        let hasText = row.values.contains {
            !ItemDisplay.plainText(from: $0.value).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasText ? PracticeProgression.rowLabel(row, in: list) : nil
    }
}

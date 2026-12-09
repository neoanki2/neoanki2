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

    public init(listIDs: [UUID] = [], startSuspended: Bool = false, checkedFieldIDs: [UUID] = []) {
        self.listIDs = listIDs
        self.startSuspended = startSuspended
        self.checkedFieldIDs = checkedFieldIDs.isEmpty ? nil : checkedFieldIDs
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
    /// A list row is 1-based in the item's current row order.
    case listRowAdded(list: String, row: Int)
    case listRowRemoved(list: String, row: Int)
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
            let position = item.flatMap { item in
                list?.rows(in: item).firstIndex { $0.id == selection.rowID }
            }.map { $0 + 1 } ?? 0
            let name = list?.name ?? "List"
            return adding ? .listRowAdded(list: name, row: position) : .listRowRemoved(list: name, row: position)
        }
        if let group = key.clozeGroup, !sameSetup.contains(where: { $0.clozeGroup == group }) {
            return adding ? .clozeGroupAdded(group) : .clozeGroupRemoved(group)
        }
        if let group = key.occlusionGroup, !sameSetup.contains(where: { $0.occlusionGroup == group }) {
            return adding ? .occlusionGroupAdded(group) : .occlusionGroupRemoved(group)
        }
        return adding ? .conditionMet : .conditionNoLongerMet
    }
}

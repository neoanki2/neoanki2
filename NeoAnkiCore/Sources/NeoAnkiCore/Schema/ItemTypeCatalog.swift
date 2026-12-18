import Foundation

public struct IncludedItemTypeOwner: Sendable, Equatable {
    public let rootDeckID: UUID
    public let itemTypeID: UUID
    public let ordinal: Int

    public init(rootDeckID: UUID, itemTypeID: UUID, ordinal: Int) {
        self.rootDeckID = rootDeckID
        self.itemTypeID = itemTypeID
        self.ordinal = ordinal
    }
}

/// One explicitly declared item type in a deck's local authoring policy.
public struct DeckItemTypePolicyEntry: Sendable, Equatable {
    public let deckID: UUID
    public let itemTypeID: UUID
    public let ordinal: Int
    public let isDefault: Bool

    public init(deckID: UUID, itemTypeID: UUID, ordinal: Int, isDefault: Bool) {
        self.deckID = deckID
        self.itemTypeID = itemTypeID
        self.ordinal = ordinal
        self.isDefault = isDefault
    }
}

/// The nearest policy that applies to a selected deck.
public struct DeckItemTypePolicy: Sendable, Equatable {
    public let sourceDeckID: UUID
    public let itemTypes: [ItemType]
    public let defaultItemTypeID: UUID?

    public init(
        sourceDeckID: UUID,
        itemTypes: [ItemType],
        defaultItemTypeID: UUID?
    ) {
        self.sourceDeckID = sourceDeckID
        self.itemTypes = itemTypes
        self.defaultItemTypeID = defaultItemTypeID
    }

    public var automaticItemTypeID: UUID? {
        defaultItemTypeID ?? (itemTypes.count == 1 ? itemTypes[0].id : nil)
    }
}

/// Existing content that will share edits after a deck-provided item type is
/// adopted into the editable library catalog.
public struct ItemTypeEditingImpact: Sendable, Equatable {
    public let itemCount: Int
    public let deckCount: Int
    public let unassignedItemCount: Int
    public let deckPaths: [String]

    public init(itemCount: Int, deckCount: Int, unassignedItemCount: Int, deckPaths: [String] = []) {
        self.deckPaths = deckPaths
        self.itemCount = itemCount
        self.deckCount = deckCount
        self.unassignedItemCount = unassignedItemCount
    }
}

/// Populated fields whose stored values may no longer be usable after an item
/// type schema edit. Renames, reordering, and required-state changes are safe.
public struct ItemTypeSchemaChangeImpact: Sendable, Equatable {
    public let affectedItemCount: Int
    public let removedPopulatedFields: [String]
    public let typeChangedPopulatedFields: [String]
    public let listsLosingItemValues: [String]

    public init(
        affectedItemCount: Int,
        removedPopulatedFields: [String],
        typeChangedPopulatedFields: [String],
        listsLosingItemValues: [String] = []
    ) {
        self.affectedItemCount = affectedItemCount
        self.removedPopulatedFields = removedPopulatedFields
        self.typeChangedPopulatedFields = typeChangedPopulatedFields
        self.listsLosingItemValues = listsLosingItemValues
    }

    public var requiresConfirmation: Bool {
        affectedItemCount > 0
            && (!removedPopulatedFields.isEmpty || !typeChangedPopulatedFields.isEmpty || !listsLosingItemValues.isEmpty)
    }
}

/// Item type definitions grouped by the deck that includes them.
public struct IncludedItemTypeGroup: Sendable, Equatable, Identifiable {
    public let rootDeck: Deck
    public let deckPath: String
    public let itemTypes: [ItemType]

    public var id: UUID { rootDeck.id }

    public init(rootDeck: Deck, deckPath: String? = nil, itemTypes: [ItemType]) {
        self.rootDeck = rootDeck
        self.deckPath = deckPath ?? rootDeck.name
        self.itemTypes = itemTypes
    }
}

/// The user-facing item-type catalog. `itemTypes` are the unqualified,
/// reusable definitions; imported definitions are progressively disclosed.
public struct ItemTypeCatalog: Sendable, Equatable {
    public let needsOrganization: [ItemType]
    public let readOnlyIDs: Set<UUID>
    public let itemTypes: [ItemType]
    public let includedWithDecks: [IncludedItemTypeGroup]
    public let corruptions: [QuarantinedItemTypeDefinition]

    public init(
        itemTypes: [ItemType],
        includedWithDecks: [IncludedItemTypeGroup],
        corruptions: [QuarantinedItemTypeDefinition],
        needsOrganization: [ItemType] = [],
        readOnlyIDs: Set<UUID> = []
    ) {
        self.needsOrganization = needsOrganization
        self.readOnlyIDs = readOnlyIDs
        self.itemTypes = itemTypes
        self.includedWithDecks = includedWithDecks
        self.corruptions = corruptions
    }

    public var allItemTypes: [ItemType] {
        let included = includedWithDecks.flatMap(\.itemTypes)
        var byID: [UUID: ItemType] = [:]
        for itemType in itemTypes + included + needsOrganization {
            byID[itemType.id] = itemType
        }
        return byID.values
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

public extension ItemType {
    /// Creates an independent editable copy while preserving schema behavior.
    func duplicated(name: String? = nil) -> ItemType {
        let allFields = fields + lists.flatMap(\.columns)
        let fieldMap = Dictionary(uniqueKeysWithValues: allFields.map { ($0.id, UUID()) })
        func copyField(_ field: FieldDef) -> FieldDef {
            FieldDef(id: fieldMap[field.id]!, name: field.name, type: field.type, isRequired: field.isRequired)
        }
        let copiedFields = fields.map(copyField)
        let copiedLists = lists.map { list in
            ItemList(name: list.name, columns: list.columns.map(copyField),
                     sharedRows: list.sharedRows.map { remapListRows($0, columns: fieldMap) })
        }
        let listMap = Dictionary(uniqueKeysWithValues: zip(lists.map(\.id), copiedLists.map(\.id)))
        let copiedTemplates = templates.map { template in
            Template(
                id: UUID(),
                name: template.name,
                layout: template.layout,
                components: template.components.map { component in
                    TemplateComponent(
                        id: UUID(),
                        region: component.region,
                        purpose: component.purpose,
                        source: duplicatedSource(component.source, fieldMap: fieldMap),
                        presentation: component.presentation
                    )
                },
                interaction: template.interaction,
                skill: template.skill,
                generateWhen: template.generateWhen.map {
                    duplicatedCondition($0, fieldMap: fieldMap)
                },
                fitStudyArea: template.fitStudyArea,
                cardCreation: template.cardCreation.map {
                    CardCreation(listIDs: $0.listIDs.map { listMap[$0] ?? $0 }, startSuspended: $0.startSuspended,
                                 checkedFieldIDs: ($0.checkedFieldIDs ?? []).map { fieldMap[$0] ?? $0 },
                                 progression: $0.progression.map { progression in
                                     PracticeProgressionSettings(
                                         listID: listMap[progression.listID] ?? progression.listID,
                                         sharedProgressListIDs: progression.sharedProgressListIDs.map { listMap[$0] ?? $0 },
                                         cleanAttempt: progression.cleanAttempt
                                     )
                                 },
                                 newCardsFromOneItem: $0.newCardsFromOneItem)
                },
                responseOverride: template.responseOverride
            )
        }
        return ItemType(
            name: name ?? "\(self.name) Copy",
            fields: copiedFields,
            templates: copiedTemplates,
            lists: copiedLists
        )
    }
}

private func duplicatedSource(_ source: SlotSource, fieldMap: [UUID: UUID]) -> SlotSource {
    switch source {
    case let .field(id): .field(fieldMap[id] ?? id)
    case let .literal(value): .literal(value)
    }
}

func remapListRows(_ rows: [ItemListRow], columns: [UUID: UUID]) -> [ItemListRow] {
    rows.map { row in
        ItemListRow(id: row.id, values: row.values.map {
            FieldValue(fieldID: columns[$0.fieldID] ?? $0.fieldID, value: $0.value)
        })
    }
}

private func duplicatedCondition(
    _ condition: SlotCondition,
    fieldMap: [UUID: UUID]
) -> SlotCondition {
    switch condition {
    case let .fieldNotEmpty(id):
        .fieldNotEmpty(fieldMap[id] ?? id)
    case let .fieldEmpty(id):
        .fieldEmpty(fieldMap[id] ?? id)
    case let .all(children):
        .all(children.map { duplicatedCondition($0, fieldMap: fieldMap) })
    case let .any(children):
        .any(children.map { duplicatedCondition($0, fieldMap: fieldMap) })
    }
}

/// Visibility and protection are independent of a definition's schema identity.
public struct ItemTypeSettings: Codable, Sendable, Equatable {
    public let itemTypeID: UUID
    public var isShared: Bool
    public var isEditable: Bool
    public init(itemTypeID: UUID, isShared: Bool = false, isEditable: Bool = true) {
        self.itemTypeID = itemTypeID
        self.isShared = isShared
        self.isEditable = isEditable
    }
}

/// One atomic sync record owns a deck's complete override, including an empty set.
public struct DeckItemTypeSettings: Codable, Sendable, Equatable {
    public let deckID: UUID
    public var inherits: Bool
    public var itemTypeIDs: [UUID]
    public var defaultItemTypeID: UUID?
    public init(deckID: UUID, inherits: Bool = false, itemTypeIDs: [UUID] = [], defaultItemTypeID: UUID? = nil) {
        self.deckID = deckID
        self.inherits = inherits
        self.itemTypeIDs = itemTypeIDs
        self.defaultItemTypeID = defaultItemTypeID
    }
}

public struct AuthoringItemTypes: Sendable, Equatable {
    public let deckID: UUID?
    public let sourceDeckID: UUID?
    public let itemTypes: [ItemType]
    public let defaultItemTypeID: UUID?
    public let usesSharedFallback: Bool
    public init(deckID: UUID?, sourceDeckID: UUID?, itemTypes: [ItemType], defaultItemTypeID: UUID?, usesSharedFallback: Bool) {
        self.deckID = deckID
        self.sourceDeckID = sourceDeckID
        self.itemTypes = itemTypes
        self.defaultItemTypeID = defaultItemTypeID
        self.usesSharedFallback = usesSharedFallback
    }
    public var automaticItemTypeID: UUID? {
        defaultItemTypeID ?? (itemTypes.count == 1 ? itemTypes.first?.id : nil)
    }
}

/// Maps content between two structurally matching item types during import.
struct ItemTypeContentMapping {
    private let fieldIDs: [UUID: UUID]
    private let lists: [UUID: (id: UUID, columns: [UUID: UUID])]

    init(source: ItemType, destination: ItemType) {
        if source.id == destination.id, VocabularySet.supportsDefinition(source), VocabularySet.supportsDefinition(destination),
           (source.fields + source.lists.flatMap(\.columns)).allSatisfy({ destination.sourceField($0.id) == $0 }) {
            fieldIDs = Dictionary(uniqueKeysWithValues: source.fields.map { ($0.id, $0.id) })
            lists = Dictionary(uniqueKeysWithValues: source.lists.map { list in
                (list.id, (list.id, Dictionary(uniqueKeysWithValues: list.columns.map { ($0.id, $0.id) })))
            })
            return
        }
        fieldIDs = Dictionary(uniqueKeysWithValues: zip(source.fields.map(\.id), destination.fields.map(\.id)))
        lists = Dictionary(uniqueKeysWithValues: zip(source.lists, destination.lists).map { source, destination in
            (source.id, (destination.id, Dictionary(uniqueKeysWithValues: zip(source.columns.map(\.id), destination.columns.map(\.id)))))
        })
    }

    func fields(_ fields: [FieldValue]) throws -> [FieldValue] {
        try fields.map { field in
            if let id = fieldIDs[field.fieldID] {
                return FieldValue(fieldID: id, value: field.value)
            }
            guard let list = lists[field.fieldID], case let .rows(rows) = field.value else {
                throw DatabaseError.invalidItem("An imported item field could not be resolved.")
            }
            return FieldValue(fieldID: list.id, value: .rows(remapListRows(rows, columns: list.columns)))
        }
    }
}

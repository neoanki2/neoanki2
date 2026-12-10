import Foundation

extension ItemStore {
    func importGeneratedDeck(
        _ package: GeneratedDeckPackage,
        limits: PortableDeckLimits,
        now: Date,
        parentDeckID: UUID?
    ) async throws -> PortableDeckImportResult {
        // Prepared input is reusable; its compiled identifiers must never become
        // identities shared by two intentional creations. Receipts reconcile
        // retries before this allocation reaches persistence.
        let rootDeckID = UUID()
        let rootDeck = Deck(id: rootDeckID, name: package.rootDeck.name, parentID: nil,
                            newCardsPerDay: package.rootDeck.newCardsPerDay)
        let existingTypes = try await database.fetchAllItemTypes()
        let existingDigests = try Dictionary(
            uniqueKeysWithValues: existingTypes.map { ($0.id, try $0.portableSchemaDigest()) }
        )

        var typeMap: [UUID: ItemType] = [:]
        var resolvedByDigest: [String: ItemType] = [:]
        var createdTypes: [ItemType] = []
        var reusedTypeIDs: Set<UUID> = []
        for source in package.itemTypes {
            let digest = try source.portableSchemaDigest()
            if let resolved = resolvedByDigest[digest] {
                typeMap[source.id] = resolved
                reusedTypeIDs.insert(resolved.id)
                continue
            }
            if let existing = existingTypes
                .filter({ existingDigests[$0.id] == digest })
                .sorted(by: { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() })
                .first
            {
                typeMap[source.id] = existing
                resolvedByDigest[digest] = existing
                reusedTypeIDs.insert(existing.id)
            } else {
                let created = source.duplicated(name: source.name)
                typeMap[source.id] = created
                resolvedByDigest[digest] = created
                createdTypes.append(created)
            }
        }

        let sourceTypes = Dictionary(uniqueKeysWithValues: package.itemTypes.map { ($0.id, $0) })
        var importedItems: [PortableDeckPersistedItem] = []
        importedItems.reserveCapacity(package.items.count)
        // Declaration order is the only sequence available to builders. Give
        // each item a distinct, already-due timestamp so browse and first-study
        // ordering survive portable export's millisecond timestamps.
        let orderingStep: TimeInterval = 0.001
        let firstCreatedAt = now.addingTimeInterval(
            -Double(max(package.items.count - 1, 0)) * orderingStep
        )
        for (ordinal, item) in package.items.enumerated() {
            guard let sourceType = sourceTypes[item.itemTypeID],
                  let destinationType = typeMap[item.itemTypeID],
                  sourceType.fields.count == destinationType.fields.count else {
                throw GeneratedDeckError(code: "GD100", message: "A generated item type could not be resolved.")
            }
            let mappedFields: [FieldValue]
            do {
                mappedFields = try ItemTypeContentMapping(source: sourceType, destination: destinationType)
                    .fields(item.fields)
            } catch {
                throw GeneratedDeckError(code: "GD101", message: "A generated item field could not be resolved.")
            }
            let orderedAt = firstCreatedAt.addingTimeInterval(Double(ordinal) * orderingStep)
            importedItems.append(.init(
                item: Item(id: UUID(), itemTypeID: destinationType.id, fields: mappedFields,
                           tags: item.tags, deckID: rootDeckID),
                createdAt: orderedAt,
                updatedAt: now
            ))
        }

        guard package.itemTypes.count <= limits.maximumItemTypes,
              importedItems.count <= limits.maximumItems else {
            throw PortableDeckError.limitExceeded("Generated deck exceeds import limits.")
        }

        // The root deck is new, so it owns exactly the distinct resolved types.
        var seenIncludedTypeIDs: Set<UUID> = []
        let includedItemTypes = package.itemTypes.compactMap { source -> UUID? in
            guard let localID = typeMap[source.id]?.id,
                  seenIncludedTypeIDs.insert(localID).inserted else { return nil }
            return localID
        }.enumerated().map { ordinal, itemTypeID in
            IncludedItemTypeOwner(rootDeckID: rootDeckID, itemTypeID: itemTypeID, ordinal: ordinal)
        }
        var orderedPolicyIDs: [UUID] = []
        var defaultPolicyIDs: Set<UUID> = []
        for entry in package.itemTypePolicies.sorted(by: { $0.ordinal < $1.ordinal }) {
            guard let localID = typeMap[entry.itemTypeID]?.id else { continue }
            if !orderedPolicyIDs.contains(localID) { orderedPolicyIDs.append(localID) }
            if entry.isDefault { defaultPolicyIDs.insert(localID) }
        }
        let policies = orderedPolicyIDs.enumerated().map { ordinal, itemTypeID in
            DeckItemTypePolicyEntry(deckID: rootDeckID, itemTypeID: itemTypeID, ordinal: ordinal,
                                    isDefault: defaultPolicyIDs.contains(itemTypeID))
        }
        let result = PortableDeckImportResult(deckIDs: [rootDeckID], itemCount: importedItems.count,
            createdItemTypeCount: createdTypes.count, reusedItemTypeCount: reusedTypeIDs.count)
        try await database.importPortableDeck(
            .init(
                attachmentDeckID: nil,
                itemTypes: createdTypes,
                libraryItemTypeIDs: [],
                decks: [rootDeck],
                items: importedItems,
                mappings: [],
                includedItemTypes: includedItemTypes,
                itemTypePolicies: policies,
                rootPlacement: parentDeckID.map { .init(rootID: rootDeckID, parentID: $0) },
                expectedItemTypes: existingTypes.filter { reusedTypeIDs.contains($0.id) }
            ),
            now: now,
            initialDueDates: Dictionary(
                uniqueKeysWithValues: importedItems.map { ($0.item.id, $0.createdAt) }
            ), result: result
        )
        return result
    }
}

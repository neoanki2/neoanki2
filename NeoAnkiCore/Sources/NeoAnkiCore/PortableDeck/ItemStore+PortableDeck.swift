import Foundation

extension ItemStore {
    func portableDeckSnapshot(
        rootDeckID: UUID,
        limits: PortableDeckLimits,
        resolver: any PortableDeckTypeResolver
    ) async throws -> PortableDeckPackage {
        let librarySnapshot = try await database.portableDeckLibrarySnapshot(
            rootDeckID: rootDeckID
        )
        let allDecks = librarySnapshot.decks
        guard allDecks.contains(where: { $0.id == rootDeckID }) else {
            throw DatabaseError.deckNotFound(rootDeckID)
        }
        let summaries = allDecks.map {
            DeckSummary(id: $0.id, name: $0.name, parentID: $0.parentID, itemCount: 0, dueCount: 0)
        }
        let selectedIDs = DeckTree.descendantIDs(of: rootDeckID, in: summaries)
        guard selectedIDs.count <= limits.maximumDecks else {
            throw PortableDeckError.limitExceeded("Selected hierarchy contains too many decks.")
        }
        let byID = Dictionary(uniqueKeysWithValues: allDecks.map { ($0.id, $0) })
        let selectedDecks = allDecks
            .filter { selectedIDs.contains($0.id) }
            .sorted {
                deckDepth($0.id, root: rootDeckID, byID: byID)
                    < deckDepth($1.id, root: rootDeckID, byID: byID)
            }
            .map { deck in
                Deck(id: deck.id, name: deck.name, parentID: deck.id == rootDeckID ? nil : deck.parentID)
            }
        let persisted = librarySnapshot.items
        guard persisted.count <= limits.maximumItems else {
            throw PortableDeckError.limitExceeded("Selected hierarchy contains too many items.")
        }

        var exportedSettings = librarySnapshot.deckTypeSettings.filter { selectedIDs.contains($0.deckID) && $0.deckID != rootDeckID }
        let configurations = Dictionary(uniqueKeysWithValues: librarySnapshot.deckTypeSettings.map { ($0.deckID, $0) })
        let legacyPolicies = Dictionary(grouping: librarySnapshot.itemTypePolicies, by: \.deckID)
        var source: UUID? = rootDeckID
        var settingsVisited: Set<UUID> = []
        while let id = source, settingsVisited.insert(id).inserted {
            if let value = configurations[id], !value.inherits {
                exportedSettings.append(.init(deckID: rootDeckID, itemTypeIDs: value.itemTypeIDs, defaultItemTypeID: value.defaultItemTypeID))
                break
            }
            if configurations[id] == nil, let legacy = legacyPolicies[id], !legacy.isEmpty {
                exportedSettings.append(.init(deckID: rootDeckID, itemTypeIDs: legacy.sorted { $0.ordinal < $1.ordinal }.map(\.itemTypeID), defaultItemTypeID: legacy.first(where: \.isDefault)?.itemTypeID))
                break
            }
            source = byID[id]?.parentID
        }
        let explicitPoliciesByDeck = Dictionary(
            grouping: librarySnapshot.itemTypePolicies,
            by: \.deckID
        )
        var rootPolicySourceID: UUID? = rootDeckID
        var visited: Set<UUID> = []
        while let candidateID = rootPolicySourceID,
              visited.insert(candidateID).inserted,
              explicitPoliciesByDeck[candidateID]?.isEmpty != false {
            rootPolicySourceID = byID[candidateID]?.parentID
        }
        let inheritedRootPolicy = rootPolicySourceID
            .flatMap { explicitPoliciesByDeck[$0] }?
            .sorted { $0.ordinal < $1.ordinal } ?? []
        let directlyUsedTypeIDs = Set(persisted.map(\.item.itemTypeID))
        let rootPolicy: [DeckItemTypePolicyEntry]
        if inheritedRootPolicy.isEmpty {
            let sorted = directlyUsedTypeIDs.sorted { $0.uuidString < $1.uuidString }
            rootPolicy = sorted.enumerated().map { ordinal, itemTypeID in
                DeckItemTypePolicyEntry(
                    deckID: rootDeckID,
                    itemTypeID: itemTypeID,
                    ordinal: ordinal,
                    isDefault: sorted.count == 1
                )
            }
        } else {
            rootPolicy = inheritedRootPolicy.enumerated().map { ordinal, entry in
                DeckItemTypePolicyEntry(
                    deckID: rootDeckID,
                    itemTypeID: entry.itemTypeID,
                    ordinal: ordinal,
                    isDefault: entry.isDefault
                )
            }
        }
        let descendantPolicies = librarySnapshot.itemTypePolicies.filter {
            $0.deckID != rootDeckID && selectedIDs.contains($0.deckID)
        }
        let exportedPolicies = rootPolicy + descendantPolicies
        let ownedTypeIDs = Set(librarySnapshot.includedItemTypes.compactMap {
            selectedIDs.contains($0.rootDeckID) ? $0.itemTypeID : nil
        })
        let typeIDs = directlyUsedTypeIDs
            .union(ownedTypeIDs)
            .union(exportedPolicies.map(\.itemTypeID))
            .union(exportedSettings.flatMap(\.itemTypeIDs))
        guard typeIDs.count <= limits.maximumItemTypes else {
            throw PortableDeckError.limitExceeded("Selected hierarchy references too many item types.")
        }
        var types: [PortableDeckTypeRecord] = []
        let sourceLibraryID = librarySnapshot.libraryID
        let availableTypes = Dictionary(uniqueKeysWithValues:
            librarySnapshot.itemTypes.map { ($0.id, $0) }
        )
        let mappingsByLocalID = Dictionary(grouping:
            librarySnapshot.mappings,
            by: \.localTypeID
        )
        for typeID in typeIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let itemType = availableTypes[typeID] else {
                throw PortableDeckError.invalidPackage("A referenced item type is unavailable.")
            }
            guard itemType.fields.count <= limits.maximumFieldsPerType,
                  itemType.templates.count <= limits.maximumTemplatesPerType else {
                throw PortableDeckError.limitExceeded("A referenced item type exceeds format limits.")
            }
            let mappedOrigin = mappingsByLocalID[itemType.id]?.first
            types.append(.init(
                itemType: itemType,
                originLibraryID: mappedOrigin?.originLibraryID ?? sourceLibraryID,
                originTypeID: mappedOrigin?.originTypeID ?? itemType.id,
                digest: try resolver.digest(for: itemType)
            ))
        }

        let records = persisted.map {
            PortableDeckPersistedItem(item: $0.item, createdAt: $0.createdAt, updatedAt: $0.updatedAt)
        }
        guard records.allSatisfy({
            $0.item.tags.count <= limits.maximumTagsPerItem
                && $0.item.tags.allSatisfy {
                    $0.utf8.count <= 1_024
                        && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
        }) else {
            throw PortableDeckError.limitExceeded("An exported item has invalid or excessive tags.")
        }
        let references = records
            .flatMap(\.item.fields)
            .flatMap(\.value.mediaReferences)
        let uniqueReferences = Dictionary(grouping: references, by: \.assetHash)
            .compactMapValues(\.first)
        guard uniqueReferences.count <= limits.maximumMediaAssets else {
            throw PortableDeckError.limitExceeded("Selected hierarchy references too many media assets.")
        }
        if !references.isEmpty, mediaStore == nil {
            throw PortableDeckError.mediaUnavailable
        }

        var media: [PortableDeckMediaRecord] = []
        var totalBytes: Int64 = 0
        for hash in uniqueReferences.keys.sorted() {
            guard let ref = uniqueReferences[hash], let mediaStore = self.mediaStore else { continue }
            let descriptor = try await mediaStore.descriptor(for: ref)
            let (newTotal, overflow) = totalBytes.addingReportingOverflow(Int64(descriptor.byteSize))
            guard !overflow, newTotal <= limits.maximumTotalMediaBytes else {
                throw PortableDeckError.limitExceeded("Selected hierarchy contains too much media.")
            }
            let url = try await mediaStore.resolve(ref)
            totalBytes = newTotal
            media.append(.init(descriptor: descriptor, fileURL: url))
        }
        let usesExtendedSpans = records.contains { record in
            record.item.fields.contains { $0.value.requiresPortableRichTextVersion10 }
        } || types.contains { record in
            record.itemType.lists.contains { list in
                (list.sharedRows ?? []).contains { row in
                    row.values.contains { $0.value.requiresPortableRichTextVersion10 }
                }
            }
        }
        // Write the oldest version that can represent the deck, so it stays
        // importable by earlier NeoAnki2 builds whenever possible.
        let usesVersion11Media = media.contains {
            PortableDeck.version11MediaExtensions.contains($0.descriptor.fileExtension)
        }
        let usesVersion12Content = records.contains { record in
            record.item.fields.contains { $0.value.requiresPortableVersion12 }
        } || types.contains { record in
            let itemType = record.itemType
            return (itemType.fields + itemType.lists.flatMap(\.columns)).contains { $0.type == .document }
                || itemType.lists.contains { ContentValue.rows($0.sharedRows ?? []).requiresPortableVersion12 }
                || itemType.templates.contains { $0.components.contains(where: \.presentation.showsLabel) }
        }
        let usesVersion13Progression = types.contains { record in
            record.itemType.templates.contains { $0.cardCreation?.requiresPortableVersion13 == true }
        }
        return .init(
            formatVersion: usesVersion13Progression ? 13
                : usesVersion12Content ? 12 : usesVersion11Media ? 11 : usesExtendedSpans ? 10 : 9,
            sourceLibraryID: sourceLibraryID,
            rootDeckID: rootDeckID,
            decks: selectedDecks,
            types: types,
            items: records,
            media: media,
            itemTypePolicies: exportedPolicies, deckTypeSettings: exportedSettings
        )
    }

    func importPortableDeck(
        _ incomingPackage: consuming PortableDeckPackage,
        limits: PortableDeckLimits,
        resolver: any PortableDeckTypeResolver,
        conflictResolution: PortableDeckTypeConflictResolution,
        now: Date
    ) async throws -> PortableDeckImportResult {
        var package = incomingPackage
        let existingTypes = try await database.fetchAllItemTypes()
        let existingDigests = try Dictionary(
            uniqueKeysWithValues: existingTypes.map { ($0.id, try resolver.digest(for: $0)) }
        )
        let allMappings = try await database.allPortableItemTypeMappings()
        let mappingsByOrigin = Dictionary(grouping: allMappings) {
            "\($0.originLibraryID.uuidString.lowercased())/\($0.originTypeID.uuidString.lowercased())"
        }

        var typeMap: [UUID: ItemType] = [:]
        var createdTypes: [ItemType] = []
        var expandedVocabularyPreset: ItemType?
        var expectedVocabularyPreset: ItemType?
        var reusedCount = 0
        // Recompute instead of trusting the package's claimed digest. Packages
        // written by earlier format versions are verified against the
        // canonicalization their exporter used, then carry the current digest
        // so matching against local types compares like with like.
        var claimedDigests: [UUID: String] = [:]
        for index in package.types.indices {
            let record = package.types[index]
            let actualDigest = try resolver.digest(for: record.itemType)
            let expectedDigest = try record.formatVersion.flatMap { version in
                try PortableItemTypeIdentity.legacySchemaDigest(
                    of: record.itemType, formatVersion: version, storedSides: record.storedSides
                )
            } ?? actualDigest
            guard expectedDigest == record.digest else {
                throw PortableDeckError.invalidPackage("An item type digest is invalid.")
            }
            claimedDigests[record.itemType.id] = record.digest
            package.types[index].digest = actualDigest
        }
        for record in package.types {
            let claimedDigest = claimedDigests[record.itemType.id] ?? record.digest
            let originKey =
                "\(record.originLibraryID.uuidString.lowercased())/\(record.originTypeID.uuidString.lowercased())"
            let originMappings = mappingsByOrigin[originKey] ?? []
            // A library that imported this legacy package earlier recorded its claimed digest.
            if let exactMapping = originMappings.first(where: {
                $0.digest == record.digest || $0.digest == claimedDigest
            }),
               let existing = existingTypes.first(where: {
                   $0.id == exactMapping.localTypeID && existingDigests[$0.id] == record.digest
               }) {
                typeMap[record.itemType.id] = existing
                reusedCount += 1
                continue
            }
            // Extra setups require their own row fields, so optional additions
            // can share the standard Vocabulary Set without changing the existing cards.
            let source = record.itemType
            if let existing = existingTypes.first(where: { $0.id == source.id }),
               existing != source, let expanded = VocabularySet.extending(existing, with: source) {
                if expanded != existing { expandedVocabularyPreset = expanded }
                expectedVocabularyPreset = existing
                typeMap[source.id] = expanded
                reusedCount += 1
                continue
            }
            if let conflict = originMappings.first {
                switch conflictResolution {
                case .reject:
                    throw PortableDeckError.typeConflict(
                        origin: originKey,
                        existingDigest: existingDigests[conflict.localTypeID] ?? conflict.digest,
                        importedDigest: record.digest
                    )
                case .useMatchingSchema:
                    guard let existing = existingTypes
                        .filter({ existingDigests[$0.id] == record.digest })
                        .sorted(by: {
                            $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased()
                        })
                        .first
                    else {
                        throw PortableDeckError.typeConflict(
                            origin: originKey,
                            existingDigest: existingDigests[conflict.localTypeID] ?? conflict.digest,
                            importedDigest: record.digest
                        )
                    }
                    typeMap[record.itemType.id] = existing
                    reusedCount += 1
                    continue
                case .importAsDistinctRevision:
                    let created = record.itemType.duplicated(name: record.itemType.name)
                    typeMap[record.itemType.id] = created
                    createdTypes.append(created)
                    continue
                }
            }
            if let existing = existingTypes.first(where: {
                $0.id == record.itemType.id && existingDigests[$0.id] == record.digest
            }) {
                typeMap[record.itemType.id] = existing
                reusedCount += 1
            } else if let existing = existingTypes
                .filter({ existingDigests[$0.id] == record.digest })
                .sorted(by: { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() })
                .first {
                typeMap[record.itemType.id] = existing
                reusedCount += 1
            } else {
                // The Vocabulary Set preset's IDs connect imported examples to
                // Known Words and its typed answer evaluator.
                let isVocabularyPreset = VocabularySet.supportsDefinition(source) || source == VocabularySet.legacyItemType
                let canKeepPresetID = isVocabularyPreset && !existingTypes.contains { $0.id == source.id }
                let created = canKeepPresetID ? source : source.duplicated(name: source.name)
                typeMap[source.id] = created
                createdTypes.append(created)
            }
        }

        var deckMap: [UUID: UUID] = [:]
        for deck in package.decks { deckMap[deck.id] = UUID() }
        let importedDecks = try package.decks.map { deck -> Deck in
            guard let id = deckMap[deck.id] else {
                throw PortableDeckError.invalidPackage("Deck mapping failed.")
            }
            let parentID = try deck.parentID.map { oldParent -> UUID in
                guard let mapped = deckMap[oldParent] else {
                    throw PortableDeckError.invalidPackage("Deck parent mapping failed.")
                }
                return mapped
            }
            return Deck(id: id, name: deck.name, parentID: parentID)
        }

        guard package.items.count <= limits.maximumItems else {
            throw PortableDeckError.limitExceeded("Portable deck contains too many items.")
        }
        // Links between items of this file follow them to their new
        // identifiers; links to anything else keep their text only.
        var itemIDMap: [UUID: UUID] = [:]
        for record in package.items { itemIDMap[record.item.id] = UUID() }
        guard itemIDMap.count == package.items.count else {
            throw PortableDeckError.invalidPackage("Item identifiers are not unique.")
        }
        let contentMappings = Dictionary(uniqueKeysWithValues: package.types.compactMap { record in
            typeMap[record.itemType.id].map { destination in
                (record.itemType.id, ItemTypeContentMapping(source: record.itemType, destination: destination))
            }
        })
        for index in package.items.indices {
            let record = package.items[index]
            guard let type = typeMap[record.item.itemTypeID],
                  let oldDeckID = record.item.deckID,
                  let deckID = deckMap[oldDeckID]
            else { throw PortableDeckError.invalidPackage("Item references are invalid.") }
            guard let mapping = contentMappings[record.item.itemTypeID] else {
                throw PortableDeckError.invalidPackage("Item source type is missing.")
            }
            var mappedFields: [FieldValue]
            do { mappedFields = try mapping.fields(record.item.fields) }
            catch { throw PortableDeckError.invalidPackage("Item field ordinal is invalid.") }
            mappedFields = mappedFields.map { field in
                FieldValue(fieldID: field.fieldID, value: remappingInternalLinks(in: field.value, itemIDs: itemIDMap))
            }
            try validatePortableFields(mappedFields.filter { field in type.fields.contains { $0.id == field.fieldID } }, against: type)
            try Self.validateContent(Item(itemTypeID: type.id, fields: mappedFields), against: type)
            guard let importedItemID = itemIDMap[record.item.id] else {
                throw PortableDeckError.invalidPackage("Item mapping failed.")
            }
            package.items[index] = .init(
                item: Item(
                    id: importedItemID,
                    itemTypeID: type.id,
                    fields: mappedFields,
                    tags: record.item.tags,
                    deckID: deckID
                ),
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
        }

        let reservationScope = UUID()
        do {
            var reservationIDs: [String: UUID] = [:]
            if !package.media.isEmpty, mediaStore == nil {
                throw PortableDeckError.mediaUnavailable
            }
            for record in package.media {
                guard let mediaStore else { break }
                let ref = try await mediaStore.ingestVerifiedPortableFile(
                    url: record.fileURL,
                    expected: record.descriptor,
                    kind: record.descriptor.kind,
                    reservationScope: reservationScope
                )
                guard ref.assetHash == record.descriptor.hash, let reservationID = ref.reservationID else {
                    throw PortableDeckError.invalidPackage("Media hash changed while staging import.")
                }
                reservationIDs[ref.assetHash] = reservationID
            }
            for index in package.items.indices {
                let record = package.items[index]
                package.items[index] = .init(
                    item: itemByApplyingReservations(record.item, reservationIDs: reservationIDs),
                    createdAt: record.createdAt,
                    updatedAt: record.updatedAt
                )
            }

            guard let importedRootDeckID = deckMap[package.rootDeckID] else {
                throw PortableDeckError.invalidPackage("Root deck mapping failed.")
            }
            let resolvedTypeIDs = Set(typeMap.values.map(\.id))
            let includedItemTypes: [IncludedItemTypeOwner]
            let libraryItemTypeIDs: Set<UUID>
            let itemTypePolicies: [DeckItemTypePolicyEntry]
            if package.formatVersion >= 1 {
                libraryItemTypeIDs = []
                includedItemTypes = resolvedTypeIDs
                    .sorted { $0.uuidString < $1.uuidString }
                    .enumerated()
                    .map { ordinal, itemTypeID in
                        IncludedItemTypeOwner(
                            rootDeckID: importedRootDeckID,
                            itemTypeID: itemTypeID,
                            ordinal: ordinal
                        )
                    }
                itemTypePolicies = try Dictionary(
                    grouping: package.itemTypePolicies,
                    by: \.deckID
                ).values.flatMap { sourceEntries -> [DeckItemTypePolicyEntry] in
                    guard let sourceDeckID = sourceEntries.first?.deckID,
                          let deckID = deckMap[sourceDeckID] else { return [] }
                    var orderedIDs: [UUID] = []
                    var defaultIDs: Set<UUID> = []
                    for entry in sourceEntries.sorted(by: { $0.ordinal < $1.ordinal }) {
                        guard let itemTypeID = typeMap[entry.itemTypeID]?.id else {
                            throw PortableDeckError.invalidPackage(
                                "Deck item-type policy mapping failed."
                            )
                        }
                        if !orderedIDs.contains(itemTypeID) {
                            orderedIDs.append(itemTypeID)
                        }
                        if entry.isDefault {
                            defaultIDs.insert(itemTypeID)
                        }
                    }
                    return orderedIDs.enumerated().map { ordinal, itemTypeID in
                        DeckItemTypePolicyEntry(
                            deckID: deckID,
                            itemTypeID: itemTypeID,
                            ordinal: ordinal,
                            isDefault: defaultIDs.contains(itemTypeID)
                        )
                    }
                }
            } else {
                libraryItemTypeIDs = resolvedTypeIDs
                includedItemTypes = []
                itemTypePolicies = []
            }

            let result = PortableDeckImportResult(deckIDs: [importedRootDeckID], itemCount: package.items.count,
                createdItemTypeCount: createdTypes.count, reusedItemTypeCount: reusedCount)
            // Start with fresh, already-due cards in source creation order.
            // The stable sort keeps the transfer's row order when timestamps tie.
            let orderedItems = package.items.sorted { $0.createdAt < $1.createdAt }
            let initialDueDates = Dictionary(uniqueKeysWithValues: orderedItems.enumerated().map { index, record in
                let due = now.addingTimeInterval(Double(index + 1 - orderedItems.count) / 1_000)
                return (record.item.id, due)
            })
            try await database.importPortableDeck(
                .init(
                    itemTypes: createdTypes,
                    libraryItemTypeIDs: libraryItemTypeIDs,
                    decks: importedDecks,
                    items: package.items,
                    mappings: package.types.compactMap { record in
                        guard let local = typeMap[record.itemType.id] else { return nil }
                        return .init(
                            originLibraryID: record.originLibraryID,
                            originTypeID: record.originTypeID,
                            digest: record.digest,
                            localTypeID: local.id
                        )
                    },
                    includedItemTypes: includedItemTypes,
                    itemTypePolicies: itemTypePolicies,
                    deckTypeSettings: package.deckTypeSettings.compactMap { value in
                        guard let deckID = deckMap[value.deckID] else { return nil }
                        return .init(deckID: deckID, inherits: value.inherits, itemTypeIDs: value.itemTypeIDs.compactMap { typeMap[$0]?.id }, defaultItemTypeID: value.defaultItemTypeID.flatMap { typeMap[$0]?.id })
                    },
                    expectedItemTypes: expectedVocabularyPreset.map { [$0] } ?? []
                ),
                now: now, initialDueDates: initialDueDates, result: result,
                expandedVocabularyPreset: expandedVocabularyPreset
            )
            // The import has committed; cleanup cannot turn it into a failed
            // operation and invite a duplicate import on retry.
            try? await mediaStore?.releaseReservations(scopeID: reservationScope)
            return result
        } catch {
            try? await mediaStore?.rollbackReservations(scopeID: reservationScope)
            throw error
        }
    }
}

private func validatePortableFields(_ fields: [FieldValue], against itemType: ItemType) throws {
    let definitions = Dictionary(uniqueKeysWithValues: itemType.fields.map { ($0.id, $0) })
    guard fields.count <= definitions.count,
          Set(fields.map(\.fieldID)).count == fields.count,
          fields.allSatisfy({ definitions[$0.fieldID] != nil })
    else { throw PortableDeckError.invalidPackage("Item fields do not match their item type.") }
    for field in fields {
        guard let definition = definitions[field.fieldID],
              portableValue(field.value, matches: definition.type)
        else {
            throw PortableDeckError.invalidPackage("An item field has the wrong content type.")
        }
    }
    for definition in itemType.fields where definition.isRequired {
        guard let value = fields.first(where: { $0.fieldID == definition.id })?.value,
              !value.isEmpty else {
            throw PortableDeckError.invalidPackage("A required imported field is empty.")
        }
    }
}

private func portableValue(_ value: ContentValue, matches type: FieldType) -> Bool {
    if case .empty = value { return true }
    switch (type, value) {
    case (.studyExercise, .studyExercise), (.imageOcclusion, .imageOcclusion), (.text, .text), (.richText, .rich), (.number, .number), (.cloze, .cloze), (.checkbox, .checkbox), (.text, .rich), (.document, .document):
        return true
    case let (.audio, .media(ref)): return ref.kind == .audio
    case let (.image, .media(ref)): return ref.kind == .image
    case let (.gif, .media(ref)): return ref.kind == .gif
    case let (.video, .media(ref)): return ref.kind == .video
    default: return false
    }
}

private func itemByApplyingReservations(
    _ item: Item,
    reservationIDs: [String: UUID]
) -> Item {
    var result = item
    result.fields = item.fields.map { field in
        FieldValue(fieldID: field.fieldID, value: field.value.mappingMediaReferences { original in
            guard let reservationID = reservationIDs[original.assetHash] else { return original }
            var ref = original
            ref.reservationID = reservationID
            return ref
        })
    }
    return result
}

/// Rewrites `neoanki://item/<id>` links to the imported identifier of the
/// same item, or removes the link (keeping its text) when the target is not
/// part of the imported file.
func remappingInternalLinks(in value: ContentValue, itemIDs: [UUID: UUID]) -> ContentValue {
    guard value.richSpans.contains(where: { $0.link.flatMap(InternalItemLink.init(url:)) != nil }) else {
        return value
    }
    return value.mappingSpans { span in
        guard let link = span.link.flatMap(InternalItemLink.init(url:)) else { return span }
        var copy = span
        copy.link = itemIDs[link.itemID].map { InternalItemLink(itemID: $0).url }
        return copy
    }
}

private func deckDepth(_ id: UUID, root: UUID, byID: [UUID: Deck]) -> Int {
    var depth = 0
    var cursor = id
    var visited: Set<UUID> = []
    while cursor != root, visited.insert(cursor).inserted, let parent = byID[cursor]?.parentID {
        depth += 1
        cursor = parent
    }
    return depth
}

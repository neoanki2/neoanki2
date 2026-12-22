import CryptoKit
import Foundation

public extension ItemStore {
    func createVocabularySet(_ draft: VocabularySetDraft, id: UUID = UUID(), now: Date = .now) async throws -> UUID {
        let item = try VocabularySet.makeItem(draft, id: id)
        let legacy = try VocabularySet.makeLegacyItem(draft, id: id)
        try await database.insertVocabularySet(item, legacy: legacy, now: now)
        return id
    }

    /// A set with its source, and with the frame and audio of the sentence it was mined from. The
    /// set adopts the media reservations in the same transaction.
    func createVocabularySet(_ draft: VocabularySetDraft, id: UUID = UUID(), attachments: VocabularySetAttachments,
                             now: Date = .now) async throws -> UUID {
        guard attachments != .none else { return try await createVocabularySet(draft, id: id, now: now) }
        let item = try VocabularySet.makeItem(draft, id: id, attachments: attachments)
        let descriptors = try await newMediaDescriptors(in: item, comparedTo: nil)
        try await database.insertVocabularySet(item, legacy: nil, mediaDescriptors: descriptors, now: now)
        return id
    }

    func createVocabularyExample(_ draft: VocabularySetDraft, id: UUID, recognition: Bool, cloze: Bool) async throws -> UUID {
        let item = try VocabularySet.makeExampleItem(draft, id: id, recognition: recognition, cloze: cloze)
        try await database.insertVocabularySet(item, legacy: nil, now: .now)
        return id
    }

    func matchingVocabularySets(_ draft: VocabularySetDraft) async throws -> [VocabularySetMatch] {
        // Matching compares term, meaning, and deck, so a sentence fit only for recognition still matches.
        let item = try VocabularySet.makeExampleItem(draft, id: UUID(), recognition: true, cloze: false)
        return try await database.matchingVocabularySets(item)
    }

    func appendVocabularyExample(_ draft: VocabularySetDraft, to itemID: UUID, exampleID: UUID, recognition: Bool = true, cloze: Bool = true, now: Date = .now) async throws {
        let item = try VocabularySet.makeExampleItem(draft, id: exampleID, recognition: recognition, cloze: cloze)
        try await database.appendVocabularyExample(item, to: itemID, now: now)
    }

    /// Validate every example before opening a single write transaction.
    func saveVocabularyBatch(_ batch: VocabularyBatchRequest, now: Date = .now) async throws -> Int {
        guard !batch.words.isEmpty, batch.words.count <= 500 else {
            throw DatabaseError.invalidItem("Select between 1 and 500 words.")
        }
        var prepared: [Item] = []
        for word in batch.words {
            try Task.checkCancellation()
            guard let primary = word.examples.first, word.examples.count <= 32 else {
                throw DatabaseError.invalidItem("Each word needs a source sentence and supports up to 31 additional examples.")
            }
            var item = try batchItem(primary, deckID: batch.deckID)
            var rows = VocabularySet.examples.rows(in: item)
            for example in word.examples.dropFirst() {
                let extra = try batchItem(example, deckID: batch.deckID)
                guard VocabularySet.matches(item, extra), let row = VocabularySet.examples.rows(in: extra).first else {
                    throw DatabaseError.invalidItem("Additional examples must use the same word and meaning.")
                }
                if let offset = rows.firstIndex(where: { VocabularySet.sameRecognitionExample($0, row) }) {
                    rows[offset] = VocabularySet.addingMissingCards(from: row, to: rows[offset])
                } else {
                    rows.append(row)
                }
            }
            item = VocabularySet.settingExamples(rows, in: item)
            prepared.append(item)
        }
        return try await database.saveVocabularyBatch(batch.destination, deckID: batch.deckID, items: prepared, now: now)
    }

    private func batchItem(_ example: VocabularyBatchExample, deckID: UUID) throws -> Item {
        if let failure = example.itemSource?.validationFailure { throw DatabaseError.invalidItem(failure) }
        var draft = example.draft
        draft.deckID = deckID
        var item = try VocabularySet.makeExampleItem(draft, id: UUID(), recognition: true, cloze: example.cloze)
        item.source = example.itemSource
        return item
    }

    /// Statuses for terms that have a judgment or cards. `expression` filters by match key.
    func vocabularyStatuses(language: String? = nil, expression: String? = nil) async throws -> [VocabularyStatus] {
        try await database.vocabularyStatuses(language: language.map(VocabularyTerm.languageCode), expression: expression)
    }

    /// A compact, versioned view of one language for highlighting text.
    func vocabularySnapshot(language: String) async throws -> VocabularySnapshot {
        try await database.vocabularySnapshot(language: VocabularyTerm.languageCode(language))
    }

    func setVocabularyJudgment(_ judgment: VocabularyJudgment, for term: VocabularyTerm,
                               changeID: UUID = UUID(), now: Date = .now) async throws -> VocabularyJudgmentChange {
        try await database.setVocabularyJudgment(judgment, term: term.validated(), id: changeID, now: now)
    }

    /// Record many judgments in one transaction. Retrying the same `batchID` returns the first receipt.
    func setVocabularyJudgments(_ entries: [VocabularyJudgmentEntry], batchID: UUID = UUID(),
                                now: Date = .now) async throws -> VocabularyBatchReceipt {
        let validated = try entries.map { VocabularyJudgmentEntry(term: try $0.term.validated(), judgment: $0.judgment) }
        return try await database.setVocabularyJudgments(validated, batchID: batchID, now: now)
    }

    /// Marks the whole word known, using the spelling that controls its current judgment.
    func markVocabularyWordKnown(_ term: VocabularyTerm, batchID: UUID, now: Date = .now) async throws -> VocabularyBatchReceipt {
        try await setVocabularyWordJudgment(.known, for: term, batchID: batchID, now: now)
    }

    /// Records an explicit judgment for all senses, retaining the spelling that controls the current judgment.
    func setVocabularyWordJudgment(_ judgment: VocabularyJudgment, for term: VocabularyTerm,
                                   batchID: UUID, now: Date = .now) async throws -> VocabularyBatchReceipt {
        try await database.setVocabularyWordJudgment(judgment, for: term.withoutSense.validated(), batchID: batchID, now: now)
    }

    /// Restore, for every term the batch changed and nothing changed since, the judgment it replaced.
    func undoVocabularyBatch(_ batchID: UUID, undoID: UUID = UUID(), now: Date = .now) async throws -> VocabularyBatchReceipt {
        try await database.undoVocabularyBatch(batchID, undoID: undoID, now: now)
    }

    func mergeVocabularyJudgments(_ changes: [VocabularyJudgmentChange]) async throws {
        try await database.mergeVocabularyJudgments(changes.map { ($0, nil) })
    }

    /// Merge synchronized judgment records, keeping each payload byte-for-byte so data written by a
    /// newer release survives on this device until it understands it.
    func mergeVocabularyJudgmentPayloads(_ payloads: [Data]) async throws {
        let decoder = JSONDecoder()
        let changes = try payloads.map { data -> (VocabularyJudgmentChange, Data?) in
            (try decoder.decode(VocabularyJudgmentChange.self, from: data), data)
        }
        try await database.mergeVocabularyJudgments(changes)
    }

    func vocabularyNotifications() async -> AsyncStream<Void> {
        await database.vocabularyNotifications()
    }

    func vocabularyJudgments(after sequence: Int64, limit: Int) async throws -> [VocabularyJudgmentPageRow] {
        try await database.vocabularyJudgments(after: sequence, limit: limit)
    }
}

public struct VocabularyJudgmentPageRow: Sendable {
    public let sequence: Int64
    public let change: VocabularyJudgmentChange
}

/// The largest bulk judgment accepted in one transaction.
public let maximumVocabularyBatchSize = 20_000

extension SQLiteDatabase {
    func vocabularyNotifications() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            vocabularyObservers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeVocabularyObserver(id) }
            }
        }
    }

    private func removeVocabularyObserver(_ id: UUID) { vocabularyObservers.removeValue(forKey: id) }

    private func publishVocabularyChange() {
        for observer in vocabularyObservers.values { observer.yield() }
    }

    /// Store a language-pairs edit and, when it came from iCloud, mark it synced, in one
    /// transaction. Observers hear about it so Known Words sync can send a local edit.
    func storeLanguagePairsChange(_ value: String, synced: String?) throws {
        try inTransaction {
            try setMetadataValue(value, forKey: ItemStore.languagePairsMetadataKey)
            if let synced { try setMetadataValue(synced, forKey: ItemStore.languagePairsSyncedMetadataKey) }
        }
        publishVocabularyChange()
    }

    func insertVocabularySet(_ item: Item, legacy: Item?, mediaDescriptors: [String: MediaAssetDescriptor] = [:],
                             now: Date) throws {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            if let existing = try fetchItem(id: item.id) {
                guard VocabularySet.isSameSet(existing.item, as: item) || existing.item == legacy
                else { throw VocabularySetError.idConflict }
                return
            }
            if let deckID = item.deckID, try fetchDeck(id: deckID) == nil {
                throw DatabaseError.deckNotFound(deckID)
            }
            let type = try vocabularySetType(withMedia: !VocabularySet.acceptsExamples(item))
            try ItemStore.validateContent(item, against: type)
            try ItemStore.validateClozeCues(item, against: type)
            let cards = CardGenerator.cards(for: item, type: type, now: now, deterministicIDs: true)
            try insertItemWithCards(item, cards: cards, createdAt: now, updatedAt: now, mediaDescriptors: mediaDescriptors)
            for card in cards { _ = try ensureSchedulerCardHistory(cardID: card.id, now: now) }
        }
    }

    /// The library's Vocabulary Set, created when missing. `withMedia` adds the screenshot and
    /// audio setups in place; the template and field identities stay, so no card changes.
    private func vocabularySetType(withMedia: Bool = false) throws -> ItemType {
        let preset = withMedia ? VocabularySet.withMedia(VocabularySet.itemType)! : VocabularySet.itemType
        if let existing = try fetchItemType(id: preset.id) {
            guard VocabularySet.supportsDefinition(existing) else { throw VocabularySetError.changedPreset }
            guard withMedia, !VocabularySet.hasMedia(existing) else { return existing }
            guard let upgraded = VocabularySet.withMedia(existing) else { throw VocabularySetError.changedPreset }
            try updateItemType(upgraded)
            return upgraded
        }
        try ItemTypeValidation.validate(preset)
        try createScopedType(preset, deckID: nil, shared: false)
        return preset
    }

    func matchingVocabularySets(_ candidate: Item) throws -> [VocabularySetMatch] {
        try fetchItems(itemTypeID: VocabularySet.typeID).compactMap { record in
            guard VocabularySet.matches(record.item, candidate), VocabularySet.acceptsExamples(record.item) else { return nil }
            let rows = VocabularySet.examples.rows(in: record.item)
            let label = VocabularySet.firstExampleLabel(in: record.item)
            return VocabularySetMatch(id: record.item.id, exampleCount: rows.count, firstExample: label)
        }
    }

    func appendVocabularyExample(_ candidate: Item, to itemID: UUID, now: Date) throws {
        try inTransaction(recordNativeCommand: true, affectedCount: 1) {
            guard var target = try fetchItem(id: itemID)?.item,
                  target.itemTypeID == VocabularySet.typeID, VocabularySet.matches(target, candidate),
                  VocabularySet.acceptsExamples(target),
                  let row = VocabularySet.examples.rows(in: candidate).first else { throw VocabularySetError.idConflict }
            let type = try vocabularySetType()
            let previous = target
            var rows = VocabularySet.examples.rows(in: target)
            if let existing = rows.first(where: { $0.id == row.id }) {
                guard existing == row else { throw VocabularySetError.idConflict }
                return
            }
            rows.append(row)
            target = VocabularySet.settingExamples(rows, in: target)
            try ItemStore.validateContent(target, against: type)
            try ItemStore.validateClozeCues(target, against: type, preserving: previous)
            let cards = CardGenerator.cards(for: target, type: type, now: now, deterministicIDs: true)
            try updateItemWithMediaWithoutTransaction(target, desiredCards: cards, updatedAt: now, mediaDescriptors: [:])
            for card in try fetchCards(for: itemID) { _ = try ensureSchedulerCardHistory(cardID: card.id, now: now) }
        }
    }

    func saveVocabularyBatch(_ destination: VocabularyBatchDestination, deckID: UUID, items: [Item], now: Date) throws -> Int {
        try inTransaction(recordNativeCommand: true) {
            try Task.checkCancellation()
            let terms = items.compactMap(VocabularySet.term(in:))
            for (language, selected) in Dictionary(grouping: terms, by: \.language) {
                let snapshot = try vocabularySnapshot(language: language)
                if selected.contains(where: {
                    let state = snapshot.state(of: $0.expression)
                    return state == .known || state == .ignored
                }) {
                    throw VocabularyBatchError.knownWordsChanged
                }
            }
            switch destination {
            case .existingDeck:
                guard try fetchDeck(id: deckID) != nil else { throw DatabaseError.deckNotFound(deckID) }
            case let .newDeck(name):
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= ItemSource.maximumTitleLength else {
                    throw DatabaseError.invalidItem("Enter a deck name of 1 to 1,000 characters.")
                }
                try insertDeck(Deck(id: deckID, name: trimmed))
            }
            let effectiveTypes = try authoringItemTypes(for: deckID)
            let type = try vocabularySetType()
            let existingItems = try fetchItems(deckID: deckID, itemTypeIDs: Set(VocabularySet.supportedItemTypeIDs))
            var byTerm = Dictionary(grouping: existingItems.map(\.item), by: VocabularySet.batchKey(in:))
            var addedCards = 0
            for candidate in items {
                try Task.checkCancellation()
                let key = VocabularySet.batchKey(in: candidate)
                var existing = byTerm[key, default: []]
                addedCards += try saveVocabularyBatchItem(candidate, existing: &existing, type: type, now: now)
                byTerm[key] = existing
            }
            if !effectiveTypes.itemTypes.contains(where: { $0.id == type.id }) {
                try saveDeckTypeSettings(.init(deckID: deckID, itemTypeIDs: effectiveTypes.itemTypes.map(\.id) + [type.id],
                                               defaultItemTypeID: effectiveTypes.defaultItemTypeID))
            }
            return addedCards
        }
    }

    private func saveVocabularyBatchItem(_ candidate: Item, existing: inout [Item], type: ItemType, now: Date) throws -> Int {
        var updated: [Int: [ItemListRow]] = [:]
        var existingSourceIndex: Int?
        var rows: [ItemListRow] = []
        let candidateRows = VocabularySet.examples.rows(in: candidate)
        for row in candidateRows {
            var matches: [ItemListRow] = []
            var writable: (item: Int, row: Int)?
            for (index, item) in existing.enumerated() {
                let comparable = item.itemTypeID == VocabularySet.legacyTypeID ? try VocabularySet.modernItem(from: item) : item
                guard VocabularySet.sameBatchMeaning(comparable, candidate) else { continue }
                let savedRows = updated[index] ?? VocabularySet.examples.rows(in: comparable)
                for (offset, saved) in savedRows.enumerated() where VocabularySet.sameRecognitionExample(saved, row) {
                    matches.append(saved)
                    if writable == nil, item.itemTypeID == VocabularySet.typeID, VocabularySet.acceptsExamples(item) {
                        writable = (index, offset)
                    }
                }
            }
            guard !matches.isEmpty else {
                rows.append(row)
                continue
            }
            if let writable {
                if row.id == candidateRows.first?.id { existingSourceIndex = writable.item }
                var savedRows = updated[writable.item] ?? VocabularySet.examples.rows(in: existing[writable.item])
                let saved = savedRows[writable.row]
                let merged = VocabularySet.addingMissingCards(from: row, to: saved, coveredBy: matches)
                if merged != saved {
                    savedRows[writable.row] = merged
                    updated[writable.item] = savedRows
                }
            }
        }
        if let index = existingSourceIndex, !rows.isEmpty {
            updated[index] = (updated[index] ?? VocabularySet.examples.rows(in: existing[index])) + rows
            rows.removeAll()
        }

        var added = 0
        for (index, rows) in updated.sorted(by: { $0.key < $1.key }) {
            let previous = existing[index]
            let item = VocabularySet.settingExamples(rows, in: previous)
            try ItemStore.validateContent(item, against: type)
            try ItemStore.validateClozeCues(item, against: type, preserving: previous)
            let priorIDs = Set(try fetchCards(for: item.id).map(\.id))
            let cards = CardGenerator.cards(for: item, type: type, now: now, deterministicIDs: true)
            try updateItemWithMediaWithoutTransaction(item, desiredCards: cards, updatedAt: now, mediaDescriptors: [:])
            for card in try fetchCards(for: item.id) where !priorIDs.contains(card.id) {
                _ = try ensureSchedulerCardHistory(cardID: card.id, now: now)
                added += 1
            }
            existing[index] = item
        }

        if !rows.isEmpty {
            var item = VocabularySet.settingExamples(rows, in: candidate)
            if rows.first?.id != candidateRows.first?.id { item.source = nil }
            try insertVocabularySet(item, legacy: nil, now: now)
            added += try fetchCards(for: item.id).count
            existing.append(item)
        }
        return added
    }

    func vocabularyReview(_ log: ReviewLog) throws -> ReviewLog {
        guard let card = try fetchCard(id: log.cardID),
              let item = try fetchItem(id: card.itemID)?.item,
              VocabularySet.supportedItemTypeIDs.contains(item.itemTypeID),
              let type = try fetchValidatedItemType(id: item.itemTypeID),
              let fingerprint = VocabularySet.prompt(for: card, item: item, type: type) else { return log }
        return log.withVocabularyPrompt(fingerprint)
    }

    // MARK: - Statuses

    func vocabularyStatuses(language: String?, expression: String? = nil) throws -> [VocabularyStatus] {
        let statuses = try allVocabularyStatuses()
        guard language != nil || expression != nil else { return statuses }
        return statuses.filter { status in
            guard language == nil || status.term.language == language else { return false }
            guard let expression else { return true }
            return status.term.matchKey == VocabularyTerm.matchKey(expression, language: status.term.language)
        }
    }

    /// Reading Mode asks for a snapshot every time a page opens. It is
    /// derived only from the statuses, so it is reused until they change.
    func vocabularySnapshot(language: String) throws -> VocabularySnapshot {
        let statuses = try allVocabularyStatuses()
        guard let token = vocabularyStatusCache?.token else {
            return VocabularySnapshot(language: language, statuses: statuses)
        }
        if let cached = vocabularySnapshotCache, cached.token == token, let snapshot = cached.snapshots[language] {
            return snapshot
        }
        let snapshot = VocabularySnapshot(language: language, statuses: statuses)
        var snapshots = vocabularySnapshotCache?.token == token ? vocabularySnapshotCache?.snapshots ?? [:] : [:]
        snapshots[language] = snapshot
        vocabularySnapshotCache = (token, snapshots)
        return snapshot
    }

    /// Every status, computed in a few bounded queries and reused until the database changes.
    private func allVocabularyStatuses() throws -> [VocabularyStatus] {
        let token = try cacheToken()
        if let cached = vocabularyStatusCache, cached.token == token { return cached.statuses }
        // Take the token inside the read snapshot so a concurrent writer cannot pair stale rows with it.
        let (computedToken, statuses) = try inReadTransaction { (try cacheToken(), try computeVocabularyStatuses()) }
        vocabularyStatusCache = (computedToken, statuses)
        return statuses
    }

    func computeVocabularyStatuses() throws -> [VocabularyStatus] {
        var results: [String: VocabularyStatus] = [:]
        for change in try latestVocabularyJudgments() {
            results[change.term.id] = VocabularyStatus(term: change.term, judgment: change.judgment,
                                                       origin: change.origin, judgedAt: change.changedAt)
        }
        for evidence in try vocabularySetEvidence() {
            let id = evidence.term.id
            var result = results[id] ?? .init(term: evidence.term)
            if result.term.lemma == nil, evidence.term.lemma != nil {
                result = VocabularyStatus(term: evidence.term, judgment: result.judgment, origin: result.origin,
                                          judgedAt: result.judgedAt)
            }
            result.hasCards = result.hasCards || evidence.hasCards
            result.hasReviewedCards = result.hasReviewedCards || evidence.hasReviewedCards
            result.readingMature = result.readingMature || evidence.readingMature
            result.clozeMature = result.clozeMature || evidence.clozeMature
            results[id] = result
        }
        let visible = results.filter { _, status in
            status.hasCards || status.readingMature || status.clozeMature || status.explicitJudgment != nil
        }
        return VocabularyStatus.combiningExpressions(visible.sorted { $0.key < $1.key }.map(\.value))
    }

    private func latestVocabularyJudgments(language: String? = nil) throws -> [VocabularyJudgmentChange] {
        let languageFilter = language == nil ? "" : "AND change.language = ?"
        return try query("""
            SELECT change.payload FROM vocabulary_judgments AS change
            WHERE change.id = (
                SELECT latest.id FROM vocabulary_judgments AS latest WHERE latest.term_id = change.term_id
                ORDER BY latest.changed_at DESC, latest.id DESC LIMIT 1
            ) \(languageFilter);
            """, bindings: language.map { [.text($0)] } ?? []).map(decodeVocabularyJudgment)
    }

    private struct VocabularyEvidence {
        let term: VocabularyTerm
        var hasCards = false
        var hasReviewedCards = false
        var readingMature = false
        var clozeMature = false
    }

    /// Review evidence from Vocabulary Set cards, for every set or only `only`. Suspended cards keep
    /// the evidence they earned but no longer count as being studied.
    private func vocabularySetEvidence(only: Item? = nil) throws -> [VocabularyEvidence] {
        let types = try VocabularySet.supportedItemTypeIDs.compactMap { try fetchValidatedItemType(id: $0) }
        guard !types.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: types.map { ($0.id, $0) })
        let bindings: [Binding] = VocabularySet.supportedItemTypeIDs.map { .text($0.uuidString) }
        let items: [Item]
        let cardRows: [[String: Any?]]
        let columns = """
            cards.id, cards.item_id, cards.template_id, cards.skill, cards.memory, cards.is_suspended,
            cards.deck_id, cards.cloze_group, cards.occlusion_group, cards.row_selections, cards.memory_model_version,
            cards.memory_parameter_set_id, cards.scheduling_history_origin
            """
        if let only {
            items = [only]
            cardRows = try query("SELECT \(columns) FROM cards WHERE cards.item_id = ?;",
                                 bindings: [.text(only.id.uuidString)])
        } else {
            let ids = Set(try query("SELECT id FROM items WHERE item_type_id IN (?, ?);", bindings: bindings)
                .compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
            guard !ids.isEmpty else { return [] }
            items = try fetchItems(ids: ids).map(\.item)
            cardRows = try query("""
                SELECT \(columns) FROM cards JOIN items ON items.id = cards.item_id WHERE items.item_type_id IN (?, ?);
                """, bindings: bindings)
        }
        let cardsByItem = Dictionary(grouping: try cardRows.map(decodeCard(from:)), by: \.itemID)

        struct Candidate {
            let card: Card
            let prompts: VocabularySet.ReviewPrompts
            let importedPrompt: String?
            let evidence: Int
            let canBeMature: Bool
        }
        var evidence: [VocabularyEvidence] = []
        var candidates: [Candidate] = []
        for item in items {
            guard let type = byID[item.itemTypeID], let term = VocabularySet.term(in: item) else { continue }
            var row = VocabularyEvidence(term: term)
            for card in cardsByItem[item.id] ?? [] {
                guard let prompts = VocabularySet.reviewPrompts(for: card, item: item, type: type) else { continue }
                if !card.isSuspended { row.hasCards = true }
                let canBeMature = card.memory.phase == .review && card.memory.stability.isFinite
                    && card.memory.stability >= CardMaturityStatus.maintainingStabilityDays
                guard !card.isSuspended || canBeMature else { continue }
                candidates.append(.init(card: card, prompts: prompts,
                                        importedPrompt: VocabularySet.importedPrompt(for: card, item: item, type: type),
                                        evidence: evidence.count, canBeMature: canBeMature))
            }
            evidence.append(row)
        }
        let logs = try activeReviewLogs(cardIDs: candidates.map(\.card.id))
        for candidate in candidates {
            var card = candidate.card
            let reviews = logs[card.id] ?? []
            if !card.isSuspended, !reviews.isEmpty {
                evidence[candidate.evidence].hasReviewedCards = true
            }
            guard candidate.canBeMature else { continue }
            card.isSuspended = false
            let current = reviews.reversed().prefix {
                candidate.prompts.matches($0.vocabularyPrompt ?? candidate.importedPrompt)
            }
            guard CardMaturityStatus.evaluate(card: card, reviews: Array(current)) == .maintaining else { continue }
            if VocabularySet.isProduction(card.templateID) {
                evidence[candidate.evidence].clozeMature = true
            } else {
                evidence[candidate.evidence].readingMature = true
            }
        }
        return evidence
    }

    /// Active review logs for several cards, ordered oldest first, with the same rules as
    /// `fetchActiveReviewLogs(cardID:)`.
    private func activeReviewLogs(cardIDs: [UUID]) throws -> [UUID: [ReviewLog]] {
        var result: [UUID: [ReviewLog]] = [:]
        let decoder = JSONDecoder()
        for start in stride(from: 0, to: cardIDs.count, by: 500) {
            let chunk = cardIDs[start..<min(start + 500, cardIDs.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
            let rows = try query("""
                SELECT review_logs.card_id, review_logs.log, review_logs.sequence
                FROM review_logs
                JOIN cards ON cards.id = review_logs.card_id
                LEFT JOIN review_reverts ON review_reverts.review_log_id = review_logs.id
                WHERE review_reverts.id IS NULL AND review_logs.card_id IN (\(placeholders))
                  AND (cards.scheduling_history_origin IS NULL
                       OR review_logs.reviewed_at >= cards.scheduling_history_origin)
                ORDER BY review_logs.reviewed_at ASC, review_logs.sequence ASC;
                """, bindings: chunk.map { .text($0.uuidString) })
            for row in rows {
                guard let cardID = (row["card_id"] as? String).flatMap(UUID.init(uuidString:)),
                      let data = payload(row, "log"), let sequence = row["sequence"] as? Int64,
                      let log = try? decoder.decode(ReviewLog.self, from: data) else { continue }
                result[cardID, default: []].append(log.withSequence(sequence))
            }
        }
        return result
    }

    // MARK: - Judgments

    func setVocabularyJudgment(_ judgment: VocabularyJudgment, term: VocabularyTerm,
                               id: UUID, now: Date) throws -> VocabularyJudgmentChange {
        guard VocabularyJudgment.recordable.contains(judgment) else { throw VocabularySetError.invalidJudgment }
        let result = try inTransaction {
            if let row = try query("SELECT payload FROM vocabulary_judgments WHERE id = ?;",
                                   bindings: [.text(id.uuidString)]).first {
                let existing = try decodeVocabularyJudgment(row)
                guard existing.term.id == term.id, existing.judgment == judgment else { throw VocabularySetError.idConflict }
                return existing
            }
            let change = VocabularyJudgmentChange(id: id, term: term, judgment: judgment,
                                                  changedAt: try nextJudgmentTime(for: term, now: now))
            try insertVocabularyJudgment(change, outbound: true)
            return change
        }
        publishVocabularyChange()
        return result
    }

    private func nextJudgmentTime(for term: VocabularyTerm, now: Date) throws -> Date {
        let latest = try query("""
            SELECT changed_at FROM vocabulary_judgments WHERE term_id = ?
            ORDER BY changed_at DESC, id DESC LIMIT 1;
            """, bindings: [.text(term.id)]).first?["changed_at"] as? Double
        return Date(timeIntervalSince1970: max(now.timeIntervalSince1970, (latest ?? 0) + 0.001))
    }

    /// Change IDs derive from the batch and term, so a retried batch cannot record twice.
    private func batchChangeID(_ batchID: UUID, _ term: VocabularyTerm) -> UUID {
        let seed = Data("vocabulary-batch\u{1F}\(batchID.uuidString)\u{1F}\(term.id)".utf8)
        var bytes = Array(SHA256.hash(data: seed).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private func batchRows(_ batchID: UUID) throws -> [[String: Any?]] {
        try query("""
            SELECT sequence, payload FROM vocabulary_judgments
            WHERE json_extract(CAST(payload AS TEXT), '$.batchID') = ? ORDER BY sequence;
            """, bindings: [.text(batchID.uuidString)])
    }

    private func batchChanges(_ batchID: UUID) throws -> [VocabularyJudgmentChange] {
        try batchRows(batchID).map(decodeVocabularyJudgment)
    }

    private func recordVocabularyBatchJudgment(_ entry: VocabularyJudgmentEntry, batchID: UUID,
                                               now: Date) throws -> VocabularyJudgmentChange {
        let change = VocabularyJudgmentChange(id: batchChangeID(batchID, entry.term), term: entry.term,
            judgment: entry.judgment, changedAt: try nextJudgmentTime(for: entry.term, now: now), batchID: batchID)
        try insertVocabularyJudgment(change, outbound: true)
        return change
    }

    func setVocabularyWordJudgment(_ judgment: VocabularyJudgment, for term: VocabularyTerm,
                                   batchID: UUID, now: Date) throws -> VocabularyBatchReceipt {
        guard judgment.isExplicit else { throw VocabularySetError.invalidJudgment }
        let receipt = try inTransaction { () -> VocabularyBatchReceipt in
            let existing = try batchChanges(batchID)
            if !existing.isEmpty {
                guard existing.count == 1, existing[0].judgment == judgment,
                      existing[0].term.language == term.language, existing[0].term.matchKey == term.matchKey,
                      (existing[0].term.sense ?? "").isEmpty else { throw VocabularySetError.idConflict }
                return .init(batchID: batchID, recorded: 1, unchanged: 0, changes: existing)
            }
            let statuses = try latestVocabularyJudgments(language: term.language)
                .filter { $0.term.matchKey == term.matchKey && $0.judgment.isExplicit }
                .map { VocabularyStatus(term: $0.term, judgment: $0.judgment, judgedAt: $0.changedAt) }
            let controlling = VocabularyStatus.latestGeneral(in: statuses)
            if controlling?.explicitJudgment == judgment {
                return .init(batchID: batchID, recorded: 0, unchanged: 1, changes: [])
            }
            let entry = VocabularyJudgmentEntry(term: controlling?.term ?? term, judgment: judgment)
            let change = try recordVocabularyBatchJudgment(entry, batchID: batchID, now: now)
            return .init(batchID: batchID, recorded: 1, unchanged: 0, changes: [change])
        }
        if receipt.recorded > 0 { publishVocabularyChange() }
        return receipt
    }

    func setVocabularyJudgments(_ entries: [VocabularyJudgmentEntry], batchID: UUID,
                                now: Date) throws -> VocabularyBatchReceipt {
        guard entries.count <= maximumVocabularyBatchSize else { throw VocabularySetError.batchTooLarge }
        guard entries.allSatisfy({ VocabularyJudgment.recordable.contains($0.judgment) }) else {
            throw VocabularySetError.invalidJudgment
        }
        let receipt = try inTransaction { () -> VocabularyBatchReceipt in
            let existing = try batchChanges(batchID)
            if !existing.isEmpty {
                return .init(batchID: batchID, recorded: existing.count, unchanged: 0, changes: existing)
            }
            let latest = Dictionary(try latestVocabularyJudgments().map { ($0.term.id, $0.judgment) },
                                    uniquingKeysWith: { first, _ in first })
            var seen: Set<String> = []
            var changes: [VocabularyJudgmentChange] = []
            var unchanged = 0
            for entry in entries {
                guard seen.insert(entry.term.id).inserted else { unchanged += 1; continue }
                let current = latest[entry.term.id]
                let same = current == entry.judgment || (entry.judgment == .reviewHistory && !(current?.isExplicit ?? false))
                if same { unchanged += 1; continue }
                changes.append(try recordVocabularyBatchJudgment(entry, batchID: batchID, now: now))
            }
            return .init(batchID: batchID, recorded: changes.count, unchanged: unchanged, changes: changes)
        }
        if receipt.recorded > 0 { publishVocabularyChange() }
        return receipt
    }

    func undoVocabularyBatch(_ batchID: UUID, undoID: UUID, now: Date) throws -> VocabularyBatchReceipt {
        let receipt = try inTransaction { () -> VocabularyBatchReceipt in
            let existing = try batchChanges(undoID)
            if !existing.isEmpty { return .init(batchID: undoID, recorded: existing.count, unchanged: 0, changes: existing) }
            let originalRows = try batchRows(batchID)
            guard let lastSequence = originalRows.last?["sequence"] as? Int64 else { throw VocabularySetError.batchNotFound }
            let original = try originalRows.map(decodeVocabularyJudgment)
            let aliases = try competingVocabularyJudgments(for: original, afterSequence: lastSequence)
            var changes: [VocabularyJudgmentChange] = []
            var unchanged = 0
            for change in original {
                let history = try query("""
                    SELECT payload FROM vocabulary_judgments WHERE term_id = ?
                    ORDER BY changed_at DESC, id DESC;
                    """, bindings: [.text(change.term.id)]).map(decodeVocabularyJudgment)
                // A later change by the learner wins over undoing an earlier bulk action.
                guard history.first?.id == change.id else { unchanged += 1; continue }
                if (change.term.sense ?? "").isEmpty,
                   aliases[VocabularyStatus(term: change.term).expressionKey]?.contains(where: {
                       $0.key != change.term.id && $0.value >= change.changedAt
                   }) == true {
                    unchanged += 1
                    continue
                }
                let previous = history.dropFirst().first
                let judgment = previous?.judgment ?? .reviewHistory
                let restore = VocabularyJudgmentChange(
                    id: batchChangeID(undoID, change.term), term: change.term,
                    judgment: VocabularyJudgment.recordable.contains(judgment) ? judgment : .reviewHistory,
                    changedAt: try nextJudgmentTime(for: change.term, now: now), batchID: undoID,
                    origin: previous?.origin)
                try insertVocabularyJudgment(restore, outbound: true)
                changes.append(restore)
            }
            return .init(batchID: undoID, recorded: changes.count, unchanged: unchanged, changes: changes)
        }
        if receipt.recorded > 0 { publishVocabularyChange() }
        return receipt
    }

    /// A differently written spelling can represent the same Known Words judgment. Take this
    /// snapshot before inserting restores so changes from one Undo cannot block each other.
    private func competingVocabularyJudgments(for original: [VocabularyJudgmentChange],
                                               afterSequence lastSequence: Int64) throws -> [String: [String: Date]] {
        let general = original.filter { ($0.term.sense ?? "").isEmpty }
        guard let earliest = general.map(\.changedAt).min() else { return [:] }
        let keys = Set(general.map { VocabularyStatus(term: $0.term).expressionKey })
        // A preexisting spelling can carry a future timestamp from another device.
        // Only rows received since the original action can supersede its Undo.
        let recent = try query("""
            SELECT payload FROM vocabulary_judgments WHERE sequence > ? AND changed_at >= ?;
            """, bindings: [.int(lastSequence), .double(earliest.timeIntervalSince1970)])
        var dates: [String: [String: Date]] = [:]
        for row in recent {
            let change = try decodeVocabularyJudgment(row)
            guard (change.term.sense ?? "").isEmpty else { continue }
            let key = VocabularyStatus(term: change.term).expressionKey
            guard keys.contains(key) else { continue }
            let termID = change.term.id
            dates[key, default: [:]][termID] = max(dates[key]?[termID] ?? .distantPast, change.changedAt)
        }
        return dates
    }

    func mergeVocabularyJudgments(_ changes: [(change: VocabularyJudgmentChange, payload: Data?)]) throws {
        try inTransaction {
            for (change, payload) in changes {
                guard try change.term.validated() == change.term, change.changedAt.timeIntervalSince1970.isFinite
                else { throw VocabularySetError.invalidTerm }
                try insertVocabularyJudgment(change, outbound: false, payload: payload)
            }
        }
        if !changes.isEmpty { publishVocabularyChange() }
    }

    func vocabularyJudgments(after sequence: Int64, limit: Int) throws -> [VocabularyJudgmentPageRow] {
        try query("""
            SELECT sequence, payload FROM vocabulary_judgments WHERE outbound = 1 AND sequence > ?
            ORDER BY sequence LIMIT ?;
            """, bindings: [.int(sequence), .int(Int64(limit))]).map { row in
            guard let sequence = row["sequence"] as? Int64 else { throw VocabularySetError.invalidTerm }
            return .init(sequence: sequence, change: try decodeVocabularyJudgment(row))
        }
    }

    /// Before deleting a Vocabulary Set, keep what its reviews showed. Without this, deleting a deck
    /// would silently forget words the learner demonstrably knows. Only this item's own evidence is
    /// read, so deleting a large deck stays linear.
    func archiveVocabularyEvidence(beforeDeleting item: Item, now: Date) throws {
        guard VocabularySet.supportedItemTypeIDs.contains(item.itemTypeID),
              let evidence = try vocabularySetEvidence(only: item).first, evidence.readingMature else { return }
        let term = evidence.term
        if let latest = try query("""
            SELECT payload FROM vocabulary_judgments WHERE term_id = ? ORDER BY changed_at DESC, id DESC LIMIT 1;
            """, bindings: [.text(term.id)]).first, try decodeVocabularyJudgment(latest).judgment != .reviewHistory { return }
        let change = VocabularyJudgmentChange(id: UUID(), term: term, judgment: .known,
                                              changedAt: try nextJudgmentTime(for: term, now: now),
                                              origin: .archivedReviews)
        try insertVocabularyJudgment(change, outbound: true)
        publishVocabularyChange()
    }

    private func insertVocabularyJudgment(_ change: VocabularyJudgmentChange, outbound: Bool, payload: Data? = nil) throws {
        try execute("""
            INSERT INTO vocabulary_judgments (id, term_id, language, changed_at, outbound, payload)
            VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING;
            """, bindings: [.text(change.id.uuidString), .text(change.term.id), .text(change.term.language),
                            .double(change.changedAt.timeIntervalSince1970), .int(outbound ? 1 : 0),
                            .blob(try payload ?? JSONEncoder().encode(change))])
    }

    private func decodeVocabularyJudgment(_ row: [String: Any?]) throws -> VocabularyJudgmentChange {
        guard let bytes = payload(row, "payload") else { throw VocabularySetError.invalidTerm }
        return try JSONDecoder().decode(VocabularyJudgmentChange.self, from: bytes)
    }
}

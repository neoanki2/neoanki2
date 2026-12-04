import CryptoKit
import Foundation

/// The archive reader uses a read-only database connection. This plan is the
/// compare-and-swap handoff from the reader to the normal item change journal.
public struct AcademyRubyMigrationPlan: Decodable, Sendable {
    struct Change: Decodable, Sendable {
        let id: UUID
        let sourceID: String
        let revision: Int
        let before: [FieldValue]
        let after: [FieldValue]
    }

    let version: Int
    let libraryID: UUID
    let deckID: UUID
    let changes: [Change]

    public func apply(to databaseURL: URL) async throws -> AcademyRubyMigrationResult {
        let database = try SQLiteDatabase(path: databaseURL, createIfMissing: false)
        return try await database.applyAcademyRuby(self)
    }
}

public struct AcademyRubyMigrationResult: Encodable, Sendable {
    let changedItems: Int
    let alreadyAppliedItems: Int
    let changeCursor: Int64
    let preservedRows: [String: Int]
    let preservedVocabularyStatuses: Int
}

extension SQLiteDatabase {
    func performAcademyRuby(_ plan: AcademyRubyMigrationPlan) throws -> AcademyRubyMigrationResult {
        guard plan.version == 1, Set(plan.changes.map(\.id)).count == plan.changes.count else {
            throw DatabaseError.invalidItem("Invalid Japanese Academy migration plan.")
        }
        return try inTransaction {
            guard try metadataValue(forKey: "library_id").flatMap(UUID.init(uuidString:)) == plan.libraryID,
                  let root = try fetchDeck(id: plan.deckID), root.parentID == nil,
                  ["Japanese Academy", "Japanese Academy - Level 1"].contains(root.name) else {
                throw DatabaseError.invalidDeck("The migration plan belongs to a different Japanese Academy library.")
            }

            let decks = try fetchAllDecks().map {
                DeckSummary(id: $0.id, name: $0.name, parentID: $0.parentID, itemCount: 0, dueCount: 0)
            }
            let deckIDs = DeckTree.descendantIDs(of: root.id, in: decks)
            let records = try fetchItems(ids: Set(plan.changes.map(\.id)))
            let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.item.id, $0) })
            var types: [UUID: ItemType] = [:]
            var pending: [(item: Item, type: ItemType, createdAt: Date)] = []
            for change in plan.changes {
                guard let record = byID[change.id], let deckID = record.item.deckID, deckIDs.contains(deckID),
                      record.item.tags.filter({ $0.hasPrefix("migaku:") }) == ["migaku:\(change.sourceID)"],
                      let type = try types[record.item.itemTypeID] ?? fetchItemType(id: record.item.itemTypeID),
                      type.name == "Japanese Academy Lesson" || type.name == "Japanese Academy Vocabulary"
                        || type.id == VocabularySet.typeID else {
                    throw DatabaseError.invalidItem("Course item \(change.id) was moved, removed, or retagged.")
                }
                types[type.id] = type
                var before = record.item
                before.fields = change.before
                var proposed = record.item
                proposed.fields = change.after
                let cards = try fetchCards(for: change.id)
                proposed = try VocabularySet.preservingCoursePrompt(from: before, in: proposed, cards: cards, type: type)
                if record.item == proposed { continue }
                guard record.item.fields == change.before,
                      let revision = try fetchResourceRevision(resourceType: "item", resourceID: change.id.uuidString),
                      revision.revision == change.revision, !revision.isDeleted else {
                    throw DatabaseError.invalidItem("Course item \(change.id) changed after the dry run. Generate a fresh plan.")
                }
                try ItemStore.validateContent(proposed, against: type)
                pending.append((proposed, type, record.createdAt))
            }

            if pending.isEmpty {
                return AcademyRubyMigrationResult(changedItems: 0, alreadyAppliedItems: plan.changes.count,
                                                  changeCursor: try currentChangeCursor(), preservedRows: [:],
                                                  preservedVocabularyStatuses: 0)
            }

            let state = try protectedAcademyStudyState()
            let statuses = try computeVocabularyStatuses()
            let cursor = try currentChangeCursor()
            let now = Date.now
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            for entry in pending {
                try Task.checkCancellation()
                try updateAcademyItemFields(entry.item, type: entry.type, createdAt: entry.createdAt,
                                            fields: encoder.encode(entry.item.fields), at: now)
            }
            let events = try query(
                "SELECT resource_type, resource_id, is_tombstone FROM api_changes WHERE cursor > ?;",
                bindings: [.int(cursor)]
            )
            let eventIDs = Set(events.compactMap { row -> UUID? in
                guard row["resource_type"] as? String == "item", row["is_tombstone"] as? Int64 == 0
                else { return nil }
                return (row["resource_id"] as? String).flatMap(UUID.init(uuidString:))
            })
            guard events.count == pending.count, eventIDs == Set(pending.map(\.item.id)),
                  try protectedAcademyStudyState() == state, try computeVocabularyStatuses() == statuses else {
                throw DatabaseError.invalidItem("Japanese Academy study-state or sync verification failed. Changes were rolled back.")
            }
            return AcademyRubyMigrationResult(
                changedItems: pending.count, alreadyAppliedItems: plan.changes.count - pending.count,
                changeCursor: try currentChangeCursor(), preservedRows: state.mapValues(\.count),
                preservedVocabularyStatuses: statuses.count
            )
        }
    }

    private struct StudyStateDigest: Equatable {
        let count: Int
        let hash: SHA256.Digest
    }

    private func protectedAcademyStudyState() throws -> [String: StudyStateDigest] {
        let tables = [
            "cards", "review_logs", "review_reverts", "new_card_introductions", "scheduler_card_history",
            "scheduler_cohorts", "scheduler_params", "scheduler_presets", "fsrs_parameter_sets",
            "card_attention_acknowledgements", "vocabulary_judgments", "study_responses", "statistics_events",
        ]
        var result: [String: StudyStateDigest] = [:]
        for table in tables + ["items"] {
            // Item content and its update time are the intended changes.
            let columns = table == "items" ? "id, item_type_id, deck_id, tags, created_at" : "*"
            let rows = try query("SELECT \(columns) FROM \(table) ORDER BY rowid;")
            var hash = SHA256()
            for row in rows {
                for key in row.keys.sorted() {
                    hash.update(data: Data(key.utf8))
                    let bytes: Data
                    switch row[key] {
                    case let value as Data: bytes = value
                    case let value as Int64:
                        bytes = withUnsafeBytes(of: value.littleEndian) { Data($0) }
                    case let value as Double:
                        bytes = withUnsafeBytes(of: value.bitPattern.littleEndian) { Data($0) }
                    case let value as String: bytes = Data(value.utf8)
                    default: bytes = Data()
                    }
                    let length = withUnsafeBytes(of: UInt64(bytes.count).littleEndian) { Data($0) }
                    hash.update(data: length)
                    hash.update(data: bytes)
                }
                hash.update(data: Data([0]))
            }
            result[table] = StudyStateDigest(count: rows.count, hash: hash.finalize())
        }
        return result
    }
}

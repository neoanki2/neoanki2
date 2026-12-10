import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

/// Study asks whether the next new card is still admitted before showing it.
/// The check reads only the cards that can decide that card's rank, and must
/// agree with the full eligibility query for every card, scope, and day.
@Suite struct NewCardEligibilityCheckTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Fixture {
        let store: ItemStore
        let decks: [Deck]
        let root: URL
    }

    private func fixture(largeDeckCards: Int = 0) async throws -> Fixture {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-new-eligibility-\(UUID().uuidString)", isDirectory: true)
        let store = try ItemStore(databaseURL: root.appendingPathComponent("test.sqlite"))
        try await store.bootstrap()
        let basic = try await store.defaultItemType()
        let reverse = Template(
            name: "Reverse",
            prompt: Side(slots: [Slot(source: .field(BuiltInItemTypes.backFieldID))]),
            answer: Side(slots: [Slot(source: .field(BuiltInItemTypes.frontFieldID))]),
            interaction: .reveal,
            skill: Skill(input: .text, output: .freeResponse, operation: .recall)
        )
        let pair = try await store.createItemType(
            ItemType(name: "Both ways", fields: basic.fields, templates: basic.templates + [reverse]))
        let course = Deck(name: "Course", newCardsPerDay: 5)
        let strict = Deck(name: "Strict", parentID: course.id, newCardsPerDay: 2)
        let loose = Deck(name: "Loose", parentID: course.id, newCardsPerDay: 4)
        let open = Deck(name: "Open", parentID: strict.id)
        let single = Deck(name: "Single", newCardsPerDay: 3)
        let free = Deck(name: "Free")
        let hidden = Deck(name: "Hidden", newCardsPerDay: 1, includeInAllDecksStudy: false)
        let shown = Deck(name: "Shown", parentID: hidden.id, newCardsPerDay: 3)
        let decks = [course, strict, loose, open, single, free, hidden, shown]
        for deck in decks { _ = try await store.createDeck(deck) }
        var offset = 0.0
        let layout: [(UUID?, Int)] = [(strict.id, 4), (loose.id, 6), (open.id, 3), (single.id, 5), (course.id, 2),
                                      (free.id, 4), (hidden.id, 3), (shown.id, 4), (nil, 3)]
        for (deckID, count) in layout {
            for index in 0 ..< count {
                // Pairs of items share a creation time so ties fall back to the card identifier.
                if index.isMultiple(of: 2) { offset += 1 }
                // Even items have two sibling cards; family rules hold one back.
                let type = index.isMultiple(of: 2) ? pair.id : BuiltInItemTypes.basicID
                _ = try await store.createItem(Item(itemTypeID: type, fields: [
                    FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("\(deckID?.uuidString ?? "none") \(index)")),
                    FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer \(index)")),
                ], deckID: deckID), now: now.addingTimeInterval(-3_600 + offset))
            }
        }
        if largeDeckCards > 0 {
            for index in 0 ..< largeDeckCards {
                _ = try await store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                    FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Bulk \(index)")),
                    FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
                ], deckID: single.id), now: now.addingTimeInterval(-1_800 + Double(index)))
            }
        }
        // Consume part of today's allowance and suspend one waiting card.
        for _ in 0 ..< 3 {
            let card = try #require(try await store.fetchDueCards(scope: .deck(course.id, includeDescendants: true), asOf: now)
                .first { $0.card.memory.phase == .new })
            _ = try await store.submitReviewWithReceipt(cardID: card.card.id, rating: .good, now: now)
        }
        let waiting = try #require(try await store.fetchDueCards(scope: .deck(loose.id), asOf: now)
            .first { $0.card.memory.phase == .new })
        try await store.database.execute("UPDATE cards SET is_suspended = 1 WHERE id = ?;",
                                         bindings: [.text(waiting.card.id.uuidString)])
        return Fixture(store: store, decks: decks, root: root)
    }

    private func newCardIDs(_ store: ItemStore) async throws -> [UUID] {
        try await store.database.newCardIDsForTesting()
    }

    /// The unrestricted eligibility query, as Study used it before.
    private func reference(_ store: ItemStore, scope: DeckScope, asOf instant: Date) async throws -> Set<UUID> {
        let resolved: CardScope
        switch scope {
        case .allDecks: resolved = .allDecksStudy
        case .unassigned: resolved = .unassigned
        case let .deck(id, includeDescendants):
            let tree = try await store.deckTreeSummaries()
            resolved = .decks(includeDescendants ? DeckTree.descendantIDs(of: id, in: tree) : [id])
        }
        let day = try await store.studyDayKey(asOf: instant)
        let database = await store.database
        return try await database.referenceEligibleNewCards(scope: resolved, asOf: instant, studyDay: day)
    }

    @Test func singleCardCheckAgreesWithTheFullEligibilityQuery() async throws {
        let fixture = try await fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.store
        let ids = try await newCardIDs(store)
        let scopes: [DeckScope] = [.allDecks, .unassigned] + fixture.decks.flatMap {
            [DeckScope.deck($0.id, includeDescendants: true), .deck($0.id, includeDescendants: false)]
        }
        let tomorrow = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes)
        var admitted = 0
        var rejected = 0
        for instant in [now.addingTimeInterval(1), tomorrow.addingTimeInterval(60)] {
            for scope in scopes {
                let expected = try await reference(store, scope: scope, asOf: instant)
                for id in ids {
                    let actual = try await store.isNewStudyCardEligible(cardID: id, scope: scope, asOf: instant)
                    #expect(actual == expected.contains(id), "card \(id) scope \(scope) at \(instant)")
                    if actual { admitted += 1 } else { rejected += 1 }
                }
            }
        }
        // The fixture exercises both outcomes under every limiter shape.
        #expect(admitted > 50)
        #expect(rejected > 50)
        #expect(try await !store.isNewStudyCardEligible(cardID: UUID(), scope: .allDecks, asOf: now))
    }

    /// The check must not rank the whole new-card pool: its base scan uses an
    /// index bounded by the card itself rather than every new card.
    @Test func singleCardCheckDoesNotScanTheNewCardPool() async throws {
        let fixture = try await fixture(largeDeckCards: 300)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.store
        let database = await store.database
        let day = try await store.studyDayKey(asOf: now)
        let ids = try await newCardIDs(store)
        for id in [ids.first, ids.last].compactMap({ $0 }) {
            for scope in [CardScope.allDecksStudy, .all] {
                let plan = try await database.newCardEligibilityQueryPlan(cardID: id, scope: scope, asOf: now, studyDay: day)
                #expect(!plan.isEmpty)
                #expect(!plan.contains { $0.hasPrefix("SCAN cards") }, "\(plan)")
                #expect(!plan.contains { $0.contains("idx_cards_phase") }, "\(plan.joined(separator: " / "))")
            }
        }
    }

    /// Counts cut each limited deck's new cards to their admissible prefix
    /// before the family rules. The admitted set must equal the full query's.
    @Test func countedEligibilityAdmitsTheSameCardsAsTheFullQuery() async throws {
        let fixture = try await fixture(largeDeckCards: 40)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = fixture.store
        let database = await store.database
        let resolved = try await database.allDecksStudyScope()
        var scopes: [CardScope] = [.all, .allDecksStudy, resolved, .unassigned]
        scopes += fixture.decks.map { CardScope.decks([$0.id]) }
        scopes.append(.decks(Set(fixture.decks.prefix(4).map(\.id))))
        let tomorrow = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes)
        var admittedNew = 0
        for instant in [now.addingTimeInterval(1), tomorrow.addingTimeInterval(60)] {
            let day = try await store.studyDayKey(asOf: instant)
            for scope in scopes {
                for countsOnly in [false, true] {
                    let pruned = try await database.eligibleIDsForTesting(scope: scope, asOf: instant, studyDay: day,
                                                                          countsOnly: countsOnly, pruned: true)
                    let full = try await database.eligibleIDsForTesting(scope: scope, asOf: instant, studyDay: day,
                                                                        countsOnly: countsOnly, pruned: false)
                    #expect(pruned == full, "scope \(scope) at \(instant) countsOnly \(countsOnly)")
                    admittedNew += full.newCount
                }
            }
        }
        #expect(admittedNew > 20)
        // The tomorrow figure shares the same pruning.
        for scope in [CardScope.allDecksStudy, .all, resolved] {
            let pruned = try await database.countNewCardsAdmitted(scope: scope, atStudyDayStart: tomorrow)
            let reference = try await database.countNewCardsAdmitted(scope: scope, atStudyDayStart: tomorrow, pruned: false)
            #expect(pruned == reference, "\(scope)")
        }
    }
}

struct EligibleIDsForTesting: Equatable, Sendable {
    let ids: Set<UUID>
    let newCount: Int
}

extension SQLiteDatabase {
    fileprivate func eligibleIDsForTesting(scope: CardScope, asOf now: Date, studyDay: String,
                                           countsOnly: Bool, pruned: Bool) throws -> EligibleIDsForTesting {
        try inReadTransaction {
            let eligible = pruned
                ? try countedEligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay, countsOnly: countsOnly)
                : try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay, countsOnly: countsOnly)
            let rows = try query(eligible.sql + " SELECT id, phase FROM eligible_due;", bindings: eligible.bindings)
            return EligibleIDsForTesting(
                ids: Set(rows.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }),
                newCount: rows.filter { $0["phase"] as? String == "new" }.count)
        }
    }

    fileprivate func newCardIDsForTesting() throws -> [UUID] {
        try query("SELECT id FROM cards WHERE phase = 'new' ORDER BY due_at, id;")
            .compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
    }

    fileprivate func referenceEligibleNewCards(scope: CardScope, asOf now: Date, studyDay: String) throws -> Set<UUID> {
        try inReadTransaction {
            let scope = try scope == .allDecksStudy ? allDecksStudyScope() : scope
            let eligible = try eligibleDueCardsCTE(scope: scope, asOf: now, studyDay: studyDay)
            return Set(try query(eligible.sql + " SELECT id FROM eligible_due WHERE phase = 'new';",
                                 bindings: eligible.bindings)
                .compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
        }
    }
}

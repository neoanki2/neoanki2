import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

/// The scope home's "Up to N new cards tomorrow" figure: the next study day's
/// regular eligibility, reported only once today's daily limits are used up.
private func tomorrowStore() async throws -> ItemStore {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-new-tomorrow-\(UUID().uuidString)", isDirectory: true)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"))
    try await store.bootstrap()
    return store
}

private let tomorrowNow = Date(timeIntervalSince1970: 1_800_000_000)

private func addCards(_ store: ItemStore, count: Int, deck: UUID, label: String) async throws {
    for index in 0 ..< count {
        _ = try await store.createItem(Item(
            itemTypeID: BuiltInItemTypes.basicID,
            fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("\(label) \(index)")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
            ],
            deckID: deck
        ), now: tomorrowNow.addingTimeInterval(-3_600 + Double(index)))
    }
}

/// Introduces new cards through Study's own queue, consuming today's limits.
private func introduce(_ store: ItemStore, count: Int, scope: DeckScope) async throws {
    for _ in 0 ..< count {
        let card = try #require(try await store.fetchDueCards(scope: scope, asOf: tomorrowNow)
            .first { $0.card.memory.phase == .new })
        _ = try await store.submitReviewWithReceipt(cardID: card.card.id, rating: .good, now: tomorrowNow)
    }
}

private func summary(_ store: ItemStore, _ scope: DeckScope) async throws -> ScopeSummary {
    try await store.scopeSummary(scope: scope, asOf: tomorrowNow.addingTimeInterval(1))
}

@Test func reachedLimitReportsTheNextDaysLimitNotTheWholePool() async throws {
    let store = try await tomorrowStore()
    let deck = Deck(name: "Vocabulary", newCardsPerDay: 3)
    _ = try await store.createDeck(deck)
    try await addCards(store, count: 40, deck: deck.id, label: "Word")
    let scope = DeckScope.deck(deck.id, includeDescendants: false)
    try await introduce(store, count: 3, scope: scope)

    let result = try await summary(store, scope)
    #expect(result.availableNewCount == 0)
    #expect(result.newCount == 37)
    #expect(result.newCardsTomorrowCount == 3)
    #expect(result.nextNewCardsAt == StudyDay.nextRollover(
        after: tomorrowNow.addingTimeInterval(1), rolloverMinutes: StudyDay.defaultRolloverMinutes))
    let availability = try await store.studyAvailability(scope: scope, asOf: tomorrowNow.addingTimeInterval(1))
    #expect(availability.nextStudyAt != nil)
}

@Test func reachedLimitIsCappedByTheRemainingUnsuspendedPool() async throws {
    let store = try await tomorrowStore()
    let deck = Deck(name: "Short", newCardsPerDay: 5)
    _ = try await store.createDeck(deck)
    try await addCards(store, count: 9, deck: deck.id, label: "Card")
    let scope = DeckScope.deck(deck.id, includeDescendants: false)
    try await introduce(store, count: 5, scope: scope)
    // Two of the four remaining new cards are suspended.
    try await store.database.execute("""
        UPDATE cards SET is_suspended = 1 WHERE id IN (
            SELECT id FROM cards WHERE phase = 'new' ORDER BY due_at LIMIT 2);
        """)

    #expect(try await summary(store, scope).newCardsTomorrowCount == 2)
}

@Test func unusedAllowanceShowsNoTomorrowFigure() async throws {
    let store = try await tomorrowStore()
    let deck = Deck(name: "Room left", newCardsPerDay: 5)
    _ = try await store.createDeck(deck)
    try await addCards(store, count: 20, deck: deck.id, label: "Card")
    let scope = DeckScope.deck(deck.id, includeDescendants: false)
    try await introduce(store, count: 2, scope: scope)

    let result = try await summary(store, scope)
    #expect(result.availableNewCount == 3)
    #expect(result.newCardsTomorrowCount == 0)
    #expect(result.nextNewCardsAt == nil)
}

@Test func allDecksTomorrowLeavesOutDecksExcludedFromAllDecksStudy() async throws {
    let store = try await tomorrowStore()
    let included = Deck(name: "Included", newCardsPerDay: 2)
    let excluded = Deck(name: "Excluded", newCardsPerDay: 4, includeInAllDecksStudy: false)
    _ = try await store.createDeck(included)
    _ = try await store.createDeck(excluded)
    try await addCards(store, count: 10, deck: included.id, label: "Included")
    try await addCards(store, count: 10, deck: excluded.id, label: "Excluded")
    try await introduce(store, count: 2, scope: .allDecks)

    let allDecks = try await summary(store, .allDecks)
    #expect(allDecks.availableNewCount == 0)
    #expect(allDecks.newCardsTomorrowCount == 2)
    // The excluded deck still has today's allowance when studied directly.
    let direct = try await summary(store, .deck(excluded.id, includeDescendants: false))
    #expect(direct.availableNewCount == 4)
    #expect(direct.newCardsTomorrowCount == 0)
}

@Test func nestedLimitsShareTheParentAllowanceAndKeepChildCaps() async throws {
    let store = try await tomorrowStore()
    let parent = Deck(name: "Language", newCardsPerDay: 4)
    let grammar = Deck(name: "Grammar", parentID: parent.id, newCardsPerDay: 3)
    let words = Deck(name: "Words", parentID: parent.id, newCardsPerDay: 3)
    for deck in [parent, grammar, words] { _ = try await store.createDeck(deck) }
    try await addCards(store, count: 20, deck: grammar.id, label: "Grammar")
    try await addCards(store, count: 20, deck: words.id, label: "Word")
    let scope = DeckScope.deck(parent.id, includeDescendants: true)
    try await introduce(store, count: 4, scope: scope)

    // 3 + 3 child slots, limited to the parent's 4.
    #expect(try await summary(store, scope).availableNewCount == 0)
    #expect(try await summary(store, scope).newCardsTomorrowCount == 4)
    #expect(try await summary(store, .allDecks).newCardsTomorrowCount == 4)
}

@Test func stricterChildCapLimitsTomorrowBelowTheParentAllowance() async throws {
    let store = try await tomorrowStore()
    let parent = Deck(name: "Course", newCardsPerDay: 10)
    let limited = Deck(name: "Limited", parentID: parent.id, newCardsPerDay: 2)
    let open = Deck(name: "Open", parentID: parent.id)
    for deck in [parent, limited, open] { _ = try await store.createDeck(deck) }
    try await addCards(store, count: 10, deck: limited.id, label: "Limited")
    try await addCards(store, count: 2, deck: open.id, label: "Open")
    let scope = DeckScope.deck(parent.id, includeDescendants: true)
    try await introduce(store, count: 4, scope: scope)

    let result = try await summary(store, scope)
    #expect(result.availableNewCount == 0)
    // The open child is exhausted; the limited child admits its own 2.
    #expect(result.newCardsTomorrowCount == 2)
}

@Test func zeroLimitPromisesNoNewCardsTomorrow() async throws {
    let store = try await tomorrowStore()
    let deck = Deck(name: "Paused", newCardsPerDay: 0)
    _ = try await store.createDeck(deck)
    try await addCards(store, count: 5, deck: deck.id, label: "Paused")

    let result = try await summary(store, .deck(deck.id, includeDescendants: false))
    #expect(result.newCardsTomorrowCount == 0)
    #expect(result.nextNewCardsAt == nil)
}

@Test func prunedTomorrowCountMatchesUnrestrictedEligibilityWithSiblingCards() async throws {
    let store = try await tomorrowStore()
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
    let root = Deck(name: "Root", newCardsPerDay: 5)
    let strict = Deck(name: "Strict", parentID: root.id, newCardsPerDay: 2)
    let loose = Deck(name: "Loose", parentID: root.id, newCardsPerDay: 4)
    let open = Deck(name: "Open", parentID: strict.id)
    let other = Deck(name: "Other", newCardsPerDay: 3)
    for deck in [root, strict, loose, open, other] { _ = try await store.createDeck(deck) }
    var offset = 0.0
    for (deck, count) in [(strict, 4), (loose, 6), (open, 3), (other, 5), (root, 2)] {
        for index in 0 ..< count {
            offset += 1
            _ = try await store.createItem(Item(itemTypeID: pair.id, fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("\(deck.name) \(index)")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
            ], deckID: deck.id), now: tomorrowNow.addingTimeInterval(-3_600 + offset))
        }
    }
    try await introduce(store, count: 5, scope: .deck(root.id, includeDescendants: true))
    let tomorrow = StudyDay.nextRollover(after: tomorrowNow, rolloverMinutes: StudyDay.defaultRolloverMinutes)
    let database = await store.database
    let subtree = Set([root.id, strict.id, loose.id, open.id])
    for scope in [CardScope.all, .decks(subtree), .decks([strict.id, open.id]), .decks([loose.id])] {
        let pruned = try await database.countNewCardsAdmitted(scope: scope, atStudyDayStart: tomorrow)
        let reference = try await database.countNewCardsAdmitted(
            scope: scope, atStudyDayStart: tomorrow, pruned: false)
        #expect(pruned == reference)
        #expect(pruned > 0)
    }
    #expect(try await summary(store, .deck(root.id, includeDescendants: true)).newCardsTomorrowCount == 5)
}

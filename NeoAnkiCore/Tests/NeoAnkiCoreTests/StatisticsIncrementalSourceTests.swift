import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// Statistics used to decode every card, fold every review into maturity, and
// read every item again after any grade (about 3.5 s on a 27,000-card
// library). The reader now patches its projection from the change journal.
// These tests prove a patched source equals a source read from scratch.

private let incrementalNow = Date(timeIntervalSince1970: 1_900_000_000)

private func incrementalFixture() async throws -> (ItemStore, URL) {
    let url = TestTemporaryDirectory.url
        .appendingPathComponent("statistics-incremental-\(UUID())/library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    return (store, url)
}

private func basicItem(_ front: String, deck: UUID?) -> Item {
    Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(front)),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer \(front)")),
    ], deckID: deck)
}

/// Every source field the engine reads, in a comparable form.
private func canonical(_ source: StatisticsSource) -> [String] {
    var rows: [String] = []
    for entry in source.cards {
        rows.append([
            "card", entry.card.id.uuidString, "\(entry.card)", entry.itemTypeID.uuidString, entry.interaction,
            "\(entry.maintaining)", "\(entry.parameters)", "\(entry.newCardsPerDay.map(String.init) ?? "-")",
            "\(entry.forecastParameters.map { "\($0)" } ?? "-")", "\(entry.forecastMemory.map { "\($0)" } ?? "-")",
            "\(entry.orderedWork)",
        ].joined(separator: "|"))
    }
    rows += source.introductions.map { "intro|\($0.cardID)|\($0.deckID?.uuidString ?? "-")|\($0.studyDay)" }.sorted()
    rows += source.events.map { "event|\($0.id)|\($0.kind)|\($0.cardID)" }
    rows += source.segments.map { "segment|\($0.id)" }
    rows += source.decks.map { "deck|\($0.id)|\($0.name)|\($0.newCardsPerDay.map(String.init) ?? "-")" }.sorted()
    rows += source.itemDecks.map { "itemDeck|\($0.key)|\($0.value)" }.sorted()
    rows += source.liveItems.map { "live|\($0)" }.sorted()
    rows += source.deletedItems.map { "deleted|\($0)" }.sorted()
    rows.append("rollover|\(source.rollover)")
    rows += source.itemTypeNames.map { "type|\($0.key)|\($0.value)" }.sorted()
    rows += source.templateNames.map { "template|\($0.key)|\($0.value)" }.sorted()
    return rows
}

/// A new store opens new connections, so its first read is a full read.
private func freshSource(_ url: URL) async throws -> StatisticsSource {
    let store = try ItemStore(databaseURL: url)
    return try await store.statisticsSource()
}

private func readerStatistics(_ store: ItemStore) async throws -> StatisticsProjectionReadStatistics {
    let reader = try #require(await store.statisticsReaderTask)
    return await (try reader.value).statisticsCache.readStatistics
}

@Test func incrementalStatisticsSourceMatchesAFullReadAcrossGradesEditsAndDeletes() async throws {
    let (store, url) = try await incrementalFixture()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let first = try await store.createDeck(Deck(name: "First"))
    let second = try await store.createDeck(Deck(name: "Second"))
    var items: [Item] = []
    for index in 0..<24 {
        let item = basicItem("Q\(index)", deck: index.isMultiple(of: 3) ? nil : (index.isMultiple(of: 2) ? first.id : second.id))
        _ = try await store.createItem(item, now: incrementalNow.addingTimeInterval(Double(index)))
        items.append(item)
    }
    var clock = incrementalNow.addingTimeInterval(600)
    func expectMatch(_ step: String) async throws {
        let incremental = try await store.statisticsSource()
        let full = try await freshSource(url)
        #expect(canonical(incremental) == canonical(full), "\(step)")
    }
    try await expectMatch("initial")
    let initial = try await readerStatistics(store)
    #expect(initial.fullRebuilds == 1)

    // Grades across days, including lapses: memory, maturity, introductions.
    let cards = try await store.database.fetchAllCards()
    var lastReview: UUID?
    for day in 0..<6 {
        for (index, card) in cards.prefix(10).enumerated() {
            let rating: ReviewRating = (index + day).isMultiple(of: 5) ? .again : .good
            let receipt = try await store.submitReviewWithReceipt(
                cardID: card.id, rating: rating, now: clock, durationMs: 4_000)
            lastReview = receipt.reviewLogID
            clock.addTimeInterval(60)
        }
        clock.addTimeInterval(Double(10 + 15 * day) * 86_400)
        try await expectMatch("grades day \(day)")
    }
    // Long recalls reach maintenance, so maturity is part of the comparison.
    #expect(try await store.statisticsSource().cards.contains(where: \.maintaining))
    let afterGrades = try await readerStatistics(store)
    #expect(afterGrades.fullRebuilds == 1)
    #expect(afterGrades.incrementalRefreshes >= 4)

    // Undo the latest review.
    try await store.revertReview(reviewLogID: try #require(lastReview), now: clock)
    try await expectMatch("revert")

    // Suspend items, edit one, move one to another deck, delete one.
    _ = try await store.setItemsSuspended([items[1].id, items[2].id], isSuspended: true, now: clock)
    try await expectMatch("suspend")
    var edited = items[4]
    edited.fields[1].value = .text("Changed answer")
    _ = try await store.updateItem(edited, now: clock)
    try await expectMatch("edit")
    _ = try await store.moveItemsInBatch([ItemMoveSelection(itemID: items[5].id, expectedDeckID: items[5].deckID)], to: first.id)
    try await expectMatch("move")
    _ = try await store.deleteItem(id: items[6].id, now: clock)
    try await expectMatch("delete")
    _ = try await store.createItem(basicItem("Added", deck: second.id), now: clock)
    try await expectMatch("create")

    // Deck limits feed every card's entry.
    var limited = try await store.deck(id: first.id)
    limited.newCardsPerDay = 3
    _ = try await store.updateDeck(limited)
    try await expectMatch("deck limit")
    let limitedCard = try #require(try await store.database.fetchAllCards().first { $0.deckID == first.id && $0.memory.reps == 0 })
    _ = try await store.submitReview(cardID: limitedCard.id, rating: .good, now: clock, durationMs: 2_000)
    try await expectMatch("grade after limit")
    #expect(try await readerStatistics(store).fullRebuilds == 1)
}

@Test func oneGradeRefreshesOnlyTheGradedCard() async throws {
    let (store, url) = try await incrementalFixture()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let deck = try await store.createDeck(Deck(name: "Deck"))
    for index in 0..<200 {
        _ = try await store.createItem(basicItem("Q\(index)", deck: deck.id), now: incrementalNow.addingTimeInterval(Double(index)))
    }
    let cards = try await store.database.fetchAllCards()
    var clock = incrementalNow.addingTimeInterval(3_600)
    for card in cards.prefix(50) {
        _ = try await store.submitReview(cardID: card.id, rating: .good, now: clock, durationMs: 3_000)
        clock.addTimeInterval(30)
    }
    _ = try await store.statisticsSource()
    let before = try await readerStatistics(store)
    _ = try await store.submitReview(cardID: cards[0].id, rating: .good, now: clock.addingTimeInterval(86_400), durationMs: 3_000)
    _ = try await store.statisticsSource()
    let after = try await readerStatistics(store)
    #expect(after.fullRebuilds == before.fullRebuilds)
    #expect(after.incrementalRefreshes == before.incrementalRefreshes + 1)
    #expect(after.decodedCards - before.decodedCards == 1)
    // Only the graded card's two reviews are decoded again, not all 51.
    #expect(after.decodedReviews - before.decodedReviews == 2)
}

@Test func aReplacedJournalRebuildsTheStatisticsProjection() async throws {
    let (store, url) = try await incrementalFixture()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    for index in 0..<5 {
        _ = try await store.createItem(basicItem("Q\(index)", deck: nil), now: incrementalNow.addingTimeInterval(Double(index)))
    }
    _ = try await store.statisticsSource()
    #expect(try await readerStatistics(store).fullRebuilds == 1)
    // Rewriting the anchor row's transaction mimics a restored library whose
    // journal reuses the same cursors for different history.
    try await store.database.execute("UPDATE api_changes SET transaction_id = 'replaced' WHERE cursor = (SELECT MAX(cursor) FROM api_changes);")
    let card = try #require(try await store.database.fetchAllCards().first)
    _ = try await store.submitReview(cardID: card.id, rating: .good, now: incrementalNow.addingTimeInterval(3_600), durationMs: 1_000)
    let incremental = try await store.statisticsSource()
    #expect(try await readerStatistics(store).fullRebuilds == 2)
    #expect(canonical(incremental) == canonical(try await freshSource(url)))
}

@Test func parallelPayloadDecodingMatchesASequentialDecodeInOrder() throws {
    let encoder = JSONEncoder()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let logs = (0..<5_000).map { index in
        ReviewLog(
            id: UUID(), cardID: UUID(), reviewedAt: start.addingTimeInterval(Double(index)),
            rating: ReviewRating.allCases[index % ReviewRating.allCases.count], elapsedDays: Double(index % 9),
            scheduledDays: Double(index % 7), phaseBefore: index.isMultiple(of: 3) ? .new : .review,
            durationMs: index)
    }
    var payloads = try logs.map { try encoder.encode($0) }
    // Unreadable rows decode to nil in place, without shifting later rows.
    payloads[17] = Data("not json".utf8)
    payloads[4_321] = Data()
    let decoded = StatisticsParallelDecoding.decode(ReviewLog.self, payloads)
    let decoder = JSONDecoder()
    #expect(decoded == payloads.map { try? decoder.decode(ReviewLog.self, from: $0) })
    #expect(decoded[17] == nil && decoded[4_321] == nil)
    #expect(decoded.compactMap { $0 }.count == logs.count - 2)
    #expect(decoded[4_999] == logs[4_999])
    // Small inputs take the sequential path with the same result.
    #expect(StatisticsParallelDecoding.decode(ReviewLog.self, Array(payloads[0..<10])) == Array(decoded[0..<10]))
}

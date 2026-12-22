import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiFeatures

private let dayStart = StudyDay.start(
    for: Date(timeIntervalSince1970: 1_900_000_000), rolloverMinutes: StudyDay.defaultRolloverMinutes)
private let now = dayStart.addingTimeInterval(10 * 3_600)

private func addItems(_ count: Int, to deck: Deck, in store: ItemStore) async throws {
    for index in 0..<count {
        _ = try await store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("\(deck.name) \(index)")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ], deckID: deck.id), now: dayStart.addingTimeInterval(Double(index - 1_000_000)))
    }
}

@Test @MainActor func infiniteStudyPullsReviewsForwardBuysANewCardThenWaits() async throws {
    let url = TestTemporaryDirectory.url.appendingPathComponent("infinite-session-\(UUID())/library.sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    var course = try await store.createDeck(Deck(name: "Course"))
    try await addItems(3, to: course, in: store)
    // Reviews due tomorrow, 95% of the way through their interval.
    let due = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes)
        .addingTimeInterval(3_600)
    for card in try await store.fetchDueCards(scope: .deck(course.id), asOf: now) {
        try await store.testingScheduleReview(
            cardID: card.id, lastReview: due.addingTimeInterval(-due.timeIntervalSince(now) / 0.05), due: due)
    }
    // No regular new cards, so every introduction is a bought one.
    course.newCardsPerDay = 0
    course = try await store.updateDeck(course)
    try await addItems(2, to: course, in: store)

    let model = StudyFeatureModel(library: SQLiteLibraryRepository(store: store), scope: .deck(course.id),
                                  title: course.name, clock: { now })
    await model.startInfiniteStudy(scope: .deck(course.id), title: course.name)

    for slots in 0..<3 {
        #expect(model.infiniteSlots == slots)
        #expect(model.currentCard?.card.memory.phase == .review)
        model.revealAnswer()
        await model.grade(.good)
    }
    #expect(model.infiniteSlots == 3)
    #expect(model.currentCard?.card.memory.phase == .new)
    model.revealAnswer()
    await model.grade(.good)

    #expect(model.infiniteSlots == 0)
    #expect(model.currentCard == nil)
    #expect(!model.isComplete)
    #expect(model.waitingUntil != nil)
    #expect(model.completion.reviews == 4)

    // Undo leaves the wait and brings the bought card back; its slots return.
    await model.undoLastGrade()
    #expect(model.waitingUntil == nil)
    #expect(model.currentCard?.card.memory.phase == .new)
    await model.grade(.good)
    #expect(model.infiniteSlots == 0)
    #expect(model.waitingUntil != nil)
    #expect(model.completion.reviews == 4)
}

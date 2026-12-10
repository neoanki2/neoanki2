import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

@testable import NeoAnkiFeatures

private final class RecoveryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date
    init(_ instant: Date) { self.instant = instant }
    func set(_ value: Date) { lock.lock(); instant = value; lock.unlock() }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return instant }
}

private struct RecoveryLibrary {
    let repository: SQLiteLibraryRepository
    let directory: URL

    static func make() async throws -> RecoveryLibrary {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-study-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        return .init(repository: repository, directory: directory)
    }

    @discardableResult
    func seed(_ count: Int, interaction: Interaction? = nil, answer: String = "Answer") async throws -> [UUID] {
        let typeID = BuiltInItemTypes.basicID
        if let interaction {
            var type = try #require(try await repository.loadItemTypes().itemTypes.first { $0.id == typeID })
            type.templates[0].interaction = interaction
            _ = try await repository.updateItemType(type, asOf: .now)
        }
        var items: [UUID] = []
        for index in 0..<count {
            let item = Item(itemTypeID: typeID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text(answer)),
            ])
            _ = try await repository.createItem(item, asOf: .now.addingTimeInterval(-60))
            items.append(item.id)
        }
        return items
    }

    @MainActor
    func model(clock: RecoveryClock? = nil) -> StudyFeatureModel {
        if let clock {
            return StudyFeatureModel(library: repository, scope: .allDecks, title: "All Decks", clock: { clock.now() })
        }
        return StudyFeatureModel(library: repository, scope: .allDecks, title: "All Decks")
    }

    var store: StudySessionSnapshotStore {
        StudySessionSnapshotStore(directory: directory.appendingPathComponent("StudySessions", isDirectory: true))
    }

    func memory(of cardID: UUID) async throws -> MemoryState {
        try #require(try await repository.cards().first { $0.id == cardID }).memory
    }
}

// MARK: - Multi-step undo

@Test @MainActor func severalGradesUndoInOrderAndRestoreEachCardsMemory() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(3)
    let model = library.model()
    await model.start()
    var graded: [(id: UUID, before: MemoryState)] = []
    for rating in [ReviewRating.good, .easy, .hard] {
        let card = try #require(model.currentCard)
        graded.append((card.id, try await library.memory(of: card.id)))
        model.revealAnswer()
        await model.grade(rating)
    }
    #expect(model.undoableGradeCount == 3)
    #expect(model.pendingGradeUndo?.rating == .hard)

    for expected in graded.reversed() {
        await model.undoLastGrade()
        #expect(model.error == nil)
        #expect(model.currentCard?.id == expected.id)
        #expect(model.isAnswerRevealed)
        #expect(try await library.memory(of: expected.id) == expected.before)
    }
    #expect(model.undoableGradeCount == 0)
    #expect(!model.canUndo)
    #expect(model.completion == .init(reviews: 0, uniqueCards: 0, uniqueItems: 0))
    #expect(try await library.repository.dueCount(scope: .allDecks, asOf: .now) == 3)
}

@Test @MainActor func skipKeepsUndoHistoryAndDismissOnlyHidesTheBanner() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(3)
    let model = library.model()
    await model.start()
    let first = try #require(model.currentCard?.id)
    model.revealAnswer()
    await model.grade(.good)
    await model.skip()
    #expect(model.canUndo)
    model.dismissGradeUndo()
    #expect(!model.showsUndoBanner)
    #expect(model.canUndo)
    await model.undoLastGrade()
    #expect(model.currentCard?.id == first)
}

// MARK: - Change grade

@Test @MainActor func changeGradeReplacesTheReviewInOneAction() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(2)
    let model = library.model()
    await model.start()
    let card = try #require(model.currentCard)
    model.revealAnswer()
    await model.grade(.easy)
    let original = try #require(model.pendingGradeUndo)

    await model.changeLastGrade(to: .again)

    #expect(model.error == nil)
    let replacement = try #require(model.pendingGradeUndo)
    #expect(replacement.rating == .again)
    #expect(replacement.reviewedCardID == card.id)
    #expect(replacement.reviewLogID != original.reviewLogID)
    #expect(replacement.attempt?.durationMilliseconds == original.attempt?.durationMilliseconds)
    #expect(model.undoableGradeCount == 1)
    #expect(model.completion.reviews == 1)
    // Again queues the in-session repeat that Easy did not.
    #expect(model.remainingCount == 2)
    let memory = try await library.memory(of: card.id)
    #expect(memory.phase == .learning || memory.phase == .relearning)

    await model.undoLastGrade()
    #expect(try await library.memory(of: card.id).phase == .new)
}

@Test @MainActor func changingToTheSameGradeDoesNothing() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(2)
    let model = library.model()
    await model.start()
    model.revealAnswer()
    await model.grade(.good)
    let undo = model.pendingGradeUndo
    await model.changeLastGrade(to: .good)
    #expect(model.pendingGradeUndo == undo)
}

// MARK: - Answer correction

@Test @MainActor func learnerCanAcceptAWrongTypedAnswerForThisAttemptOnly() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(1, interaction: .type, answer: "colour")
    let model = library.model()
    await model.start()
    #expect(!model.canOverrideEvaluation)
    model.updateTypedAnswer("color")
    model.submitTypedAnswer()
    #expect(model.answerEvaluation == .incorrect)
    #expect(model.canOverrideEvaluation)

    model.acceptResponseAsCorrect()
    #expect(model.answerEvaluation == .correct)
    #expect(model.isEvaluationOverridden)
    #expect(!model.canOverrideEvaluation)
    model.restoreAutomaticEvaluation()
    #expect(model.answerEvaluation == .incorrect)
    #expect(!model.isEvaluationOverridden)

    model.acceptResponseAsCorrect()
    await model.grade(.good)
    #expect(model.pendingGradeUndo?.attempt?.checkedCorrect == true)
    #expect(!model.isEvaluationOverridden)
    // The card's accepted answers are unchanged.
    let item = try #require(try await library.repository.item(id: model.pendingGradeUndo!.reviewedItemID))
    #expect(item.item.fields.contains { $0.value == .text("colour") })
}

@Test @MainActor func correctOrSelfGradedAnswersCannotBeOverridden() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(1, interaction: .type, answer: "Paris")
    let model = library.model()
    await model.start()
    model.updateTypedAnswer("paris")
    model.submitTypedAnswer()
    #expect(model.answerEvaluation == .correct)
    #expect(!model.canOverrideEvaluation)
    model.acceptResponseAsCorrect()
    #expect(!model.isEvaluationOverridden)
}

// MARK: - Continuing after an interruption

@Test @MainActor func relaunchResumesPositionRepeatsUndoAndDraft() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(4, interaction: .type, answer: "Answer")
    let first = library.model()
    await first.start()
    let failed = try #require(first.currentCard?.id)
    first.revealAnswer()
    await first.grade(.again)
    let passed = try #require(first.currentCard?.id)
    first.revealAnswer()
    await first.grade(.good)
    let current = try #require(first.currentCard?.id)
    first.updateTypedAnswer("half-typed")
    let remainingBefore = first.remainingCount
    #expect(library.store.load() != nil)

    // A new process: nothing in memory survives except the device-local files.
    let resumed = library.model()
    await resumed.continueOrStart(scope: .allDecks, title: "All Decks")

    #expect(resumed.error == nil)
    #expect(resumed.currentCard?.id == current)
    #expect(resumed.typedAnswer == "half-typed")
    #expect(!resumed.isAnswerRevealed)
    #expect(resumed.remainingCount == remainingBefore)
    #expect(resumed.reviewedCount == 2)
    #expect(resumed.restoreResult == .init(droppedCardCount: 0, droppedUndoCount: 0))
    #expect(resumed.undoableGradeCount == 2)

    await resumed.undoLastGrade()
    #expect(resumed.currentCard?.id == passed)
    await resumed.undoLastGrade()
    #expect(resumed.currentCard?.id == failed)
    #expect(try await library.memory(of: failed).phase == .new)
    #expect(resumed.completion.reviews == 0)
}

@Test @MainActor func resumedSessionStillRunsItsRepeatRound() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(2)
    let first = library.model()
    await first.start()
    let failed = try #require(first.currentCard?.id)
    first.revealAnswer()
    await first.grade(.again)

    let resumed = library.model()
    await resumed.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(resumed.remainingCount == 2)
    resumed.revealAnswer()
    await resumed.grade(.good)
    #expect(resumed.currentCard?.id == failed)
    resumed.revealAnswer()
    await resumed.grade(.easy)
    #expect(resumed.isComplete)
    // Completion leaves nothing to resume.
    #expect(library.store.load() == nil)
}

@Test @MainActor func resumeDropsCardsDeletedOrReviewedElsewhere() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(4)
    let first = library.model()
    await first.start()
    let graded = try #require(first.currentCard)
    first.revealAnswer()
    await first.grade(.good)
    let remaining = first.queue.dropFirst(first.index).map(\.self)
    #expect(remaining.count == 3)

    // Another device reviewed the graded card again and a queued card; a third was deleted.
    _ = try await library.repository.submitReview(cardID: graded.id, rating: .easy, asOf: .now, durationMilliseconds: 1)
    _ = try await library.repository.submitReview(cardID: remaining[0].id, rating: .easy, asOf: .now, durationMilliseconds: 1)
    _ = try await library.repository.deleteItem(id: remaining[1].item.id, asOf: .now)

    let resumed = library.model()
    await resumed.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(resumed.restoreResult == .init(droppedCardCount: 2, droppedUndoCount: 1))
    #expect(resumed.currentCard?.id == remaining[2].id)
    #expect(resumed.remainingCount == 1)
    #expect(!resumed.canUndo)
}

@Test @MainActor func nextStudyDayStartsFreshAndDiscardsTheSnapshot() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(3)
    let clock = RecoveryClock(.now)
    let first = library.model(clock: clock)
    await first.start()
    first.revealAnswer()
    await first.grade(.good)
    #expect(library.store.load() != nil)

    clock.set(.now.addingTimeInterval(2 * 24 * 60 * 60))
    let resumed = library.model(clock: clock)
    await resumed.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(resumed.reviewedCount == 0)
    #expect(!resumed.canUndo)
    #expect(resumed.restoreResult == nil)
}

@Test @MainActor func studyWithoutSavedProgressStartsNormally() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(3)
    let opened = library.model()
    await opened.continueOrStart(scope: .allDecks, title: "All Decks")
    // Opening study without answering anything saves nothing to continue.
    #expect(library.store.load() == nil)

    let model = library.model()
    await model.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(model.error == nil)
    #expect(model.reviewedCount == 0)
    #expect(model.remainingCount == 3)
    #expect(model.restoreResult == nil)
}

@Test @MainActor func progressSavedForAnotherScopeDoesNotTakeOverStudy() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(3)
    let unassigned = StudyFeatureModel(library: library.repository, scope: .unassigned, title: "Unassigned")
    await unassigned.continueOrStart(scope: .unassigned, title: "Unassigned")
    unassigned.revealAnswer()
    await unassigned.grade(.good)
    #expect(library.store.load()?.scope.scope == .unassigned)

    let allDecks = library.model()
    await allDecks.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(allDecks.sessionScope == .allDecks)
    #expect(allDecks.reviewedCount == 0)
    #expect(!allDecks.canUndo)
    #expect(allDecks.restoreResult == nil)
    // The other scope's progress stays until this study saves its own.
    #expect(library.store.load()?.scope.scope == .unassigned)

    let back = StudyFeatureModel(library: library.repository, scope: .unassigned, title: "Unassigned")
    await back.continueOrStart(scope: .unassigned, title: "Unassigned")
    #expect(back.reviewedCount == 1)
    #expect(back.canUndo)

    allDecks.revealAnswer()
    await allDecks.grade(.good)
    #expect(library.store.load()?.scope.scope == .allDecks)
}

@Test @MainActor func revealedAnswerAndOverrideSurviveRelaunch() async throws {
    let library = try await RecoveryLibrary.make()
    defer { try? FileManager.default.removeItem(at: library.directory) }
    try await library.seed(2, interaction: .type, answer: "colour")
    let first = library.model()
    await first.start()
    first.updateTypedAnswer("color")
    first.submitTypedAnswer()
    first.acceptResponseAsCorrect()
    // A draft alone is progress worth resuming.
    #expect(library.store.load() != nil)
    #expect(library.store.loadDraft()?.isEvaluationOverridden == true)

    let resumed = library.model()
    await resumed.continueOrStart(scope: .allDecks, title: "All Decks")
    #expect(resumed.isAnswerRevealed)
    #expect(resumed.typedAnswer == "color")
    #expect(resumed.answerEvaluation == .correct)
    #expect(resumed.isEvaluationOverridden)
}

// MARK: - Undo with sync

private func sync(_ source: SQLiteLibraryRepository, to destination: SQLiteLibraryRepository, after cursor: Int64) async throws -> Int64 {
    let changes = try await source.changes(after: cursor, limit: 1_000)
    let envelopes = try await SQLiteLibrarySyncAdapter(repository: source).encode(changes: changes, deviceID: "source")
    try await SQLiteLibrarySyncAdapter(repository: destination).applyRemote(envelopes, origin: .cloud)
    return changes.last?.cursor ?? cursor
}

@Test @MainActor func undoingUploadedGradesRevertsThemOnTheOtherDevice() async throws {
    let mac = try await RecoveryLibrary.make(), phone = try await RecoveryLibrary.make()
    defer {
        try? FileManager.default.removeItem(at: mac.directory)
        try? FileManager.default.removeItem(at: phone.directory)
    }
    try await mac.seed(3)
    var cursor = try await sync(mac.repository, to: phone.repository, after: 0)
    let model = mac.model()
    await model.start()
    var graded: [UUID] = []
    for _ in 0..<3 {
        graded.append(try #require(model.currentCard?.id))
        model.revealAnswer()
        await model.grade(.easy)
    }
    cursor = try await sync(mac.repository, to: phone.repository, after: cursor)
    for id in graded { #expect(try await phone.memory(of: id).phase == .review) }

    await model.undoLastGrade()
    await model.undoLastGrade()
    #expect(model.error == nil)
    _ = try await sync(mac.repository, to: phone.repository, after: cursor)

    #expect(try await phone.memory(of: graded[0]).phase == .review)
    #expect(try await phone.memory(of: graded[1]).phase == .new)
    #expect(try await phone.memory(of: graded[2]).phase == .new)
    #expect(try await phone.repository.dueCount(scope: .allDecks, asOf: .now) == 2)
}

@Test @MainActor func gradeSupersededByAnotherDeviceCannotBeUndone() async throws {
    let mac = try await RecoveryLibrary.make(), phone = try await RecoveryLibrary.make()
    defer {
        try? FileManager.default.removeItem(at: mac.directory)
        try? FileManager.default.removeItem(at: phone.directory)
    }
    try await mac.seed(2)
    let toPhone = try await sync(mac.repository, to: phone.repository, after: 0)
    let model = mac.model()
    await model.start()
    model.revealAnswer()
    await model.grade(.good)
    let card = try #require(model.pendingGradeUndo?.reviewedCardID)
    _ = try await sync(mac.repository, to: phone.repository, after: toPhone)

    // The phone reviews the same card again, and that review arrives here.
    _ = try await phone.repository.submitReview(cardID: card, rating: .easy, asOf: .now.addingTimeInterval(60),
                                                durationMilliseconds: 1)
    _ = try await sync(phone.repository, to: mac.repository, after: 0)
    let phoneMemory = try await mac.memory(of: card)

    await model.undoLastGrade()
    #expect(model.error?.title == "Could Not Undo Grade")
    #expect(!model.canUndo)
    #expect(try await mac.memory(of: card) == phoneMemory)
}

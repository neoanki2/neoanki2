import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Testing

private func recoveryCard(_ question: String, phase: Phase = .review) -> DueCard {
    let type = BuiltInItemTypes.basic
    let item = Item(itemTypeID: type.id, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(question)),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ])
    let template = type.templates[0]
    var card = Card(itemID: item.id, templateID: template.id, skill: template.skill)
    card.memory = MemoryState(stability: 1, phase: phase)
    return DueCard(card: card, item: item, itemType: type, template: template)
}

private func withMemory(_ card: DueCard, _ memory: MemoryState) -> DueCard {
    var copy = card
    copy.card.memory = memory
    return copy
}

private func snapshot(of state: NeoAnkiApplication.StudySessionState, libraryID: UUID = UUID(), savedAt: Date = .now) -> StudySessionSnapshot {
    let entries = state.snapshotEntries()
    return StudySessionSnapshot(
        libraryID: libraryID, scope: .allDecks, title: "All Decks", startedAt: savedAt, savedAt: savedAt,
        remaining: entries.remaining, repairs: entries.repairs, undoStack: state.undoStack,
        reviewedCount: state.reviewedCount, completedSubmissionCount: state.completedSubmissionCount,
        reviewedCardIDs: Array(state.reviewedCardIDs), reviewedItemIDs: Array(state.reviewedItemIDs))
}

@Suite struct StudyUndoStackTests {
    @Test func gradesUndoInReverseOrderBackToTheFirstCard() throws {
        let cards = (0..<3).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        for card in cards {
            state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: card, rating: .good)
        }
        #expect(state.undoStack.count == 3)
        #expect(state.currentCard == nil)

        for expected in cards.reversed() {
            let undo = try #require(state.pendingGradeUndo)
            #expect(undo.reviewedCardID == expected.id)
            state.undoGrade(undo)
            #expect(state.currentCard?.id == expected.id)
        }
        #expect(state.undoStack.isEmpty)
        #expect(state.index == 0 && state.reviewedCount == 0)
        #expect(state.reviewedCardIDs.isEmpty && state.reviewedItemIDs.isEmpty)
    }

    @Test func onlyTheNewestGradeCanBeUndone() throws {
        let cards = (0..<2).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        for card in cards {
            state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: card, rating: .good)
        }
        let older = state.undoStack[0]
        state.undoGrade(older)
        #expect(state.undoStack.count == 2)
        #expect(state.index == 2)
    }

    @Test func savedResponseIsAnUndoBarrier() throws {
        let cards = (0..<2).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: cards[0], rating: .good)
        state.recordSubmission(for: cards[1])
        #expect(state.undoStack.isEmpty)
    }

    @Test func historyIsBoundedAndKeepsTheNewestGrades() throws {
        let count = NeoAnkiApplication.StudySessionState.maximumUndoDepth + 3
        let cards = (0..<count).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        for card in cards {
            state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: card, rating: .good)
        }
        #expect(state.undoStack.count == NeoAnkiApplication.StudySessionState.maximumUndoDepth)
        #expect(state.undoStack.first?.reviewedCardID == cards[3].id)
        #expect(state.undoStack.last?.reviewedCardID == cards.last?.id)
    }

    @Test func retiredCardEndsTheHistoryAtThatGrade() throws {
        let cards = (0..<3).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards + [recoveryCard("Waiting")])
        for card in cards {
            state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: card, rating: .good)
        }
        // The middle card's item was deleted elsewhere.
        state.reconcile(itemID: cards[1].item.id, snapshot: nil)
        #expect(state.undoStack.map(\.reviewedCardID) == [cards[2].id])
    }

    @Test func gradeRecordsTheAttemptForAGradeChange() throws {
        let card = recoveryCard("Card")
        var state = NeoAnkiApplication.StudySessionState()
        state.load([card])
        let attempt = StudyGradeAttempt(durationMilliseconds: 4_000, promptMilliseconds: 3_000,
                                        answerMilliseconds: 1_000, checkedCorrect: false)
        let memory = MemoryState(stability: 2, phase: .review)
        state.recordGrade(.init(memory: memory, reviewLogID: UUID()), for: card, rating: .hard, attempt: attempt)
        #expect(state.pendingGradeUndo?.attempt == attempt)
        #expect(state.pendingGradeUndo?.memoryAfter == memory)
    }
}

@Suite struct StudySessionRestoreTests {
    @Test func restoresPositionRepeatsAndUndoAgainstLiveCards() throws {
        let cards = (0..<4).map { recoveryCard("Card \($0)", phase: .new) }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        let failed = MemoryState(stability: 0.5, reps: 1, lapses: 0, phase: .learning)
        let passed = MemoryState(stability: 3, reps: 1, phase: .review)
        state.recordGrade(.init(memory: failed, reviewLogID: UUID()), for: cards[0], rating: .again)
        state.recordGrade(.init(memory: passed, reviewLogID: UUID()), for: cards[1], rating: .good)
        let saved = snapshot(of: state)

        // The library now returns the two untouched cards as due and the two
        // graded cards only through individual live reads.
        var restored = NeoAnkiApplication.StudySessionState()
        let result = restored.restore(saved, due: [cards[3], cards[2]],
            hydrated: [cards[0].id: withMemory(cards[0], failed), cards[1].id: withMemory(cards[1], passed)])

        #expect(result == .init(droppedCardCount: 0, droppedUndoCount: 0))
        #expect(restored.currentCard?.id == cards[2].id)
        #expect(restored.queue.dropFirst(restored.index).map(\.id) == [cards[2].id, cards[3].id])
        #expect(restored.remainingCount == 3)
        #expect(restored.reviewedCount == 2)
        #expect(restored.undoStack.map(\.reviewedCardID) == [cards[0].id, cards[1].id])

        // The repeat round still comes after the untouched cards.
        restored.recordGrade(.init(memory: passed, reviewLogID: UUID()), for: cards[2], rating: .good)
        restored.recordGrade(.init(memory: passed, reviewLogID: UUID()), for: cards[3], rating: .good)
        restored.materializeRepairs()
        #expect(restored.currentCard?.id == cards[0].id)
        #expect(restored.currentCard?.card.memory == failed)

        // Undo walks back through restored history.
        for expected in [cards[3], cards[2], cards[1], cards[0]] {
            let undo = try #require(restored.pendingGradeUndo)
            #expect(undo.reviewedCardID == expected.id)
            restored.undoGrade(undo)
            #expect(restored.currentCard?.id == expected.id)
        }
        #expect(restored.reviewedCount == 0)
        #expect(restored.currentCard?.id == cards[0].id)
        #expect(restored.queue.dropFirst(restored.index).map(\.id) == [cards[0].id, cards[1].id, cards[2].id, cards[3].id])
    }

    @Test func cardsReviewedOrDeletedElsewhereDropOutAndNewDueCardsFollow() throws {
        let cards = (0..<4).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(Array(cards.prefix(3)))
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: cards[0], rating: .good)
        let saved = snapshot(of: state)
        let reviewedElsewhere = MemoryState(stability: 9, reps: 4, phase: .review)

        var restored = NeoAnkiApplication.StudySessionState()
        // Card 1 was deleted, card 2 is still due, card 3 became due since.
        // Card 0 was reviewed again on another device, so its grade is stale.
        let result = restored.restore(saved, due: [cards[2], cards[3]],
                                      hydrated: [cards[0].id: withMemory(cards[0], reviewedElsewhere)])
        #expect(result == .init(droppedCardCount: 1, droppedUndoCount: 1))
        #expect(restored.undoStack.isEmpty)
        #expect(restored.queue.map(\.id) == [cards[2].id, cards[3].id])
        #expect(restored.index == 0)
        #expect(restored.reviewedCount == 1)
    }

    @Test func historyStopsAtTheNewestInvalidGrade() throws {
        let cards = (0..<3).map { recoveryCard("Card \($0)") }
        var state = NeoAnkiApplication.StudySessionState()
        state.load(cards)
        let memory = MemoryState(stability: 3, reps: 1, phase: .review)
        for card in cards { state.recordGrade(.init(memory: memory, reviewLogID: UUID()), for: card, rating: .good) }
        let saved = snapshot(of: state)

        var restored = NeoAnkiApplication.StudySessionState()
        // Card 1 was deleted. Card 0 is valid but older than the gap.
        let result = restored.restore(saved, due: [], hydrated: [
            cards[0].id: withMemory(cards[0], memory), cards[2].id: withMemory(cards[2], memory),
        ])
        #expect(result.droppedUndoCount == 2)
        #expect(restored.undoStack.map(\.reviewedCardID) == [cards[2].id])
        #expect(restored.undoStack.first?.previousIndex == 0)
        #expect(restored.index == 1)
        let undo = try #require(restored.pendingGradeUndo)
        restored.undoGrade(undo)
        #expect(restored.currentCard?.id == cards[2].id)
        #expect(restored.reviewedCount == 2)
    }

    @Test func repeatsWhoseSourceIsNotQueuedStillMaterialize() throws {
        let failedCard = recoveryCard("Failed")
        let other = recoveryCard("Other")
        let failed = MemoryState(stability: 0.4, reps: 1, phase: .relearning)
        let saved = StudySessionSnapshot(
            libraryID: UUID(), scope: .allDecks, title: "All", startedAt: .now, savedAt: .now,
            remaining: [.init(cardID: other.id, itemID: other.item.id)],
            repairs: [.init(cardID: failedCard.id, itemID: failedCard.item.id)], undoStack: [],
            reviewedCount: 1, completedSubmissionCount: 0, reviewedCardIDs: [failedCard.id],
            reviewedItemIDs: [failedCard.item.id])
        var restored = NeoAnkiApplication.StudySessionState()
        restored.restore(saved, due: [other], hydrated: [failedCard.id: withMemory(failedCard, failed)])
        #expect(restored.currentCard?.id == other.id)
        #expect(restored.remainingCount == 2)
        restored.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: other, rating: .good)
        restored.materializeRepairs()
        #expect(restored.currentCard?.id == failedCard.id)
    }

    @Test func repeatAlreadyGraduatedElsewhereIsDropped() throws {
        let failedCard = recoveryCard("Failed")
        let saved = StudySessionSnapshot(
            libraryID: UUID(), scope: .allDecks, title: "All", startedAt: .now, savedAt: .now,
            remaining: [], repairs: [.init(cardID: failedCard.id, itemID: failedCard.item.id)], undoStack: [],
            reviewedCount: 1, completedSubmissionCount: 0, reviewedCardIDs: [failedCard.id],
            reviewedItemIDs: [failedCard.item.id])
        var restored = NeoAnkiApplication.StudySessionState()
        let result = restored.restore(saved, due: [], hydrated: [
            failedCard.id: withMemory(failedCard, MemoryState(stability: 5, reps: 2, phase: .review)),
        ])
        #expect(result.droppedCardCount == 1)
        #expect(!restored.hasPendingRepairs)
        #expect(restored.remainingCount == 0)
    }

    @Test func hydrationCoversUndoAndRepeatsButNotDueCards() {
        let a = recoveryCard("A"), b = recoveryCard("B"), c = recoveryCard("C")
        var state = NeoAnkiApplication.StudySessionState()
        state.load([a, b, c])
        state.recordGrade(.init(memory: .init(phase: .learning), reviewLogID: UUID()), for: a, rating: .again)
        let saved = snapshot(of: state)
        #expect(saved.entriesRequiringHydration(dueCardIDs: [b.id, c.id]).map(\.cardID) == [a.id])
        #expect(saved.entriesRequiringHydration(dueCardIDs: [a.id, b.id, c.id]).isEmpty)
    }
}

@Suite struct StudySessionSnapshotValidityTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ hour: Int, day: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    @Test func sameStudyDayIsValidAcrossCalendarMidnight() {
        let library = UUID()
        var saved = StudySessionSnapshot(libraryID: library, scope: .allDecks, title: "", startedAt: date(23),
            savedAt: date(23), remaining: [], repairs: [], undoStack: [], reviewedCount: 1,
            completedSubmissionCount: 0, reviewedCardIDs: [], reviewedItemIDs: [])
        #expect(saved.validity(libraryID: library, now: date(2, day: 11), rolloverMinutes: 240, calendar: calendar) == .valid)
        #expect(saved.validity(libraryID: library, now: date(5, day: 11), rolloverMinutes: 240, calendar: calendar) == .otherStudyDay)
        #expect(saved.validity(libraryID: UUID(), now: date(23), rolloverMinutes: 240, calendar: calendar) == .otherLibrary)
        saved.savedAt = date(5)
        #expect(saved.validity(libraryID: library, now: date(6, day: 12), rolloverMinutes: 0, calendar: calendar) == .expired)
        saved.version = 99
        #expect(saved.validity(libraryID: library, now: date(6), rolloverMinutes: 240, calendar: calendar) == .unsupportedVersion)
    }

    @Test func storeRoundTripsAndClearsSessionAndDraft() throws {
        let directory = TestTemporaryDirectory.url.appendingPathComponent("study-snapshot-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StudySessionSnapshotStore(directory: directory)
        let card = recoveryCard("Card")
        var state = NeoAnkiApplication.StudySessionState()
        state.load([card, recoveryCard("Next")])
        state.recordGrade(.init(memory: .init(stability: 1.234567, phase: .review), reviewLogID: UUID()), for: card,
                          rating: .hard, attempt: .init(durationMilliseconds: 10, checkedCorrect: true))
        let saved = snapshot(of: state)
        store.save(saved)
        let draft = StudySessionDraft(cardID: card.id, typedAnswer: "hola", exerciseTargets: [1: "x"],
                                      isAnswerRevealed: true, evaluation: .incorrect)
        store.saveDraft(draft)
        #expect(store.load() == saved)
        #expect(store.loadDraft() == draft)
        store.saveDraft(nil)
        #expect(store.loadDraft() == nil)
        store.clear()
        #expect(store.load() == nil)
    }
}

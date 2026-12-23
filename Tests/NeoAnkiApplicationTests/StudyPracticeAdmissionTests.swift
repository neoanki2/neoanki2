import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

private func card(_ question: String, phase: Phase = .new) -> DueCard {
    let type = BuiltInItemTypes.basic
    let item = Item(itemTypeID: type.id, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(question)),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
    ])
    let template = type.templates[0]
    var card = Card(itemID: item.id, templateID: template.id, skill: template.skill)
    card.memory.phase = phase
    return DueCard(card: card, item: item, itemType: type, template: template)
}

@Suite struct StudyPracticeAdmissionTests {
    @Test func unlockedCardEntersBeforeWaitingNewCardsAndAfterDueReviews() throws {
        let graded = card("60 BPM"), review = card("Review", phase: .review), waitingNew = card("Other new")
        var state = StudySessionState()
        state.load([graded, review, waitingNew])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .easy)

        let successor = card("63 BPM")
        state.admitUnlockedCards([successor])

        #expect(state.queue.map(\.id) == [graded.id, review.id, successor.id, waitingNew.id])
        #expect(state.pendingGradeUndo?.admittedCardIDs == [successor.id])
        #expect(state.remainingCount == 3)
    }

    @Test func unlockedCardJoinsTheEndOfThePassBeforeTheRepairRound() throws {
        let failed = card("Failed", phase: .review), graded = card("60 BPM")
        var state = StudySessionState()
        state.load([failed, graded])
        state.recordGrade(.init(memory: .init(phase: .relearning), reviewLogID: UUID()), for: failed, rating: .again)
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .easy)

        let successor = card("63 BPM")
        state.admitUnlockedCards([successor])

        // Repairs still materialize only after the untouched pass, now including the successor.
        #expect(state.currentCard?.id == successor.id)
        #expect(state.hasPendingRepairs)
        #expect(state.remainingCount == 2)
    }

    @Test func undoOfTheUnlockingGradeRelocksTheAdmittedCard() throws {
        let graded = card("60 BPM"), waitingNew = card("Other new")
        var state = StudySessionState()
        state.load([graded, waitingNew])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .easy)
        let successor = card("63 BPM")
        state.admitUnlockedCards([successor])
        let undo = try #require(state.pendingGradeUndo)

        state.undoGrade(undo)

        #expect(state.currentCard?.id == graded.id)
        #expect(state.queue.map(\.id) == [graded.id, waitingNew.id])
    }

    @Test func admissionNeverDuplicatesAWaitingOrReviewedCard() throws {
        let graded = card("60 BPM"), waiting = card("63 BPM")
        var state = StudySessionState()
        state.load([graded, waiting])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .easy)

        state.admitUnlockedCards([waiting, graded])

        #expect(state.queue.map(\.id) == [graded.id, waiting.id])
        #expect(state.pendingGradeUndo?.admittedCardIDs == nil)
    }

    @Test func admissionSurvivesTheSavedSessionEncoding() throws {
        let graded = card("60 BPM")
        var state = StudySessionState()
        state.load([graded])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .easy)
        let successor = card("63 BPM")
        state.admitUnlockedCards([successor])
        let undo = try #require(state.pendingGradeUndo)

        let decoded = try JSONDecoder().decode(StudyGradeUndo.self, from: JSONEncoder().encode(undo))
        #expect(decoded.admittedCardIDs == [successor.id])
        // Undo entries saved before admissions existed still decode.
        var legacy = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(undo)) as? [String: Any])
        legacy.removeValue(forKey: "admittedCardIDs")
        let old = try JSONDecoder().decode(StudyGradeUndo.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.admittedCardIDs == nil)
    }

    @Test func reviewsThatComeDueMidSessionJoinBeforeWaitingNewCardsWithoutOwningUndo() throws {
        let failed = card("Failed", phase: .review), waitingReview = card("Review", phase: .review)
        let waitingNew = card("New"), due = card("Came due", phase: .review)
        var state = StudySessionState()
        state.load([failed, waitingReview, waitingNew])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: failed, rating: .good)

        // The graded card's next round counts as newly due; a card still waiting does not.
        state.admitDueCards([due, failed, waitingReview])

        #expect(state.queue.map(\.id) == [failed.id, waitingReview.id, due.id, failed.id, waitingNew.id])
        #expect(state.pendingGradeUndo?.admittedCardIDs == nil)
    }

    @Test func aReviewThatComesDueNeverReplacesTheNewCardOnScreen() throws {
        let graded = card("Graded", phase: .review), onScreen = card("On screen"), later = card("Later new")
        let due = card("Came due", phase: .review)
        var state = StudySessionState()
        state.load([graded, onScreen, later])
        state.recordGrade(.init(memory: .init(phase: .review), reviewLogID: UUID()), for: graded, rating: .good)
        #expect(state.currentCard?.id == onScreen.id)

        state.admitDueCards([due])

        #expect(state.currentCard?.id == onScreen.id)
        #expect(state.queue.map(\.id) == [graded.id, onScreen.id, due.id, later.id])
    }
}

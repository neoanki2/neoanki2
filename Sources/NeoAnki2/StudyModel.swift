import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Observation

/// Mac presentation names over the single native session engine. No queue or
/// review state is mirrored here; Swift Observation follows the nested model.
@MainActor @Observable
final class StudyModel {
    let session: StudyFeatureModel
    /// Set before the session view appears; it then starts Infinite Study.
    var startsInfiniteStudy = false

    init(
        library: any LibraryBrowsing & LibraryStudying & LibraryStudyResponses,
        remainingQueueLoadGate: (@Sendable () async -> Void)? = nil,
        studyAnalytics: StudyAnalytics? = nil
    ) {
        session = StudyFeatureModel(library: library, scope: .allDecks, title: "All Decks",
                                    studyAnalytics: studyAnalytics)
        session.remainingQueueLoadGate = remainingQueueLoadGate
    }

    var canShowAnswer: Bool { session.canShowAnswer }
    var canGrade: Bool { session.canGrade }
    var canSkip: Bool { session.canSkip }
    var supportsRevealWithoutChecking: Bool { session.supportsRevealWithoutChecking }
    var queue: [DueCard] { session.queue }
    var currentCard: DueCard? { session.currentCard }
    var index: Int { session.index }
    var isAnswerRevealed: Bool { session.isAnswerRevealed }
    var isLoading: Bool { session.isLoading }
    var isPreparingQueue: Bool { session.isPreparingQueue }
    var isGrading: Bool { session.isGrading }
    var isCompletingSubmission: Bool { session.isCompletingSubmission }
    var isFinished: Bool { session.isFinished }
    var didFailToLoad: Bool { session.didFailToLoad }
    var dueCheckError: String? { session.dueCheckError?.message }
    var pendingGradeUndo: StudyGradeUndo? { session.pendingGradeUndo }
    var showsUndoBanner: Bool { session.showsUndoBanner }
    var undoableGradeCount: Int { session.undoableGradeCount }
    var canOverrideEvaluation: Bool { session.canOverrideEvaluation }
    var isEvaluationOverridden: Bool { session.isEvaluationOverridden }
    var typedAnswer: String { session.typedAnswer }
    var reviewResponse: String? { session.reviewResponse }
    var answerEvaluation: AnswerEvaluation? { session.answerEvaluation }
    var choiceOptions: [String] { session.choiceOptions }
    var selectedChoice: String? { session.selectedChoice }
    var arrangedItems: [String] { session.arrangedItems }
    var selectedArrangementIndex: Int? { session.selectedArrangementIndex }
    var interactionMessage: String? { session.interactionMessage }
    var reviewedCount: Int { session.reviewedCount }
    var completedSubmissionCount: Int { session.completedSubmissionCount }
    var reviewedCardIDs: Set<UUID> { session.reviewedCardIDs }
    var reviewedItemIDs: Set<UUID> { session.reviewedItemIDs }
    var lastStartTiming: StudySessionStartTiming { session.lastStartTiming }
    var learningTime: LearningTimeTracker { session.learningTime }
    var errorMessage: String? { session.error?.message }
    var scopeLabel: String { session.title }
    var remainingCardCount: Int { session.remainingCount }

    var remainingLabel: String {
        if session.isInfiniteStudy { return StudySessionPresentation.infiniteProgress(slots: session.infiniteSlots) }
        let count = remainingCardCount
        guard count > 0 else { return "" }
        let noun = count == 1 ? "card" : "cards"
        return "\(count) \(noun) remaining"
    }

    var headerLabel: String {
        let title = StudySessionPresentation.modeName(for: session).map { "\($0) · \(scopeLabel)" } ?? scopeLabel
        guard !title.isEmpty else { return remainingLabel }
        guard !remainingLabel.isEmpty else { return title }
        return "\(title) · \(remainingLabel)"
    }

    var canUndoLastGrade: Bool {
        session.canUndo
    }

    func startSession(scope: StudyScope = .allDecks) async {
        await session.begin(scope: scope.filter, title: scope.label, infinite: startsInfiniteStudy)
    }
    func retryLoadingCards() async { await session.retryLoadingCards() }
    func revealAnswer() { session.revealAnswer() }
    func updateTypedAnswer(_ answer: String) { session.updateTypedAnswer(answer) }
    func submitTypedAnswer() { session.submitTypedAnswer() }
    func choose(_ option: String) { session.choose(option) }
    func declineChoice() { session.declineChoice() }
    func selectArrangementItem(at index: Int) { session.selectArrangementItem(at: index) }
    func moveSelectedArrangementItem(by offset: Int) { session.moveSelectedArrangementItem(by: offset) }
    func submitArrangement() { session.submitArrangement() }
    func completeRecording() { session.completeRecording() }
    func performPrimaryAction() { session.performPrimaryAction() }
    func dismissGradeUndo() { session.dismissGradeUndo() }
    func pauseReviewTiming() { session.pauseReviewTiming() }
    func resumeReviewTiming() { session.resumeReviewTiming() }
    func grade(_ rating: ReviewRating) async { await session.grade(rating) }
    func undoLastGrade() async { await session.undoLastGrade() }
    func changeLastGrade(to rating: ReviewRating) async { await session.changeLastGrade(to: rating) }
    func acceptResponseAsCorrect() { session.acceptResponseAsCorrect() }
    func restoreAutomaticEvaluation() { session.restoreAutomaticEvaluation() }
    func reloadCurrentItem() async { await session.reloadCurrentItem() }
    func skipCurrentCard() async { await session.skip() }
    func completeAudioSubmission(_ draft: StudyResponseDraft) async -> Bool {
        await session.completeAudioSubmission(draft)
    }
}

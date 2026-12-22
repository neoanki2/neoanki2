import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// What a study session draws from once its due queue is done: nothing
/// (regular Study), a fixed batch of new cards, or Infinite Study.
public enum StudySessionMode: Sendable, Equatable {
    case regular
    case extra(limit: Int)
    case infinite
}

public struct ExtraStudyStartUnavailable: LocalizedError, Sendable {
    public var errorDescription: String? {
        "This deck’s study availability changed. Check what’s ready on the deck."
    }
}

public struct StudySessionStartTiming: Sendable, Equatable {
    public fileprivate(set) var dueCountSeconds = 0.0
    public fileprivate(set) var itemTypeCheckSeconds = 0.0
    public fileprivate(set) var headFetchSeconds = 0.0
    public fileprivate(set) var headPublicationSeconds = 0.0
    public fileprivate(set) var remainingFetchSeconds = 0.0
    public fileprivate(set) var remainingPublicationSeconds = 0.0
    public fileprivate(set) var firstReadySeconds = 0.0
    public fileprivate(set) var totalSeconds = 0.0
}

public struct StudyCompletion: Sendable, Equatable {
    public let reviews: Int
    public let uniqueCards: Int
    public let uniqueItems: Int
    public let savedSubmissions: Int

    public init(reviews: Int, uniqueCards: Int, uniqueItems: Int, savedSubmissions: Int = 0) {
        self.reviews = reviews
        self.uniqueCards = uniqueCards
        self.uniqueItems = uniqueItems
        self.savedSubmissions = savedSubmissions
    }
}

@MainActor
@Observable
public final class StudyFeatureModel: Identifiable {
    public let id = UUID()
    public private(set) var title: String
    public let mediaStore: MediaStore?
    private let errorMapper: any UserFacingErrorMapping
    private let onMutation: (@MainActor @Sendable () async -> Void)?
    private let clock: @Sendable () -> Date
    @ObservationIgnored private let studyAnalytics: StudyAnalytics?
    private var sessionState = StudySessionState() { didSet { updateLearningTime() } }
    public var queue: [DueCard] { sessionState.queue }
    public var index: Int { sessionState.index }
    public private(set) var isAnswerRevealed = false {
        didSet { if isAnswerRevealed && !oldValue { learningTime.interaction(); answerActiveStart = learningTime.sessionMilliseconds } }
    }
    private var attemptActiveStart: Int64 = 0
    private var answerActiveStart: Int64?
    public private(set) var isLoading = false { didSet { updateLearningTime() } }
    /// The first card is readable while the rest of the exact session queue is
    /// being validated. Persistence and queue mutations remain disabled until
    /// this becomes false.
    public private(set) var isPreparingQueue = false
    public private(set) var isGrading = false { didSet { updateLearningTime() } }
    public private(set) var isCompletingSubmission = false { didSet { updateLearningTime() } }
    public private(set) var error: UserFacingError?
    public private(set) var isFinished = false { didSet { updateLearningTime() } }
    /// Set only when the queue could not be read at all. Without it a failed
    /// load is indistinguishable from an empty one, and a session that never
    /// opened reports itself complete.
    public private(set) var didFailToLoad = false { didSet { updateLearningTime() } }
    public private(set) var dueCheckError: UserFacingError?
    public var pendingGradeUndo: StudyGradeUndo? { sessionState.pendingGradeUndo }
    /// Grades that Undo can still revert, newest last.
    public var undoableGradeCount: Int { sessionState.undoStack.count }
    /// Hides the post-grade banner without discarding undo history; the menu,
    /// toolbar, and Command-Z still reach it.
    public private(set) var isUndoBannerDismissed = false
    /// The learner accepted a response the automatic check marked wrong.
    public private(set) var isEvaluationOverridden = false
    /// What a resumed session could not bring back, for a one-time notice.
    public private(set) var restoreResult: StudySessionRestoreResult?
    public private(set) var typedAnswer = ""
    public private(set) var exerciseTargets: [Int: String] = [:]
    public private(set) var answerEvaluation: AnswerEvaluation?
    public private(set) var choiceOptions: [String] = []
    public private(set) var selectedChoice: String?
    public private(set) var arrangedItems: [String] = []
    public private(set) var selectedArrangementIndex: Int?
    public private(set) var interactionMessage: String?
    /// What the newest grade changed in its practice track, shown briefly
    /// without blocking the next card. Undo of that grade retires it.
    public private(set) var practiceFeedback: StudyPracticeFeedback?

    /// Retain the learner's actual response when the input controls disappear.
    public var reviewResponse: String? {
        guard isAnswerRevealed else { return nil }
        if currentCard?.studyExercise?.mode == .target, !exerciseTargets.isEmpty {
            return exerciseTargets.sorted { $0.key < $1.key }.map { $0.value.isEmpty ? "No word" : $0.value }.joined(separator: " / ")
        }
        switch currentCard?.response {
        case .type:
            if !typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return typedAnswer }
            return currentCard?.typedClozeExercise != nil && answerEvaluation != nil ? "No word" : nil
        case .choose:
            return selectedChoice
        case .arrange:
            guard !arrangedItems.isEmpty else { return nil }
            let reference = currentCard.flatMap { StudyResponseEvaluator.acceptedAnswers(for: $0).first } ?? ""
            let separator = reference.split(whereSeparator: \.isNewline).count > 1 ? "\n"
                : (reference.split(whereSeparator: \.isWhitespace).count > 1 ? " " : "")
            return arrangedItems.joined(separator: separator)
        default:
            return nil
        }
    }
    public var reviewedCount: Int { sessionState.reviewedCount }
    public var completedSubmissionCount: Int { sessionState.completedSubmissionCount }
    public var reviewedCardIDs: Set<UUID> { sessionState.reviewedCardIDs }
    public var reviewedItemIDs: Set<UUID> { sessionState.reviewedItemIDs }
    public private(set) var lastStartTiming = StudySessionStartTiming()

    private let library: any LibraryBrowsing & LibraryStudying & LibraryStudyResponses
    private var extraLibrary: (any LibraryExtraStudying)? { library as? any LibraryExtraStudying }
    private var mode = StudySessionMode.regular
    public var isExtraStudy: Bool { if case .extra = mode { true } else { false } }
    public var isInfiniteStudy: Bool { mode == .infinite }
    /// Infinite Study's unspent slots today, across the library.
    public private(set) var infiniteSlots = 0
    /// Slots one Infinite Study new card costs, read from Settings at each
    /// Extra Study step so a change applies to the running session.
    public private(set) var infiniteSlotPrice = InfiniteStudy.defaultSlotsPerIntroduction
    @ObservationIgnored var readInfiniteSlotPrice: () -> Int = { StudyPreferences.infiniteStudySlotPrice() }
    /// Set while Infinite Study has nothing to show before this time.
    /// Clearing it cancels the pending re-check.
    public private(set) var waitingUntil: Date? {
        didSet { if waitingUntil == nil { waitTask?.cancel() } }
    }
    /// Infinite Study introductions shown this session; each spends slots.
    private var slotIntroductionIDs: Set<UUID> = []
    /// Introductions never come back to back.
    private var lastCardWasIntroduction: Bool {
        index > 0 && queue.indices.contains(index - 1) && slotIntroductionIDs.contains(queue[index - 1].id)
    }
    private var waitTask: Task<Void, Never>?
    private var lastDueRead = Date.distantPast
    private let itemSnapshotReader: (any LibraryStudyItemSnapshotReading)?
    private let practiceProgression: (any LibraryPracticeProgressionReading)?
    /// Repeats only need the newly persisted scheduling state while waiting for
    /// the current pass to finish. Item/type/template content stays canonical
    /// in `queue`, avoiding a second hydrated copy of every failed card.
    public private(set) var sessionScope: DeckScope = .allDecks
    public let learningTime: LearningTimeTracker
    private var reviewTiming = ReviewTimingTracker()
    private var coursePath = CourseStudyPath() { didSet { updateLearningTime() } }
    public private(set) var isCompletingLesson = false { didSet { updateLearningTime() } }
    private var expectedQueueCount = 0
    private var startGeneration: UInt64 = 0
    private var itemReloadGeneration: UInt64 = 0
    private var attemptRevision: UInt64 = 0
    package var remainingQueueLoadGate: (@Sendable () async -> Void)?
    private var snapshotStore: StudySessionSnapshotStore?
    private var didResolveSnapshotStore = false
    private var sessionStartedAt = Date.distantPast
    private var snapshotLibraryID: UUID?
    private var hasSavedSnapshot = false
    private var lastSavedDraft: StudySessionDraft?

    public init(
        library: any LibraryBrowsing & LibraryStudying & LibraryStudyResponses,
        scope: DeckScope,
        title: String,
        mediaStore: MediaStore? = nil,
        itemSnapshotReader: (any LibraryStudyItemSnapshotReading)? = nil,
        practiceProgression: (any LibraryPracticeProgressionReading)? = nil,
        onMutation: (@MainActor @Sendable () async -> Void)? = nil,
        errorMapper: any UserFacingErrorMapping = DefaultUserFacingErrorMapper(),
        clock: @escaping @Sendable () -> Date = { .now },
        studyAnalytics: StudyAnalytics? = nil
    ) {
        self.library = library
        self.itemSnapshotReader = itemSnapshotReader ?? (library as? any LibraryStudyItemSnapshotReading)
        self.practiceProgression = practiceProgression ?? (library as? any LibraryPracticeProgressionReading)
        self.sessionScope = scope
        self.title = title
        self.mediaStore = mediaStore
        self.onMutation = onMutation
        self.errorMapper = errorMapper
        self.clock = clock
        self.studyAnalytics = studyAnalytics
        self.learningTime = LearningTimeTracker(library: library as? any LibraryLearningTime)
    }

    public var completion: StudyCompletion {
        .init(reviews: reviewedCount, uniqueCards: reviewedCardIDs.count,
              uniqueItems: reviewedItemIDs.count, savedSubmissions: completedSubmissionCount)
    }

    public var isComplete: Bool { isFinished && !didFailToLoad && !isLoading && !isPreparingQueue }
    package var nextQueuedCard: DueCard? {
        let next = index + 1
        return queue.indices.contains(next) ? queue[next] : nil
    }

    public var remainingCount: Int { remainingCardCount }
    public var canUndo: Bool {
        pendingGradeUndo != nil && !isLoading && !isGrading && !isCompletingSubmission && !isPreparingQueue
            && !isCompletingLesson
    }
    public var showsUndoBanner: Bool { pendingGradeUndo != nil && !isUndoBannerDismissed }
    /// Only an automatic "wrong" judgment can be overridden; self-graded and
    /// unavailable checks have nothing to correct.
    public var canOverrideEvaluation: Bool {
        isAnswerRevealed && answerEvaluation == .incorrect && !isEvaluationOverridden && canGrade
            && !didDeclineChoice
    }

    /// Native shells share action availability. Platform adapters add only
    /// local restrictions such as an open editor or microphone permission.
    public var canShowAnswer: Bool { currentCard != nil && !isAnswerRevealed && !isLoading && !isFinished }
    public var canGrade: Bool {
        currentCard != nil && isAnswerRevealed && !isLoading && !isGrading
            && !isCompletingSubmission && !isPreparingQueue
    }
    public var canSkip: Bool {
        guard let card = currentCard, !isLoading, !isGrading, !isCompletingSubmission, !isPreparingQueue else { return false }
        return !coursePath.isNewVocabulary(card)
    }
    public var supportsRevealWithoutChecking: Bool {
        switch currentCard?.response {
        case .type, .choose, .arrange, .record: true
        default: false
        }
    }

    public func start() async { await start(scope: sessionScope, title: title, mode: mode) }

    public func extraStudyAvailability() async throws -> Int {
        guard isComplete, !isExtraStudy else { return 0 }
        return try await extraLibrary?.availableExtraStudyCardCount(scope: sessionScope, asOf: clock()) ?? 0
    }

    public func startExtraStudy(scope: DeckScope, title: String, limit: Int) async throws {
        await start(scope: scope, title: title, mode: .extra(limit: limit))
        try Task.checkCancellation()
        if let error = error ?? dueCheckError { throw error }
        guard !isFinished else {
            throw ExtraStudyStartUnavailable()
        }
    }
    public func skip() async { await skipCurrentCard() }
    public func dismissError() { error = nil }

    /// Whether the card belongs to a course that plays its clips in sequence.
    public func playsSequentialRevealAudio(_ card: DueCard) -> Bool { coursePath.playsSequentialAudio(card) }

    public var currentLesson: StudyCourseLesson? {
        guard !isFinished, !isLoading else { return nil }
        return nextLesson
    }

    private var nextLesson: StudyCourseLesson? {
        if isExtraStudy, sessionState.currentCard == nil { return nil }
        return coursePath.nextLesson(before: sessionState.currentCard, in: sessionScope)
    }

    public func retryLoadingCards() async {
        guard !isLoading, !isGrading, !isCompletingSubmission, !isCompletingLesson else { return }
        if dueCheckError != nil {
            dueCheckError = nil
            await advanceSession()
        } else if didFailToLoad {
            if mode == .regular { await continueOrStart(scope: sessionScope, title: title) } else { await start() }
        }
    }

    public var currentCard: DueCard? {
        guard !isFinished, currentLesson == nil else { return nil }
        return sessionState.currentCard
    }

    public func loadLesson(_ id: UUID) async throws -> StudyLessonContent {
        guard let record = try await library.item(id: id) else { throw DatabaseError.itemNotFound(id) }
        return try StudyLessonContent(item: record.item, type: record.itemType)
    }

    public func completeLesson(_ id: UUID) async {
        guard currentLesson?.id == id, !isCompletingLesson, !isPreparingQueue, !isGrading,
              let courses = library as? any LibraryCourseStudying else { return }
        let generation = startGeneration
        isCompletingLesson = true
        defer { isCompletingLesson = false }
        do {
            try await courses.markStudyCourseLessonRead(id, asOf: clock())
            guard generation == startGeneration else { return }
            coursePath.markRead(id)
            error = nil
            defer { Task { await persistSnapshot() } }
            if isExtraStudy {
                await advanceSession()
                return
            }
            if sessionState.currentCard == nil, nextLesson == nil {
                await checkForMoreDueCards()
                return
            }
            prepareCurrentInteraction()
            resetAttemptTiming()
        } catch {
            self.error = errorMapper.map(error)
        }
    }

    public var remainingCardCount: Int {
        guard !isFinished else { return 0 }
        if isPreparingQueue && !isExtraStudy {
            return expectedQueueCount
        }
        guard queue.indices.contains(index) else { return 0 }

        // A failed card waits once in the next repair round while untouched
        // cards remain once in the current queue. Counting both pending groups
        // keeps Again stable without rescanning a potentially large session.
        return sessionState.remainingCount
    }

    public func start(scope: DeckScope, title: String) async {
        await start(scope: scope, title: title, mode: .regular)
    }

    /// Due cards first, then Extra Study for as long as the learner stays.
    public func startInfiniteStudy(scope: DeckScope, title: String) async {
        await start(scope: scope, title: title, mode: .infinite)
    }

    /// Opens study from a library: Infinite Study, or the regular session the
    /// learner left off in this scope. A view reappearing mid-session keeps a
    /// running Infinite Study session.
    public func begin(scope: DeckScope, title: String, infinite: Bool) async {
        guard infinite else { return await continueOrStart(scope: scope, title: title) }
        guard !isInfiniteStudy || sessionScope != scope || didFailToLoad else { return }
        await startInfiniteStudy(scope: scope, title: title)
    }

    private func start(scope: DeckScope, title: String, mode: StudySessionMode) async {
        await load(scope: scope, title: title, mode: mode)
        // Infinite Study never finishes: an empty due queue goes on to Extra Study.
        if isInfiniteStudy, isFinished, !didFailToLoad {
            isFinished = false
            await checkForMoreDueCards()
        }
    }

    private func load(scope: DeckScope, title: String, mode: StudySessionMode) async {
        let start = ContinuousClock.now
        guard !isGrading, !isCompletingSubmission, !isCompletingLesson else { return }
        let sessionNow = clock()
        var timing = StudySessionStartTiming()
        startGeneration &+= 1
        let generation = startGeneration
        lastStartTiming = timing
        resetForNewSession(scope: scope, title: title, mode: mode, startedAt: sessionNow)
        if mode == .regular, !didResolveSnapshotStore || (snapshotStore != nil && snapshotLibraryID == nil) {
            // Known before the first answer, so a draft can be saved synchronously.
            await resolveSnapshotStore()
            if snapshotStore != nil, snapshotLibraryID == nil { snapshotLibraryID = try? await library.libraryID() }
            guard startIsCurrent(generation) else { return }
        }

        do {
            if case let .extra(extraCardLimit) = mode {
                if let courses = library as? any LibraryCourseStudying {
                    let lessons = try await courses.studyCourseLessons(in: scope)
                    guard startIsCurrent(generation) else { return }
                    coursePath = CourseStudyPath(lessons: lessons)
                }
                let cards: [DueCard]
                if coursePath.nextLesson(before: nil, in: scope) != nil {
                    cards = []
                } else {
                    cards = try await extraLibrary?.extraStudyCards(scope: scope, asOf: clock(), limit: extraCardLimit) ?? []
                }
                guard startIsCurrent(generation) else { return }
                sessionState.load(cards)
                await advanceSession()
                guard startIsCurrent(generation) else { return }
                isLoading = false
                timing.firstReadySeconds = start.elapsedSeconds
                timing.totalSeconds = timing.firstReadySeconds
                lastStartTiming = timing
                return
            }

            let countStart = ContinuousClock.now
            let dueCount = try await library.dueCount(
                scope: scope,
                asOf: sessionNow
            )
            timing.dueCountSeconds = countStart.elapsedSeconds
            guard startIsCurrent(generation) else { return }

            if let courses = library as? any LibraryCourseStudying {
                let lessons = try await courses.studyCourseLessons(in: scope)
                guard startIsCurrent(generation) else { return }
                coursePath = CourseStudyPath(lessons: lessons)
            }

            if dueCount == 0 {
                let publicationStart = ContinuousClock.now
                sessionState.load([])
                isFinished = nextLesson == nil
                isLoading = false
                prepareCurrentInteraction()
                updateLearningTime()
                timing.remainingPublicationSeconds = publicationStart.elapsedSeconds
                timing.firstReadySeconds = start.elapsedSeconds
                timing.totalSeconds = timing.firstReadySeconds
                lastStartTiming = timing
                return
            }

            let itemTypeStart = ContinuousClock.now
            let itemTypes = try await library.loadItemTypes()
            timing.itemTypeCheckSeconds = itemTypeStart.elapsedSeconds
            guard startIsCurrent(generation) else { return }

            let headStart = ContinuousClock.now
            let prepared: (cards: [DueCard], isComplete: Bool)
            if let preparer = library as? any LibraryStudyQueuePreparing, remainingQueueLoadGate == nil {
                prepared = try await preparer.prepareStudyQueue(scope: scope, asOf: sessionNow)
            } else {
                prepared = (try await library.dueCards(scope: scope, asOf: sessionNow, limit: 1), false)
            }
            timing.headFetchSeconds = headStart.elapsedSeconds
            guard startIsCurrent(generation) else { return }

            if prepared.isComplete {
                let publicationStart = ContinuousClock.now
                sessionState.load(prepared.cards)
                isFinished = prepared.cards.isEmpty && nextLesson == nil
                prepareCurrentInteraction()
                if currentCard != nil { resetAttemptTiming() }
                isLoading = false
                updateLearningTime()
                timing.headPublicationSeconds = publicationStart.elapsedSeconds
                timing.firstReadySeconds = start.elapsedSeconds
                timing.totalSeconds = timing.firstReadySeconds
                lastStartTiming = timing
                return
            }

            // A corrupt definition can make the database's raw due count differ
            // from the renderable queue. Keep the original all-or-failure load
            // behavior for those libraries instead of publishing an inexact
            // progress total.
            guard itemTypes.corruptions.isEmpty, let firstCard = prepared.cards.first else {
                try await loadCompleteQueue(
                    scope: scope,
                    asOf: sessionNow,
                    generation: generation,
                    start: start,
                    timing: &timing
                )
                return
            }

            let headPublicationStart = ContinuousClock.now
            sessionState.load([firstCard])
            expectedQueueCount = dueCount
            isFinished = false
            isPreparingQueue = true
            prepareCurrentInteraction()
            resetAttemptTiming()
            isLoading = false
            updateLearningTime()
            timing.headPublicationSeconds = headPublicationStart.elapsedSeconds
            timing.firstReadySeconds = start.elapsedSeconds
            lastStartTiming = timing

            if let remainingQueueLoadGate {
                await remainingQueueLoadGate()
                guard startIsCurrent(generation) else { return }
            }

            let remainingFetchStart = ContinuousClock.now
            let completeQueue = try await library.dueCards(
                scope: scope,
                asOf: sessionNow
            )
            timing.remainingFetchSeconds = remainingFetchStart.elapsedSeconds
            guard startIsCurrent(generation) else { return }

            let remainingPublicationStart = ContinuousClock.now
            // Keep the already-rendered copy: it may hold local interaction
            // state or an edit reload. The complete read supplies every
            // remaining card in its original database order.
            sessionState.appendRemaining(completeQueue, excluding: firstCard.id)
            expectedQueueCount = 0
            isPreparingQueue = false
            isLoading = false
            isFinished = false
            timing.remainingPublicationSeconds = remainingPublicationStart.elapsedSeconds
            timing.totalSeconds = start.elapsedSeconds
            lastStartTiming = timing
        } catch {
            guard startIsCurrent(generation) else { return }
            self.error = errorMapper.map(error)
            sessionState.load([])
            expectedQueueCount = 0
            isPreparingQueue = false
            isFinished = true
            didFailToLoad = true
            isLoading = false
            timing.totalSeconds = start.elapsedSeconds
            if timing.firstReadySeconds == 0 {
                timing.firstReadySeconds = timing.totalSeconds
            }
            lastStartTiming = timing
        }
    }

    public func revealAnswer() {
        learningTime.interaction()
        guard currentCard != nil else { return }
        isAnswerRevealed = true
        persistDraft()
    }

    public func updateTypedAnswer(_ answer: String) {
        learningTime.interaction()
        guard !isAnswerRevealed else { return }
        typedAnswer = answer
        answerEvaluation = nil
        interactionMessage = nil
        persistDraft()
    }

    public func updateExerciseTarget(_ index: Int, value: String?) {
        guard !isAnswerRevealed, let exercise = currentCard?.studyExercise,
              exercise.mode == .target, exercise.targets.indices.contains(index) else { return }
        if value == "", !exercise.targets[index].allowsOmission { return }
        learningTime.interaction()
        exerciseTargets[index] = value
        interactionMessage = nil
        persistDraft()
    }

    public func submitTypedAnswer() {
        if !isAnswerRevealed, let exercise = currentCard?.standaloneStudyExercise, exercise.mode != .choose {
            let response: [String]
            if exercise.mode == .target {
                if exercise.usesBlankSubmissionForOmission,
                   exerciseTargets[0, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    learningTime.interaction()
                    exerciseTargets[0] = ""
                }
                response = exercise.targets.indices.compactMap { exerciseTargets[$0] }
                // An omission is stored as an empty string. Unanswered gaps have no value.
                guard response.contains(where: { $0.isEmpty || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    revealAnswer()
                    return
                }
                guard response.count == exercise.targets.count,
                      response.allSatisfy({ $0.isEmpty || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                else {
                    interactionMessage = "Answer each target."
                    return
                }
            } else {
                guard !typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    revealAnswer()
                    return
                }
                response = [typedAnswer]
            }
            answerEvaluation = exercise.accepts(response) ? .correct : .incorrect
            interactionMessage = nil
            isAnswerRevealed = true
            persistDraft()
            return
        }
        guard let card = currentCard, !isAnswerRevealed,
              card.response == .type else { return }
        let evaluation = StudyResponseEvaluator.evaluate(typedAnswer, for: card)
        if evaluation == .unavailable {
            recoverFromMissingAnswer()
            return
        }
        guard card.typedClozeExercise?.usesBlankSubmissionForOmission == true
                || !typedAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            revealAnswer()
            return
        }
        answerEvaluation = evaluation
        isAnswerRevealed = true
        persistDraft()
    }

    /// Every multiple-choice card answers in one step: choosing an option
    /// checks it and reveals the answer. The learner still chooses the grade.
    public func choose(_ option: String) {
        learningTime.interaction()
        guard let card = currentCard, !isAnswerRevealed,
              let index = choiceOptions.firstIndex(of: option) else { return }
        if card.standaloneStudyExercise != nil, let exercise = card.studyExercise,
           exercise.options.indices.contains(index) {
            answerEvaluation = exercise.options[index].id == exercise.correctOptionID ? .correct : .incorrect
        } else {
            answerEvaluation = StudyResponseEvaluator.evaluate(option, for: card)
        }
        selectedChoice = option
        interactionMessage = nil
        isAnswerRevealed = true
        persistDraft()
    }

    /// "I don't know": reveal the answer without a response. The check
    /// counts as missed, and there is no response for "I was right" to accept.
    public func declineChoice() {
        learningTime.interaction()
        guard currentCard != nil, !isAnswerRevealed, !choiceOptions.isEmpty else { return }
        selectedChoice = nil
        answerEvaluation = .incorrect
        interactionMessage = nil
        isAnswerRevealed = true
        persistDraft()
    }

    /// The revealed card was answered with "I don't know".
    public var didDeclineChoice: Bool {
        isAnswerRevealed && !choiceOptions.isEmpty && selectedChoice == nil && answerEvaluation == .incorrect
    }

    /// How the choices are laid out; see `StudyChoiceArrangement`.
    public var choiceArrangement: StudyChoiceArrangement { StudyChoiceArrangement(labels: choiceOptions) }

    public func selectArrangementItem(at index: Int) {
        learningTime.interaction()
        guard arrangedItems.indices.contains(index), !isAnswerRevealed else { return }
        selectedArrangementIndex = index
        interactionMessage = nil
    }

    public func moveSelectedArrangementItem(by offset: Int) {
        learningTime.interaction()
        guard let selectedArrangementIndex else {
            interactionMessage = "Select an item before moving it."
            return
        }
        let destination = selectedArrangementIndex + offset
        guard arrangedItems.indices.contains(destination), !isAnswerRevealed else { return }
        arrangedItems.swapAt(selectedArrangementIndex, destination)
        self.selectedArrangementIndex = destination
        answerEvaluation = nil
        persistDraft()
    }

    public func submitArrangement() {
        guard let card = currentCard, card.response == .arrange else { return }
        guard !arrangedItems.isEmpty else {
            recoverFromMissingAnswer()
            return
        }
        answerEvaluation = StudyResponseEvaluator.isCorrectArrangement(arrangedItems, for: card)
        isAnswerRevealed = true
        persistDraft()
    }

    public func completeRecording() {
        guard let card = currentCard, card.response == .record else { return }
        interactionMessage = if StudyResponseEvaluator.hasReferenceAudio(for: card) {
            "Replay your recording, then play the reference audio below."
        } else {
            "No reference audio is available for this card. Replay your recording and compare it with the written answer."
        }
        isAnswerRevealed = true
    }

    public func performPrimaryAction() {
        learningTime.interaction()
        guard let card = currentCard else { return }
        switch card.response {
        case .onYourOwn:
            revealAnswer()
        case .type:
            submitTypedAnswer()
        case .choose:
            // Options answer directly. Without usable options the card can
            // only be reviewed and self-graded.
            if choiceOptions.isEmpty { recoverFromMissingAnswer() }
        case .record:
            completeRecording()
        case .arrange:
            submitArrangement()
        case .audioSubmission:
            break
        }
    }

    public func completeAudioSubmission(_ draft: StudyResponseDraft) async -> Bool {
        guard !isCompletingSubmission, !isGrading, !isLoading, !isPreparingQueue,
              let card = currentCard,
              card.id == draft.cardID,
              card.response == .audioSubmission
        else { return false }
        isCompletingSubmission = true
        defer { isCompletingSubmission = false }
        error = nil
        do {
            let context=StatisticsReviewContext(sessionID:learningTime.sessionID,deviceID:learningTime.deviceID,promptMilliseconds:max(0,learningTime.sessionMilliseconds-attemptActiveStart),answerMilliseconds:0)
            _ = try await StatisticsCapture.$context.withValue(context) {
                if let extraLibrary, isExtraIntroduction(card) {
                    return try await extraLibrary.completeExtraStudyAudioSubmission(draft, scope: sessionScope, asOf: clock())
                }
                return try await library.completeAudioSubmission(draft, submittedAt: clock())
            }
            sessionState.recordSubmission(for: card)
            isAnswerRevealed = false
            await admitNewlyDueCards()
            await advanceSession()
            await persistSnapshot()
            await onMutation?()
            return true
        } catch is ExtraStudyCardUnavailable {
            await discardMissingCurrentCard(card.id)
            return false
        } catch {
            self.error = errorMapper.map(error)
            return false
        }
    }

    private func resetAttemptTiming() {
        attemptRevision &+= 1
        reviewTiming.reset()
        attemptActiveStart = learningTime.sessionMilliseconds
        answerActiveStart = nil
    }

    public func grade(_ rating: ReviewRating) async {
        await grade(rating, replacing: nil)
    }

    /// `original` re-records a changed grade with the attempt it replaces.
    private func grade(_ rating: ReviewRating, replacing original: StudyGradeAttempt?) async {
        learningTime.interaction()
        guard !isGrading, !isCompletingSubmission, !isLoading, !isPreparingQueue else { return }
        error = nil
        guard let card = currentCard else { return }

        isGrading = true
        defer { isGrading = false }

        let now = clock()
        let practiceBefore = await practiceState(before: card)

        do {
            let activeEnd = learningTime.sessionMilliseconds
            let answerStart = answerActiveStart ?? activeEnd
            let attempt = original ?? StudyGradeAttempt(
                durationMilliseconds: reviewTiming.elapsedMilliseconds(),
                promptMilliseconds: max(0, answerStart - attemptActiveStart),
                answerMilliseconds: max(0, activeEnd - answerStart),
                // An accepted override counts as a correct check.
                checkedCorrect: answerEvaluation == .unavailable || answerEvaluation == nil ? nil : answerEvaluation == .correct)
            let context = StatisticsReviewContext(sessionID: learningTime.sessionID, deviceID: learningTime.deviceID,
                promptMilliseconds: attempt.promptMilliseconds, answerMilliseconds: attempt.answerMilliseconds,
                checkedCorrect: attempt.checkedCorrect)
            let submission = try await StatisticsCapture.$context.withValue(context) {
                let duration = attempt.durationMilliseconds
                if let extraLibrary, isExtraIntroduction(card) {
                    return try await extraLibrary.submitExtraStudyReview(
                        cardID: card.id, scope: sessionScope, rating: rating, asOf: now,
                        durationMilliseconds: duration, slotPrice: isInfiniteStudy ? infiniteSlotPrice : nil)
                }
                return try await library.submitReview(cardID: card.id, rating: rating,
                                                      asOf: now, durationMilliseconds: duration)
            }
            if original == nil { studyAnalytics?.recordCompletedReview() }
            coursePath.updateIntroductions(for: card, change: 1)
            sessionState.recordGrade(submission, for: card, rating: rating, attempt: attempt)
            practiceFeedback = nil
            if let practiceBefore {
                await reportPracticeProgress(before: practiceBefore, card: card, reviewLogID: submission.reviewLogID)
            }
            isUndoBannerDismissed = false
            isAnswerRevealed = false
            await admitNewlyDueCards()
            await advanceSession()
            await persistSnapshot()
            await onMutation?()
        } catch DatabaseError.cardNotFound(_) {
            await discardMissingCurrentCard(card.id)
        } catch is ExtraStudyCardUnavailable {
            await discardMissingCurrentCard(card.id)
        } catch {
            self.error = errorMapper.map(error)
        }
    }

    public func undoLastGrade() async {
        learningTime.interaction()
        guard !isGrading, !isCompletingSubmission, !isLoading, !isPreparingQueue else { return }
        guard !isCompletingLesson, let undo = pendingGradeUndo else { return }

        isGrading = true
        defer { isGrading = false }

        do {
            do {
                try await library.revertReview(id: undo.reviewLogID, asOf: clock())
            } catch DatabaseError.reviewLogNotFound(_), DatabaseError.cardNotFound(_) {
                // Another device reviewed, undid, or deleted this card after
                // the grade. Its ordered history can no longer be reverted.
                sessionState.clearUndoHistory()
                error = UserFacingError(title: "Could Not Undo Grade",
                    message: "This card was reviewed or changed on another device, so its grade can no longer be undone.")
                await persistSnapshot()
                return
            }
            sessionState.undoGrade(undo)
            waitingUntil = nil
            practiceFeedback = nil
            if let card = sessionState.currentCard { coursePath.updateIntroductions(for: card, change: -1) }
            dueCheckError = nil
            isFinished = false
            isAnswerRevealed = true
            prepareCurrentInteraction()
            resetAttemptTiming()
            isAnswerRevealed = true
            if isExtraIntroduction(sessionState.currentCard) {
                await advanceSession()
                if sessionState.currentCard?.id != undo.reviewedCardID { isAnswerRevealed = false }
            }
            isUndoBannerDismissed = false
            await persistSnapshot()
            await onMutation?()
        } catch {
            self.error = errorMapper.map(error)
        }
    }

    /// Reverts the newest grade and records `rating` for the same attempt.
    /// The replacement keeps the original timing and check result. If the
    /// replacement fails to save, the card stays revealed and ungraded.
    public func changeLastGrade(to rating: ReviewRating) async {
        guard canUndo, let undo = pendingGradeUndo, undo.rating != rating else { return }
        await undoLastGrade()
        guard error == nil, pendingGradeUndo != undo, isAnswerRevealed,
              sessionState.currentCard?.id == undo.reviewedCardID else { return }
        await grade(rating, replacing: undo.attempt)
    }

    public func dismissGradeUndo() {
        isUndoBannerDismissed = true
    }

    /// Hides the practice confirmation; `id` guards against hiding a newer one.
    public func dismissPracticeFeedback(_ id: UUID? = nil) {
        guard id == nil || practiceFeedback?.id == id else { return }
        practiceFeedback = nil
    }

    // MARK: - Practice progression

    /// The track state before a grade, read only for setups with a
    /// Progression list. A failed read only costs the confirmation.
    private func practiceState(before card: DueCard) async -> PracticeSetupState? {
        guard card.template.cardCreation?.progression != nil, let practiceProgression else { return nil }
        return try? await practiceProgression.practiceSetupState(forCardID: card.id)
    }

    /// Compares the graded card's track before and after its review, admits
    /// a stage the review unlocked when the scheduler has room for it now,
    /// and words the confirmation.
    private func reportPracticeProgress(before: PracticeSetupState, card: DueCard, reviewLogID: UUID) async {
        guard let practiceProgression,
              let oldTrack = before.track(containing: card.id),
              let after = try? await practiceProgression.practiceSetupState(forCardID: card.id),
              let newTrack = after.track(containing: card.id) else { return }
        let changes = PracticeProgressionChange.changes(from: oldTrack, to: newTrack, gradedCardID: card.id)
        guard !changes.isEmpty else { return }
        let unlocked = changes.flatMap { change -> [Int] in
            switch change {
            case let .unlocked(stage): [stage]
            case let .resumed(stages): stages
            default: []
            }
        }
        var admission: PracticeAdmissionReason?
        let unlockedCards = newTrack.stages.filter { unlocked.contains($0.index) }.flatMap(\.cardIDs)
        if !unlockedCards.isEmpty,
           let reasons = try? await practiceProgression.practiceAdmission(
               cardIDs: unlockedCards, scope: sessionScope, asOf: clock()) {
            // The message speaks for the newest stage; its first card in variation order.
            admission = unlocked.max().flatMap { newest in newTrack.stages.first { $0.index == newest } }?
                .cardIDs.first.flatMap { reasons[$0] }
            let admitted = unlockedCards.filter { reasons[$0] == .availableNow }
            if !admitted.isEmpty, !isExtraStudy {
                let live = await liveCards(for: admitted.map { .init(cardID: $0, itemID: card.item.id) })
                sessionState.admitUnlockedCards(admitted.compactMap { live[$0] }.filter { $0.card.memory.phase == .new })
            }
        }
        let progressionName = card.template.cardCreation?.progression.flatMap { progression in
            card.itemType.lists.first { $0.id == progression.listID }?.name
        } ?? ""
        practiceFeedback = StudyPracticeFeedback.message(
            for: changes, track: newTrack, progressionName: progressionName, admission: admission,
            limit: card.template.cardCreation?.introductionLimit ?? .onePerStudyDay
        ).map { StudyPracticeFeedback(reviewLogID: reviewLogID, message: $0) }
    }

    /// "I was right": accept a response the automatic check marked wrong.
    /// Only this attempt changes. The card's accepted answers are not edited,
    /// the learner still chooses the grade, and statistics count the check as
    /// correct.
    public func acceptResponseAsCorrect() {
        learningTime.interaction()
        guard canOverrideEvaluation else { return }
        answerEvaluation = .correct
        isEvaluationOverridden = true
        persistDraft()
    }

    /// Return to the automatic judgment before grading.
    public func restoreAutomaticEvaluation() {
        guard isEvaluationOverridden, isAnswerRevealed, !isGrading else { return }
        answerEvaluation = .incorrect
        isEvaluationOverridden = false
        persistDraft()
    }

    private func updateLearningTime() {
        learningTime.setBusy(isLoading || isGrading || isCompletingSubmission || isCompletingLesson)
        let card = currentCard
        learningTime.setCard(itemID: currentLesson?.id ?? card?.item.id, cardID: card?.id)
    }

    public func pauseReviewTiming() {
        reviewTiming.pause()
        learningTime.setActive(false)
        persistDraft()
    }
    public func resumeReviewTiming() { reviewTiming.resume(); learningTime.setActive(true) }

    public var promptRefreshRevision: UInt64? {
        guard !isLoading, !isPreparingQueue, !isGrading, !isCompletingSubmission, !isAnswerRevealed,
              let interaction = currentCard?.response else { return nil }
        switch interaction {
        case .record, .audioSubmission, .arrange: return nil
        default: return attemptRevision
        }
    }

    /// Recheck the displayed copy when its turn begins or after a sync or API commit.
    /// Subscribing before the first read also covers changes while the queue was opening.
    public func observeCurrentPromptChanges() async {
        guard let revision = promptRefreshRevision, itemSnapshotReader != nil,
              let journal = library as? any LibraryChangePersisting else { return }
        let changes = await journal.changeNotifications()
        await reloadCurrentItem(whileUnanswered: revision)
        for await _ in changes {
            guard !Task.isCancelled, promptRefreshRevision == revision else { return }
            await reloadCurrentItem(whileUnanswered: revision)
        }
    }

    /// Re-reads the item behind the current card after it was edited mid-session,
    /// so the rest of the session shows the correction rather than the copy the
    /// queue was built from. Every queued card drawn from that item is refreshed,
    /// because one item can own several cards in the same session.
    public func reloadCurrentItem() async {
        await reloadCurrentItem(whileUnanswered: nil)
    }

    private func reloadCurrentItem(whileUnanswered revision: UInt64?) async {
        func canReplacePrompt() -> Bool {
            guard let revision else { return true }
            return promptRefreshRevision == revision && typedAnswer.isEmpty && exerciseTargets.isEmpty && selectedChoice == nil
        }

        guard !isLoading, !isPreparingQueue, !isGrading, !isCompletingSubmission,
              !Task.isCancelled, canReplacePrompt(), let current = currentCard else { return }
        let itemID = current.item.id
        let cardID = current.id
        let position = index
        let generation = startGeneration
        if revision == nil { itemReloadGeneration &+= 1 }
        let reloadGeneration = itemReloadGeneration

        do {
            let snapshot: ItemCardSnapshot?
            let compatibilityItem: (item: Item, itemType: ItemType)?
            if let reader = itemSnapshotReader {
                snapshot = try await reader.studyItemSnapshot(id: itemID)
                compatibilityItem = nil
            } else {
                compatibilityItem = try await library.item(id: itemID)
                snapshot = nil
            }
            if revision != nil, let snapshot, let live = snapshot.cards.first(where: { $0.id == cardID }), !live.isSuspended {
                // An item can arrive before its updated card in a separate sync batch.
                // Wait for a usable template instead of dropping a still-live card.
                guard snapshot.itemType.templates.contains(where: { $0.id == live.templateID }) else { return }
                if snapshot.item == current.item, snapshot.itemType == current.itemType,
                   live.templateID == current.template.id, live.clozeGroup == current.card.clozeGroup,
                   live.occlusionGroup == current.card.occlusionGroup, live.rowSelections == current.card.rowSelections {
                    return
                }
            }
            let stillEligible: Bool
            if isExtraIntroduction(current), let extraLibrary {
                stillEligible = try await extraLibrary.isExtraStudyCardEligible(cardID: cardID, scope: sessionScope, asOf: clock())
            } else {
                stillEligible = true
            }
            guard !isLoading, !isPreparingQueue, !isGrading, !isCompletingSubmission,
                  startIsCurrent(generation), itemReloadGeneration == reloadGeneration,
                  canReplacePrompt(), currentCard?.id == cardID, index == position else { return }
            guard stillEligible else {
                await discardMissingCurrentCard(cardID)
                return
            }
            if let compatibilityItem {
                sessionState.refresh(item: compatibilityItem.item, itemType: compatibilityItem.itemType)
            } else {
                sessionState.reconcile(itemID: itemID, snapshot: snapshot)
            }
            error = nil
            if currentCard?.id != cardID {
                isAnswerRevealed = false
                resetAttemptTiming()
                await advanceSession()
                await persistSnapshot()
                return
            }
            // An answer already on screen keeps its feedback: re-deriving the
            // interaction here would clear the message the learner is reading,
            // and the choices or ordering they answered no longer matter.
            if !isAnswerRevealed {
                prepareCurrentInteraction()
            }
        } catch {
            guard revision == nil, !isLoading, !isPreparingQueue, !isGrading, !isCompletingSubmission,
                  startIsCurrent(generation), itemReloadGeneration == reloadGeneration,
                  currentCard?.id == cardID, index == position else { return }
            self.error = errorMapper.map(error)
        }
    }

    public func skipCurrentCard() async {
        guard canSkip else { return }
        error = nil
        sessionState.skip()
        isAnswerRevealed = false
        await advanceSession()
        await persistSnapshot()
    }

    private func prepareCurrentInteraction() {
        // A delayed editor read cannot update a different attempt, including
        // skipping through a queue and returning to the same card ID/index.
        itemReloadGeneration &+= 1
        typedAnswer = ""
        exerciseTargets = [:]
        isEvaluationOverridden = false
        answerEvaluation = nil
        selectedChoice = nil
        selectedArrangementIndex = nil
        interactionMessage = nil
        guard let card = currentCard else {
            choiceOptions = []
            arrangedItems = []
            return
        }
        choiceOptions = Self.choiceOptions(for: card)
        arrangedItems = card.response == .arrange
            ? StudyResponseEvaluator.arrangement(for: card)?.initial ?? []
            : []
        if card.response == .choose, choiceOptions.isEmpty {
            interactionMessage = "This card has no usable answer options. Reveal it to self-grade."
        } else if card.response == .arrange, arrangedItems.isEmpty {
            interactionMessage = "This card has nothing to arrange. Reveal it to self-grade."
        }
    }

    /// Standalone choice exercises and composed choice cards use the
    /// exercise's authored options; other Choose cards derive theirs.
    private static func choiceOptions(for card: DueCard) -> [String] {
        if card.standaloneStudyExercise != nil {
            guard let exercise = card.studyExercise, exercise.mode == .choose else { return [] }
            return exercise.options.map(\.label)
        }
        return card.response == .choose ? StudyResponseEvaluator.choiceOptions(for: card) : []
    }

    private func recoverFromMissingAnswer() {
        answerEvaluation = .unavailable
        interactionMessage = "No checkable answer is available. Review the card and self-grade."
        isAnswerRevealed = true
    }

    private func discardMissingCurrentCard(_ cardID: UUID) async {
        guard queue.indices.contains(index), queue[index].id == cardID else { return }
        sessionState.discardCurrent()
        isAnswerRevealed = false
        await advanceSession()
        await persistSnapshot()
    }

    private func isExtraIntroduction(_ card: DueCard?) -> Bool {
        guard let card, isExtraStudy || slotIntroductionIDs.contains(card.id) else { return false }
        return !sessionState.reviewedCardIDs.contains(card.id)
    }

    /// Reviews that came due during the pass, such as a failed card
    /// returning, join before the next waiting new card instead of waiting
    /// for the whole pass. Reads at most once a minute; the end-of-pass
    /// check still reads everything.
    private func admitNewlyDueCards() async {
        guard !isExtraStudy, let preparer = library as? any LibraryStudyQueuePreparing else { return }
        let now = clock()
        guard now.timeIntervalSince(lastDueRead) >= 60 else { return }
        lastDueRead = now
        let generation = startGeneration
        guard let cards = try? await preparer.dueReviews(
            scope: sessionScope, asOf: now, excluding: sessionState.waitingCardIDs),
              generation == startGeneration else { return }
        sessionState.admitDueCards(cards)
    }

    /// Infinite Study's Extra Study layer, reached when the regular queue is
    /// empty: one pulled-forward review or paid introduction, or a wait.
    private func appendInfiniteStudyCard() async throws {
        guard let extraLibrary else { return }
        let generation = startGeneration
        let price = readInfiniteSlotPrice()
        let step = try await extraLibrary.infiniteStudyStep(
            scope: sessionScope, asOf: clock(), afterIntroduction: lastCardWasIntroduction, price: price)
        guard generation == startGeneration else { return }
        infiniteSlotPrice = price
        infiniteSlots = step.slots
        switch step.next {
        case let .review(card):
            waitingUntil = nil
            sessionState.appendDueCards([card])
        case let .introduction(card):
            waitingUntil = nil
            slotIntroductionIDs.insert(card.id)
            sessionState.appendDueCards([card])
        case let .wait(until):
            waitTask?.cancel()
            waitingUntil = until
            // Capped so sync, edits, and the clock are noticed while waiting.
            let delay = min(max(until.timeIntervalSince(clock()), 1), 60)
            waitTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, generation == self.startGeneration,
                      self.waitingUntil != nil, self.sessionState.currentCard == nil, !self.isGrading else { return }
                await self.checkForMoreDueCards()
            }
        }
    }

    private func advanceSession() async {
        guard !isPreparingQueue else { return }
        while queue.indices.contains(index) {
            sessionState.separateRelated()
            let card = queue[index]
            let isExtra = isExtraIntroduction(card)
            guard isExtra || (card.card.memory.phase == .new && card.studyRelation?.work == nil) else { break }
            let generation = startGeneration
            let cardID = queue[index].id
            let position = index
            isPreparingQueue = true
            do {
                let eligible: Bool
                if isExtra, let extraLibrary {
                    eligible = try await extraLibrary.isExtraStudyCardEligible(cardID: cardID, scope: sessionScope, asOf: clock())
                } else {
                    eligible = try await library.isNewStudyCardEligible(cardID: cardID, scope: sessionScope, asOf: clock())
                }
                guard generation == startGeneration, sessionState.currentCard?.id == cardID, index == position else { return }
                isPreparingQueue = false
                guard !Task.isCancelled else { return }
                if eligible { break }
                sessionState.discardCurrent()
            } catch {
                guard generation == startGeneration, sessionState.currentCard?.id == cardID, index == position else { return }
                isPreparingQueue = false
                guard !Task.isCancelled else { return }
                if isExtra {
                    dueCheckError = errorMapper.map(error)
                } else {
                    self.error = errorMapper.map(error)
                }
                return
            }
        }
        guard index >= queue.count else {
            isFinished = false
            resetAttemptTiming()
            prepareCurrentInteraction()
            return
        }

        if sessionState.hasPendingRepairs {
            sessionState.materializeRepairs()
            isFinished = false
            resetAttemptTiming()
            prepareCurrentInteraction()
            return
        }

        if isExtraStudy {
            isFinished = true
            prepareCurrentInteraction()
        } else {
            await checkForMoreDueCards()
        }
    }

    private func checkForMoreDueCards() async {
        let generation = startGeneration
        // A wait re-checks quietly instead of flashing the loading state.
        isLoading = waitingUntil == nil
        dueCheckError = nil
        do {
            // Time, sync, or a change in eligibility can add due cards after
            // the startup read. Reviews join during the pass once a minute;
            // everything else is read once the pass and its repairs are done.
            let now = clock()
            let cards = try await library.dueCards(scope: sessionScope, asOf: now)
            guard generation == startGeneration else { return }
            try Task.checkCancellation()
            lastDueRead = now
            if !cards.isEmpty { waitingUntil = nil }
            sessionState.appendDueCards(cards)
            if cards.isEmpty, nextLesson == nil, isInfiniteStudy {
                try await appendInfiniteStudyCard()
                guard generation == startGeneration else { return }
            }
            sessionState.separateRelated()
            isFinished = cards.isEmpty && nextLesson == nil && !isInfiniteStudy
            isLoading = false
            prepareCurrentInteraction()
            if !isFinished { resetAttemptTiming() }
        } catch {
            guard generation == startGeneration else { return }
            dueCheckError = errorMapper.map(error)
            isLoading = false
        }
    }

    private func loadCompleteQueue(
        scope: DeckScope,
        asOf now: Date,
        generation: UInt64,
        start: ContinuousClock.Instant,
        timing: inout StudySessionStartTiming
    ) async throws {
        let fetchStart = ContinuousClock.now
        let completeQueue = try await library.dueCards(
            scope: scope,
            asOf: now
        )
        timing.remainingFetchSeconds = fetchStart.elapsedSeconds
        guard startIsCurrent(generation) else { return }

        let publicationStart = ContinuousClock.now
        sessionState.load(completeQueue)
        isFinished = queue.isEmpty && nextLesson == nil
        prepareCurrentInteraction()
        if !queue.isEmpty { resetAttemptTiming() }
        isLoading = false
        updateLearningTime()
        timing.remainingPublicationSeconds = publicationStart.elapsedSeconds
        timing.firstReadySeconds = start.elapsedSeconds
        timing.totalSeconds = timing.firstReadySeconds
        lastStartTiming = timing
    }

    private func resetForNewSession(scope: DeckScope, title: String, mode: StudySessionMode, startedAt: Date) {
        isLoading = true
        isPreparingQueue = false
        expectedQueueCount = 0
        sessionState.reset()
        coursePath = CourseStudyPath()
        prepareCurrentInteraction()
        error = nil
        dueCheckError = nil
        isFinished = false
        isAnswerRevealed = false
        reviewTiming = ReviewTimingTracker()
        self.title = title
        sessionScope = scope
        didFailToLoad = false
        self.mode = mode
        infiniteSlots = 0
        infiniteSlotPrice = readInfiniteSlotPrice()
        waitingUntil = nil
        slotIntroductionIDs = []
        lastDueRead = startedAt
        isUndoBannerDismissed = false
        practiceFeedback = nil
        restoreResult = nil
        sessionStartedAt = startedAt
        hasSavedSnapshot = false
        lastSavedDraft = nil
    }

    // MARK: - Device-local resume (ADR 0006)

    private func resolveSnapshotStore() async {
        guard !didResolveSnapshotStore else { return }
        didResolveSnapshotStore = true
        snapshotStore = await (library as? any LibraryStudySessionRecovering)?.studySessionSnapshotStore()
    }

    /// What Study does: continue the progress saved on this device for `scope`
    /// (queue position, pending repeats, undo history, unfinished answer), or
    /// start normally when there is none. An expired, other-day, or
    /// other-library snapshot is deleted; one saved for a different scope is
    /// left alone and replaced once this study saves progress of its own.
    public func continueOrStart(scope: DeckScope, title: String) async {
        guard !isGrading, !isCompletingSubmission, !isCompletingLesson else { return }
        let now = clock()
        await resolveSnapshotStore()
        guard let snapshotStore, let snapshot = snapshotStore.load() else {
            await start(scope: scope, title: title)
            return
        }
        let libraryID = try? await library.libraryID()
        let rollover = (try? await (library as? any LibraryScheduling)?.studyDayRolloverMinutes())
            ?? StudyDay.defaultRolloverMinutes
        guard let libraryID,
              snapshot.validity(libraryID: libraryID, now: now, rolloverMinutes: rollover) == .valid else {
            snapshotStore.clear()
            await start(scope: scope, title: title)
            return
        }
        guard snapshot.scope.scope == scope else {
            await start(scope: scope, title: title)
            return
        }
        startGeneration &+= 1
        let generation = startGeneration
        resetForNewSession(scope: scope, title: title, mode: .regular, startedAt: snapshot.startedAt)
        snapshotLibraryID = libraryID
        hasSavedSnapshot = true
        do {
            if let courses = library as? any LibraryCourseStudying {
                let lessons = try await courses.studyCourseLessons(in: sessionScope)
                guard startIsCurrent(generation) else { return }
                coursePath = CourseStudyPath(lessons: lessons)
            }
            let due = try await library.dueCards(scope: sessionScope, asOf: now)
            guard startIsCurrent(generation) else { return }
            let hydrated = await liveCards(for: snapshot.entriesRequiringHydration(dueCardIDs: Set(due.map(\.id))))
            guard startIsCurrent(generation) else { return }
            restoreResult = sessionState.restore(snapshot, due: due, hydrated: hydrated)
            isLoading = false
            await advanceSession()
            guard startIsCurrent(generation) else { return }
            if !isLoading, !isFinished, currentCard != nil { restoreDraft(snapshotStore.loadDraft()) }
            await persistSnapshot()
        } catch {
            guard startIsCurrent(generation) else { return }
            self.error = errorMapper.map(error)
            sessionState.load([])
            isFinished = true
            didFailToLoad = true
            isLoading = false
        }
    }

    /// Live, renderable copies of specific cards; unreadable items are omitted.
    private func liveCards(for entries: [StudySessionSnapshot.Entry]) async -> [UUID: DueCard] {
        guard let reader = itemSnapshotReader, !entries.isEmpty else { return [:] }
        var cardsByItem: [UUID: Set<UUID>] = [:]
        for entry in entries { cardsByItem[entry.itemID, default: []].insert(entry.cardID) }
        var result: [UUID: DueCard] = [:]
        for (itemID, cardIDs) in cardsByItem {
            guard let snapshot = try? await reader.studyItemSnapshot(id: itemID) else { continue }
            for card in snapshot.cards where cardIDs.contains(card.id) && !card.isSuspended {
                guard let template = snapshot.itemType.templates.first(where: { $0.id == card.templateID }),
                      CardGenerator.shouldGenerate(template, for: snapshot.item) else { continue }
                var due = DueCard(card: card, item: snapshot.item, itemType: snapshot.itemType, template: template)
                StudyQueueOrdering.refreshRelation(in: &due)
                result[card.id] = due
            }
        }
        return result
    }

    private func restoreDraft(_ draft: StudySessionDraft?) {
        guard let draft, let card = currentCard, card.id == draft.cardID else { return }
        typedAnswer = draft.typedAnswer
        if let exercise = card.studyExercise {
            if card.typedClozeExercise != nil {
                if typedAnswer.isEmpty { typedAnswer = draft.exerciseTargets[0] ?? "" }
            } else {
                exerciseTargets = draft.exerciseTargets.filter { exercise.targets.indices.contains($0.key) }
            }
        }
        if let choice = draft.selectedChoice, choiceOptions.contains(choice) {
            selectedChoice = choice
        }
        if !draft.arrangedItems.isEmpty, draft.arrangedItems.sorted() == arrangedItems.sorted() {
            arrangedItems = draft.arrangedItems
        }
        if draft.isAnswerRevealed {
            answerEvaluation = draft.evaluation?.answerEvaluation
            isEvaluationOverridden = draft.isEvaluationOverridden && answerEvaluation == .correct
            isAnswerRevealed = true
        }
        lastSavedDraft = currentDraft
    }

    private var currentDraft: StudySessionDraft? {
        guard !isFinished, currentLesson == nil, let card = sessionState.currentCard else { return nil }
        let initialArrangement = card.response == .arrange
            ? StudyResponseEvaluator.arrangement(for: card)?.initial ?? [] : []
        let arranged = arrangedItems == initialArrangement ? [] : arrangedItems
        guard !typedAnswer.isEmpty || !exerciseTargets.isEmpty || selectedChoice != nil
                || !arranged.isEmpty || isAnswerRevealed else { return nil }
        return StudySessionDraft(cardID: card.id, typedAnswer: typedAnswer, exerciseTargets: exerciseTargets,
            selectedChoice: selectedChoice, arrangedItems: arranged, isAnswerRevealed: isAnswerRevealed,
            evaluation: answerEvaluation.map(StudySessionDraft.Evaluation.init),
            isEvaluationOverridden: isEvaluationOverridden)
    }

    private var isSnapshotEligible: Bool {
        snapshotStore != nil && mode == .regular && !didFailToLoad && !isLoading && !isPreparingQueue
    }

    private func persistDraft() {
        guard let snapshotStore, isSnapshotEligible else { return }
        let draft = currentDraft
        guard draft != lastSavedDraft else { return }
        lastSavedDraft = draft
        snapshotStore.saveDraft(draft)
        if draft != nil, !hasSavedSnapshot { writeSnapshot() }
    }

    /// Saves the session after each committed change. Reviews are already
    /// durable; this only records where the learner is and what Undo can do.
    private func persistSnapshot() async {
        guard let snapshotStore, isSnapshotEligible else { return }
        if isFinished {
            // A completed session has nothing to resume. A different scope's
            // older snapshot stays available.
            if hasSavedSnapshot || snapshotStore.load()?.scope.scope == sessionScope {
                snapshotStore.clear()
                hasSavedSnapshot = false
                lastSavedDraft = nil
            }
            return
        }
        if snapshotLibraryID == nil { snapshotLibraryID = try? await library.libraryID() }
        writeSnapshot()
    }

    private func writeSnapshot() {
        guard let snapshotStore, isSnapshotEligible, !isFinished, let libraryID = snapshotLibraryID else { return }
        let draft = currentDraft
        guard reviewedCount + completedSubmissionCount > 0 || pendingGradeUndo != nil || draft != nil else { return }
        let entries = sessionState.snapshotEntries()
        snapshotStore.save(StudySessionSnapshot(
            libraryID: libraryID, scope: sessionScope, title: title, startedAt: sessionStartedAt, savedAt: clock(),
            remaining: entries.remaining, repairs: entries.repairs, undoStack: sessionState.undoStack,
            reviewedCount: reviewedCount, completedSubmissionCount: completedSubmissionCount,
            reviewedCardIDs: Array(reviewedCardIDs), reviewedItemIDs: Array(reviewedItemIDs)))
        hasSavedSnapshot = true
        if draft != lastSavedDraft {
            lastSavedDraft = draft
            snapshotStore.saveDraft(draft)
        }
    }

    private func startIsCurrent(_ generation: UInt64) -> Bool {
        generation == startGeneration && !Task.isCancelled
    }
}

private extension ContinuousClock.Instant {
    var elapsedSeconds: Double {
        let duration = duration(to: .now)
        return Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1e18
    }
}

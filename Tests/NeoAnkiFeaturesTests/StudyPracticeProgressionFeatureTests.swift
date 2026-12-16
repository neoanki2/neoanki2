import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import Testing

/// C major · Right hand at 60, 63, and 66 BPM, optionally with G major.
private struct ScaleFixture {
    let keys: ItemList
    let hands: ItemList
    let tempos: ItemList
    let type: ItemType
    let template: Template
    let item: Item

    init(keys keyNames: [String] = ["C major"], cleanAttempt: String? = nil, progression: Bool = true,
         limit: ItemIntroductionLimit = .perStudyDay(6)) {
        let key = FieldDef(name: "Key", type: .text), hand = FieldDef(name: "Hand", type: .text)
        let bpm = FieldDef(name: "BPM", type: .number)
        keys = ItemList(name: "Key", columns: [key], sharedRows: keyNames.map {
            ItemListRow(values: [FieldValue(fieldID: key.id, value: .text($0))])
        })
        hands = ItemList(name: "Hand", columns: [hand], sharedRows: [
            ItemListRow(values: [FieldValue(fieldID: hand.id, value: .text("Right hand"))]),
        ])
        tempos = ItemList(name: "Tempos", columns: [bpm], sharedRows: [60.0, 63, 66].map {
            ItemListRow(values: [FieldValue(fieldID: bpm.id, value: .number($0))])
        })
        let basic = BuiltInItemTypes.basic.templates[0]
        let template = Template(
            name: "Play Scale", layout: basic.layout, components: basic.components,
            interaction: basic.interaction, skill: basic.skill,
            cardCreation: CardCreation(
                listIDs: [keys.id, hands.id, tempos.id],
                progression: progression ? PracticeProgressionSettings(listID: tempos.id, cleanAttempt: cleanAttempt) : nil,
                newCardsFromOneItem: limit))
        self.template = template
        type = ItemType(name: "Scale", fields: BuiltInItemTypes.basic.fields, templates: [template],
                        lists: [keys, hands, tempos])
        item = Item(itemTypeID: type.id, fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Play the major scale")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Even notes, steady pulse")),
        ])
    }

    func state(cards: [Card], _ reviews: [(Int, ReviewRating)]) -> PracticeSetupState {
        let ordered = PracticeProgression.evaluate(template: template, type: type, item: item, cards: cards.map {
            .init(id: $0.id, rowSelections: $0.rowSelections)
        }).tracks.flatMap { $0.stages.flatMap(\.cardIDs) }
        var byCard: [UUID: [PracticeProgression.Review]] = [:]
        let start = Date(timeIntervalSince1970: 1_000_000)
        for (offset, entry) in reviews.enumerated() {
            byCard[ordered[entry.0], default: []].append(.init(
                id: UUID(), reviewedAt: start.addingTimeInterval(Double(offset) * 60),
                sequence: Int64(offset), rating: entry.1))
        }
        return PracticeProgression.evaluate(template: template, type: type, item: item, cards: cards.map {
            .init(id: $0.id, rowSelections: $0.rowSelections, reviews: byCard[$0.id] ?? [])
        })
    }

    /// Stage cards in track order: 0 = C major 60, 1 = 63, 2 = 66, 3 = G major 60...
    func state(_ reviews: [(Int, ReviewRating)]) -> PracticeSetupState {
        state(cards: CardGenerator.cards(for: item, type: type, deterministicIDs: true), reviews)
    }

    func message(from before: [(Int, ReviewRating)], adding review: (Int, ReviewRating),
                 admission: PracticeAdmissionReason? = .availableNow) -> String? {
        let old = state(before), new = state(before + [review])
        let graded = new.tracks.flatMap { $0.stages.flatMap(\.cardIDs) }[review.0]
        let oldTrack = old.track(containing: graded)!, newTrack = new.track(containing: graded)!
        return StudyPracticeFeedback.message(
            for: PracticeProgressionChange.changes(from: oldTrack, to: newTrack, gradedCardID: graded),
            track: newTrack, progressionName: tempos.name, admission: admission)
    }
}

@Suite struct StudyPracticeFeedbackTests {
    fileprivate let scale = ScaleFixture()

    @Test func cleanAttemptCountsTowardTheNextStage() {
        #expect(scale.message(from: [], adding: (0, .good)) == "C major · Right hand · 60 BPM · 1 of 2 clean performances")
    }

    @Test func unlockNamesWhenTheStageCanEnter() {
        #expect(scale.message(from: [], adding: (0, .easy), admission: .availableNow)
            == "C major · Right hand · 63 BPM unlocked. Available this session.")
        #expect(scale.message(from: [(0, .good)], adding: (0, .good), admission: .otherVariationsFirst)
            == "C major · Right hand · 63 BPM unlocked. Available after the other variations start.")
        #expect(scale.message(from: [], adding: (0, .easy), admission: .itemAllowanceUsed)
            == "C major · Right hand · 63 BPM unlocked. Available next study day.")
        #expect(scale.message(from: [], adding: (0, .easy), admission: .deckLimit)
            == "C major · Right hand · 63 BPM unlocked. Available when the deck has a new-card slot.")
        // Without a usable reason the unlock is still confirmed.
        #expect(scale.message(from: [], adding: (0, .easy), admission: nil) == "C major · Right hand · 63 BPM unlocked.")
    }

    @Test func everySchedulerReasonMapsToItsSentence() {
        let sentence = StudyPracticeFeedback.availabilitySentence
        #expect(sentence(.availableNow, .perStudyDay(6)) == "Available this session.")
        #expect(sentence(.otherVariationsFirst, .perStudyDay(6)) == "Available after the other variations start.")
        #expect(sentence(.itemAllowanceUsed, .perStudyDay(6)) == "Available next study day.")
        #expect(sentence(.deckLimit, .perStudyDay(6)) == "Available when the deck has a new-card slot.")
        // One per study day is the shared family rule, reported as `other`.
        #expect(sentence(.other, .onePerStudyDay) == "Available next study day.")
        #expect(sentence(.other, .perStudyDay(6)) == nil)
        #expect(sentence(.locked, .perStudyDay(6)) == nil)
        #expect(sentence(.notNew, .deckLimitOnly) == nil)
    }

    @Test func againPausesAndRecoveryResumes() {
        let lapse: [(Int, ReviewRating)] = [(0, .easy), (1, .good)]
        #expect(scale.message(from: lapse, adding: (0, .again))
            == "C major · Right hand progression paused. Play 60 BPM cleanly twice in a row to resume.")
        let paused = lapse + [(0, .again)]
        #expect(scale.message(from: paused, adding: (1, .easy))
            == "66 BPM is ready to unlock after recovery at 60 BPM.")
        let pending = paused + [(1, .easy), (0, .good)]
        #expect(scale.message(from: pending, adding: (0, .good))
            == "C major · Right hand progression resumed. 66 BPM unlocked.")
        // Nothing was pending: only the first sentence.
        #expect(scale.message(from: paused + [(0, .good)], adding: (0, .good))
            == "C major · Right hand progression resumed.")
    }

    @Test func finalUnlockCompletesTheTrack() {
        #expect(scale.message(from: [(0, .easy)], adding: (1, .easy), admission: .availableNow)
            == "C major · Right hand · All Tempos unlocked. Available this session.")
    }

    @Test func hardWithoutAStreakSaysNothing() {
        #expect(scale.message(from: [], adding: (0, .hard)) == nil)
    }

    // MARK: - Rating hints

    @Test func progressionSetupsDescribePerformances() {
        let choices = StudyGradingMode.standard.choices(for: scale.template)
        #expect(choices.map(\.guidance) == [
            "Broke down", "Played with mistakes", "Clean at the shown target", "Clean with control to try the next step",
        ])
        #expect(choices.map(\.title) == ["Again", "Hard", "Good", "Easy"])
        let authored = ScaleFixture(cleanAttempt: "Correct notes, even and steady at the shown BPM")
        #expect(StudyGradingMode.standard.choices(for: authored.template)[2].guidance
            == "Correct notes, even and steady at the shown BPM")
        #expect(StudyGradingMode.passFail.choices(for: scale.template).map(\.guidance) == [
            "Broke down — schedules as Again", "Clean at the shown target — schedules as Good",
        ])
    }

    @Test func otherSetupsKeepRecallHints() {
        #expect(StudyGradingMode.standard.choices(for: ScaleFixture(progression: false).template)
            == StudyGradingMode.standard.choices)
        #expect(StudyGradingMode.standard.choices(for: nil) == StudyGradingMode.standard.choices)
        #expect(StudyGradingMode.passFail.choices(for: BuiltInItemTypes.basic.templates[0])
            == StudyGradingMode.passFail.choices)
    }

    // MARK: - Deck home counts

    @Test func waitingAndLockedAppearOnlyWhenNonzero() {
        let counts = StudyPracticeCounts(PracticeIntroductionCounts(waiting: 30, locked: 216))
        #expect(counts.parts == ["30 waiting", "216 locked"])
        #expect(counts.newCount(notStarted: 252) == 36)
        #expect(StudyPracticeCounts(PracticeIntroductionCounts(waiting: 0, locked: 4)).parts == ["4 locked"])
        let none = StudyPracticeCounts(nil)
        #expect(none.isEmpty && none.parts.isEmpty)
        #expect(none.newCount(notStarted: 12) == 12)
    }

    // MARK: - Ladder

    @Test func ladderGivesEveryStageATextState() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_000_000)
        let state = scale.state([(0, .easy)])
        let stages = state.tracks[0].stages
        let ladder = StudyPracticeLadder(
            states: [state], itemType: scale.type, dueDates: [stages[0].cardIDs[0]: now.addingTimeInterval(86_400)],
            availableNow: [stages[1].cardIDs[0]], now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        let track = try #require(ladder.setups.first?.tracks.first)
        #expect(track.label == "C major · Right hand")
        #expect(track.stages.map(\.state) == [
            "In rotation · next review tomorrow", "Unlocked · available now", "Locked · qualify at 63 BPM",
        ])
        #expect(track.summary == "63 BPM · Unlocked · available now")
        #expect(track.completion == nil)
        #expect(ladder.expandsTracksInitially)

        let waiting = StudyPracticeLadder(states: [state], itemType: scale.type, dueDates: [:], availableNow: [],
                                          now: now, calendar: calendar)
        #expect(waiting.setups[0].tracks[0].stages[1].state == "Unlocked · waiting for a slot")
    }

    @Test func ladderExplainsLockedAndCompletedTracks() throws {
        let fresh = StudyPracticeLadder(states: [scale.state([])], itemType: scale.type, dueDates: [:], availableNow: [])
        #expect(fresh.setups[0].tracks[0].stages.map(\.state).suffix(2) == ["Locked · qualify at 60 BPM", "Locked"])
        let completed = scale.state([(0, .easy), (1, .easy), (0, .again)])
        #expect(StudyPracticeLadder(states: [scale.state([(0, .easy), (1, .good), (0, .again), (1, .easy)])],
                                    itemType: scale.type, dueDates: [:], availableNow: [])
            .setups[0].tracks[0].stages[2].state == "Locked · pending recovery at 60 BPM")
        let complete = StudyPracticeLadder(states: [completed], itemType: scale.type, dueDates: [:], availableNow: [])
        #expect(complete.setups[0].tracks[0].completion == "All Tempos unlocked")
        #expect(complete.setups[0].tracks[0].summary == "All Tempos unlocked")
    }

    @Test func largeGridsStartCollapsed() {
        let grid = ScaleFixture(keys: ["C major", "G major", "D major"])
        let ladder = StudyPracticeLadder(states: [grid.state([])], itemType: grid.type, dueDates: [:], availableNow: [])
        #expect(ladder.trackCount == 3)
        #expect(!ladder.expandsTracksInitially)
        #expect(ladder.setups[0].tracks.map(\.summary).allSatisfy { $0.hasPrefix("60 BPM · ") })
    }

    @Test func setupsWithoutProgressionHaveNoLadder() {
        let flat = ScaleFixture(progression: false)
        #expect(StudyPracticeLadder(states: [flat.state([])], itemType: flat.type, dueDates: [:], availableNow: []).isEmpty)
    }
}

// MARK: - Study session, against the real scheduler

@Suite struct StudyPracticeSessionTests {
    private struct Session {
        let root: URL
        let repository: SQLiteLibraryRepository
        let scale: ScaleFixture
        let scope: DeckScope
        let state: PracticeSetupState
        let itemID: UUID
    }

    /// C major and G major, right hand, 60/63/66 BPM, in a deck of their own.
    private func makeSession(limit: ItemIntroductionLimit, deckLimit: Int? = nil) async throws -> Session {
        let root = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki-practice-study-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        let deck = try await repository.createDeck(Deck(name: "Scales", newCardsPerDay: deckLimit))
        let scale = ScaleFixture(keys: ["C major", "G major"], limit: limit)
        _ = try await repository.createItemType(scale.type)
        var item = scale.item
        item.deckID = deck.id
        let saved = try await repository.createItem(item)
        let cards = try #require(try await repository.studyItemSnapshot(id: saved.id)).cards
        return Session(root: root, repository: repository, scale: scale, scope: .deck(deck.id, includeDescendants: false),
                       state: scale.state(cards: cards, []), itemID: saved.id)
    }

    /// Grades the first card shown Good and the next one Easy, so both first
    /// stages have started and the second track's 63 BPM unlocks.
    @MainActor private func unlockSecondTrack(_ model: StudyFeatureModel, _ session: Session) async throws -> PracticeTrack {
        await model.start()
        model.revealAnswer()
        await model.grade(.good)
        let second = try #require(model.currentCard)
        let track = try #require(session.state.track(containing: second.id))
        #expect(track.stages[0].cardIDs == [second.id])
        model.revealAnswer()
        await model.grade(.easy)
        return track
    }

    @Test @MainActor func availableStageJoinsTheSessionAndUndoRelocksIt() async throws {
        let session = try await makeSession(limit: .perStudyDay(6))
        defer { try? FileManager.default.removeItem(at: session.root) }
        let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")
        await model.start()
        model.revealAnswer()
        guard case let .grades(choices)? = StudySessionPresentation(session: model).footer else {
            Issue.record("Expected grade buttons")
            return
        }
        #expect(choices.map(\.guidance).first == "Broke down")

        let track = try await unlockSecondTrack(model, session)
        let successor = track.stages[1].cardIDs[0]

        #expect(model.practiceFeedback?.message == "\(track.label) · 63 BPM unlocked. Available this session.")
        #expect(model.currentCard?.id == successor)
        #expect(model.pendingGradeUndo?.admittedCardIDs == [successor])

        await model.undoLastGrade()

        #expect(model.practiceFeedback == nil)
        #expect(model.currentCard?.id == track.stages[0].cardIDs[0])
        #expect(!model.queue.dropFirst(model.index + 1).contains { $0.id == successor })
    }

    /// The case inference could not settle: "Up to N" with a deck limit.
    @Test @MainActor func usedItemAllowanceWaitsForTheNextStudyDay() async throws {
        let session = try await makeSession(limit: .perStudyDay(2), deckLimit: 10)
        defer { try? FileManager.default.removeItem(at: session.root) }
        let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")

        let track = try await unlockSecondTrack(model, session)

        #expect(model.practiceFeedback?.message == "\(track.label) · 63 BPM unlocked. Available next study day.")
        #expect(model.pendingGradeUndo?.admittedCardIDs == nil)
        #expect(!model.queue.dropFirst(model.index).contains { $0.id == track.stages[1].cardIDs[0] })
    }

    @Test @MainActor func reachedDeckLimitWaitsForANewCardSlot() async throws {
        let session = try await makeSession(limit: .perStudyDay(6), deckLimit: 2)
        defer { try? FileManager.default.removeItem(at: session.root) }
        let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")

        let track = try await unlockSecondTrack(model, session)

        #expect(model.practiceFeedback?.message
            == "\(track.label) · 63 BPM unlocked. Available when the deck has a new-card slot.")
        #expect(model.pendingGradeUndo?.admittedCardIDs == nil)
    }

    @Test @MainActor func waitingVariationsEnterBeforeAnEarnedStage() async throws {
        let session = try await makeSession(limit: .perStudyDay(2))
        defer { try? FileManager.default.removeItem(at: session.root) }
        let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")
        await model.start()
        let first = try #require(model.currentCard)
        let track = try #require(session.state.track(containing: first.id))
        model.revealAnswer()
        await model.grade(.easy)

        #expect(model.practiceFeedback?.message
            == "\(track.label) · 63 BPM unlocked. Available after the other variations start.")
        model.dismissPracticeFeedback(UUID())
        #expect(model.practiceFeedback != nil)
        model.dismissPracticeFeedback(model.practiceFeedback?.id)
        #expect(model.practiceFeedback == nil)
    }

    @Test @MainActor func onePerStudyDayUnlocksForALaterDay() async throws {
        let session = try await makeSession(limit: .onePerStudyDay)
        defer { try? FileManager.default.removeItem(at: session.root) }
        let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")
        await model.start()
        let first = try #require(model.currentCard)
        let track = try #require(session.state.track(containing: first.id))
        model.revealAnswer()
        await model.grade(.easy)

        #expect(model.practiceFeedback?.message == "\(track.label) · 63 BPM unlocked. Available next study day.")
    }

    @Test @MainActor func ladderReadsAvailabilityInOneBatch() async throws {
        for (limit, expected) in [(ItemIntroductionLimit.perStudyDay(6), "Unlocked · available now"),
                                  (.perStudyDay(2), "Unlocked · waiting for a slot")] {
            let session = try await makeSession(limit: limit)
            defer { try? FileManager.default.removeItem(at: session.root) }
            let model = StudyFeatureModel(library: session.repository, scope: session.scope, title: "Scales")
            let track = try await unlockSecondTrack(model, session)

            let ladder = try #require(try await StudyPracticeLadderLoader.load(
                itemID: session.itemID, itemType: session.scale.type, library: session.repository))
            let row = try #require(ladder.setups.first?.tracks.first { $0.id == track.id })
            #expect(row.stages.map(\.state).dropFirst().first == expected)
            #expect(row.stages[0].state.hasPrefix("In rotation · next review "))
        }
    }
}

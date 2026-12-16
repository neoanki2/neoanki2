import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

// Scheduler-level acceptance checks for practice progression
// (`docs/proposals/practice-progression.md`): locked stages, the per-item
// practice allowance, and how both compose with the shared sibling rule and
// deck limits. The pure replay rules live in PracticeProgressionTests.

/// One hour after a study-day rollover in every time zone, so a handful of
/// grades minutes apart stay on one study day.
private let practiceBase = StudyDay.start(for: Date(timeIntervalSince1970: 1_900_000_000),
                                          rolloverMinutes: StudyDay.defaultRolloverMinutes).addingTimeInterval(3_600)

private struct ScaleFixture {
    let store: ItemStore
    let root: URL
    let type: ItemType
    let deck: Deck
    let item: Item

    var practiceTemplate: Template { type.templates[0] }

    func state() async throws -> PracticeSetupState {
        try #require(try await store.practiceSetupStates(itemID: item.id).first)
    }

    /// The card of a track (such as "C major · Right hand") at a stage index.
    func card(_ track: String, _ stage: Int) async throws -> UUID {
        let state = try await state()
        let match = try #require(state.tracks.first { $0.label == track }, "no track \(track)")
        return try #require(match.stages[stage].cardIDs.first)
    }

    func newQueue(_ now: Date, scope: DeckScope = .allDecks) async throws -> Set<UUID> {
        Set(try await store.fetchDueCards(scope: scope, asOf: now).filter { $0.card.memory.phase == .new }.map(\.id))
    }

    func eligible(_ cardID: UUID, _ now: Date) async throws -> Bool {
        try await store.isNewStudyCardEligible(cardID: cardID, scope: .allDecks, asOf: now)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

private func scaleFixture(
    keys: [String] = ["C major", "G major"],
    hands: [String] = ["Right hand", "Left hand"],
    tempos: [String] = ["60 BPM", "63 BPM", "66 BPM"],
    progression: Bool = true,
    limit: ItemIntroductionLimit? = .perStudyDay(6),
    deckLimit: Int? = nil,
    extraTemplates: [String] = []
) async throws -> ScaleFixture {
    let root = TestTemporaryDirectory.url.appendingPathComponent("practice-scheduling-\(UUID().uuidString)", isDirectory: true)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    func list(_ name: String, _ values: [String]) -> ItemList {
        let column = FieldDef(name: name, type: .text, isRequired: true)
        return ItemList(name: name, columns: [column], sharedRows: values.map {
            ItemListRow(values: [FieldValue(fieldID: column.id, value: .text($0))])
        })
    }
    var type = BuiltInItemTypes.basic.duplicated(name: "Scale")
    let key = list("Key", keys), hand = list("Hand", hands), tempo = list("Tempo", tempos)
    type.lists = [key, hand, tempo]
    type.templates[0].cardCreation = CardCreation(
        listIDs: [key.id, hand.id, tempo.id],
        progression: progression ? PracticeProgressionSettings(listID: tempo.id) : nil,
        newCardsFromOneItem: limit)
    let base = type.templates[0]
    for name in extraTemplates {
        type.templates.append(Template(name: name, layout: base.layout, components: base.components,
                                       interaction: base.interaction, skill: base.skill))
    }
    _ = try await store.createItemType(type)
    let deck = try await store.createDeck(Deck(name: "Scales", newCardsPerDay: deckLimit))
    let item = Item(itemTypeID: type.id, fields: [
        .init(fieldID: type.fields[0].id, value: .text("Play the scale.")),
        .init(fieldID: type.fields[1].id, value: .text("Even pulse.")),
    ], deckID: deck.id)
    _ = try await store.createItem(item, now: practiceBase)
    return ScaleFixture(store: store, root: root, type: type, deck: deck, item: item)
}

private let fullKeys = ["C major", "G major", "D major", "A major", "E major", "B major",
                        "F# major", "Db major", "Ab major", "Eb major", "Bb major", "F major"]
private let fullHands = ["Right hand", "Left hand", "Together"]
private let fullTempos = ["60 BPM", "63 BPM", "66 BPM", "69 BPM", "72 BPM", "76 BPM", "80 BPM"]

@Suite struct PracticeSchedulingTests {
    private let now = practiceBase.addingTimeInterval(60)

    // Acceptance checks 1 and 2.
    @Test func allowanceAdmitsSixFirstStagesInVariationOrder() async throws {
        let scale = try await scaleFixture(keys: fullKeys, hands: fullHands, tempos: fullTempos)
        defer { scale.cleanUp() }
        let state = try await scale.state()
        #expect(state.cardCount == 252)
        #expect(state.tracks.count == 36)
        #expect(state.availableCount == 36)
        #expect(state.lockedCount == 216)

        var expected: Set<UUID> = []
        for key in ["C major", "G major"] {
            for hand in fullHands { expected.insert(try await scale.card("\(key) · \(hand)", 0)) }
        }
        #expect(try await scale.newQueue(now) == expected)
        #expect(try await scale.newQueue(now, scope: .deck(scale.deck.id, includeDescendants: true)) == expected)
        // The session presents them in introduction order.
        var cMajor: [UUID] = []
        for hand in fullHands { cMajor.append(try await scale.card("C major · \(hand)", 0)) }
        #expect(Array(try await scale.store.fetchDueCards(asOf: now).map(\.id).prefix(3)) == cMajor)
        // Home counts (the compact path) agree with the queue.
        #expect(try await scale.store.dueCount(asOf: now) == 6)
        #expect(try await scale.store.dueCount(scope: .deck(scale.deck.id, includeDescendants: false), asOf: now) == 6)
        #expect(try await scale.store.scopeSummary(scope: .allDecks, asOf: now).dueNow == 6)
        #expect(try await scale.store.dueSnapshot(asOf: now).total == 6)
        let counts = try await scale.store.practiceIntroductionCounts(scope: .allDecks, asOf: now)
        #expect(counts == PracticeIntroductionCounts(waiting: 30, locked: 216))
        #expect(try await scale.store.practiceIntroductionCounts(
            scope: .deck(scale.deck.id, includeDescendants: true), asOf: now) == counts)
        #expect(try await scale.store.practiceIntroductionCounts(scope: .unassigned, asOf: now) == .init())

        for id in expected { #expect(try await scale.eligible(id, now)) }
        #expect(try await !scale.eligible(try await scale.card("D major · Right hand", 0), now))
        #expect(try await !scale.eligible(try await scale.card("C major · Right hand", 1), now))
    }

    // Acceptance check 3: an earned stage joins the same session.
    @Test func easyUnlockEntersTheSameSessionAfterFirstStagesStart() async throws {
        let scale = try await scaleFixture()
        defer { scale.cleanUp() }
        let firstStages = [try await scale.card("C major · Right hand", 0), try await scale.card("C major · Left hand", 0),
                           try await scale.card("G major · Right hand", 0), try await scale.card("G major · Left hand", 0)]
        #expect(try await scale.newQueue(now) == Set(firstStages))
        _ = try await scale.store.submitReview(cardID: firstStages[0], rating: .easy, now: now)
        for (offset, id) in firstStages.dropFirst().enumerated() {
            _ = try await scale.store.submitReview(cardID: id, rating: .good, now: now.addingTimeInterval(Double(offset + 1)))
        }
        let later = now.addingTimeInterval(30)
        let successor = try await scale.card("C major · Right hand", 1)
        // The grade's unlock is visible on the next read, despite today's reviews.
        #expect(try await scale.eligible(successor, later))
        #expect(try await scale.newQueue(later) == [successor])
        #expect(try await scale.store.dueCount(asOf: later) == (try await scale.store.fetchDueCards(asOf: later)).count)
        let state = try await scale.state()
        #expect(state.cards[try await scale.card("C major · Right hand", 2)]?.isLocked == true)
        #expect(state.cards[try await scale.card("C major · Left hand", 1)]?.isLocked == true)
        #expect(try await scale.store.practiceSetupState(forCardID: successor)?.cards[successor]?.isLocked == false)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: later) == .init(waiting: 0, locked: 7))
    }

    // Acceptance check 6: undo relocks an unused successor and restores a slot.
    @Test func undoRelocksAnUnusedSuccessorAndRestoresTheSlot() async throws {
        let scale = try await scaleFixture(limit: .perStudyDay(2))
        defer { scale.cleanUp() }
        let cRight = try await scale.card("C major · Right hand", 0)
        let cLeft = try await scale.card("C major · Left hand", 0)
        let successor = try await scale.card("C major · Right hand", 1)
        #expect(try await scale.newQueue(now) == [cRight, cLeft])

        let receipt = try await scale.store.submitReviewWithReceipt(cardID: cRight, rating: .easy, now: now)
        let later = now.addingTimeInterval(10)
        #expect(try await scale.newQueue(later) == [cLeft])
        #expect(try await !scale.eligible(successor, later))
        #expect(try await scale.store.practiceIntroductionCounts(asOf: later) == .init(waiting: 3, locked: 7))

        try await scale.store.revertReview(reviewLogID: receipt.reviewLogID, now: later)
        #expect(try await scale.state().cards[successor]?.isLocked == true)
        #expect(try await scale.newQueue(later) == [cRight, cLeft])
        #expect(try await scale.store.practiceIntroductionCounts(asOf: later) == .init(waiting: 2, locked: 8))
        #expect(try await scale.store.dueCount(asOf: later) == 2)
    }

    // Acceptance check 8: an unlock earned after the allowance is used waits,
    // and on later days first stages that have not started enter before it.
    @Test func exhaustedAllowanceCarriesAnUnlockToALaterDay() async throws {
        let scale = try await scaleFixture(limit: .perStudyDay(2))
        defer { scale.cleanUp() }
        let successor = try await scale.card("C major · Right hand", 1)
        _ = try await scale.store.submitReview(cardID: try await scale.card("C major · Right hand", 0), rating: .easy, now: now)
        _ = try await scale.store.submitReview(cardID: try await scale.card("C major · Left hand", 0), rating: .good, now: now.addingTimeInterval(1))
        let later = now.addingTimeInterval(10)
        #expect(try await scale.newQueue(later).isEmpty)
        #expect(try await scale.state().cards[successor]?.isLocked == false)
        #expect(try await !scale.eligible(successor, later))
        #expect(try await scale.store.practiceIntroductionCounts(asOf: later).waiting == 3)

        let tomorrow = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes).addingTimeInterval(60)
        let gRight = try await scale.card("G major · Right hand", 0)
        let gLeft = try await scale.card("G major · Left hand", 0)
        #expect(try await scale.newQueue(tomorrow) == [gRight, gLeft])
        _ = try await scale.store.submitReview(cardID: gRight, rating: .good, now: tomorrow)
        _ = try await scale.store.submitReview(cardID: gLeft, rating: .good, now: tomorrow.addingTimeInterval(1))
        #expect(try await scale.newQueue(tomorrow.addingTimeInterval(10)).isEmpty)

        let dayAfter = StudyDay.nextRollover(after: tomorrow, rolloverMinutes: StudyDay.defaultRolloverMinutes).addingTimeInterval(60)
        #expect(try await scale.newQueue(dayAfter) == [successor])
    }

    // Acceptance check 9 at the scheduler level: recovery gates the unlock,
    // and the recovering grade unlocks the pending stage the same day.
    @Test func recoveryUnlocksAPendingStageTheSameDay() async throws {
        let scale = try await scaleFixture(keys: ["C major"], hands: ["Right hand"], tempos: ["60 BPM", "63 BPM", "66 BPM"])
        defer { scale.cleanUp() }
        let s60 = try await scale.card("C major · Right hand", 0)
        let s63 = try await scale.card("C major · Right hand", 1)
        let s66 = try await scale.card("C major · Right hand", 2)
        var clock = now
        func grade(_ id: UUID, _ rating: ReviewRating) async throws {
            clock = clock.addingTimeInterval(60)
            _ = try await scale.store.submitReview(cardID: id, rating: rating, now: clock)
        }
        try await grade(s60, .easy)
        try await grade(s63, .good)
        try await grade(s60, .again)
        try await grade(s63, .easy)
        #expect(try await scale.state().cards[s66]?.isLocked == true)
        try await grade(s60, .good)
        try await grade(s60, .hard)
        try await grade(s60, .good)
        #expect(try await !scale.eligible(s66, clock))
        try await grade(s60, .good)
        #expect(try await scale.state().cards[s66]?.isLocked == false)
        #expect(try await scale.eligible(s66, clock.addingTimeInterval(1)))
        #expect(try await scale.newQueue(clock.addingTimeInterval(1)) == [s66])
    }

    // Acceptance check 11: practice reviews do not hold back a sibling
    // setup, which keeps one new card per study day among its own cards.
    @Test func practiceReviewsDoNotHoldBackAOnePerDaySetup() async throws {
        let scale = try await scaleFixture(extraTemplates: ["Name the notes", "Hear the scale"])
        defer { scale.cleanUp() }
        let practice = Set(try await scale.state().cards.filter { !$0.value.isLocked }.map(\.key))
        let first = try await scale.newQueue(now)
        let siblings = first.subtracting(practice)
        #expect(first.isSuperset(of: practice))
        #expect(siblings.count == 1, "one of the two one-per-day setups")
        let sibling = try #require(siblings.first)

        _ = try await scale.store.submitReview(cardID: try await scale.card("C major · Right hand", 0), rating: .good, now: now)
        #expect(try await scale.eligible(sibling, now.addingTimeInterval(5)))
        _ = try await scale.store.submitReview(cardID: sibling, rating: .good, now: now.addingTimeInterval(10))
        // Reviews from other setups do not hold back practice cards either.
        let later = now.addingTimeInterval(20)
        let queue = try await scale.newQueue(later)
        #expect(queue == practice.subtracting([try await scale.card("C major · Right hand", 0)]))
        let tomorrow = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes).addingTimeInterval(60)
        #expect(try await scale.newQueue(tomorrow).subtracting(practice).count == 1)
    }

    @Test func deckLimitOnlyAdmitsUpToTheDeckLimitWithoutWaitingCards() async throws {
        let unlimited = try await scaleFixture(limit: .deckLimitOnly)
        defer { unlimited.cleanUp() }
        #expect(try await unlimited.newQueue(now).count == 4)
        #expect(try await unlimited.store.practiceIntroductionCounts(asOf: now) == .init(waiting: 0, locked: 8))

        let limited = try await scaleFixture(limit: .deckLimitOnly, deckLimit: 3)
        defer { limited.cleanUp() }
        #expect(try await limited.newQueue(now).count == 3)
        #expect(try await limited.store.dueCount(asOf: now) == 3)
        // Held by the deck's limit, not the item allowance.
        #expect(try await limited.store.practiceIntroductionCounts(asOf: now) == .init(waiting: 0, locked: 8))
    }

    @Test func cardsHeldByTheItemAllowanceDoNotUseTheDeckAllowance() async throws {
        let scale = try await scaleFixture(keys: fullKeys, hands: fullHands, tempos: ["60 BPM", "63 BPM"], deckLimit: 3)
        defer { scale.cleanUp() }
        let window = Set(try await scale.state().cards.filter { ($0.value.introductionRank) < 6 }.map(\.key))
        let queue = try await scale.newQueue(now)
        #expect(queue.count == 3)
        #expect(queue.isSubset(of: window))
        #expect(try await scale.store.dueCount(asOf: now) == 3)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: now) == .init(waiting: 30, locked: 36))
    }

    @Test func onePerDayProgressionKeepsTheSharedRuleWithoutLockedCandidates() async throws {
        let scale = try await scaleFixture(limit: nil)
        defer { scale.cleanUp() }
        let state = try await scale.state()
        let queue = try await scale.newQueue(now)
        #expect(queue.count == 1)
        let first = try #require(queue.first)
        #expect(state.cards[first]?.isLocked == false)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: now) == .init(waiting: 0, locked: 8))
        _ = try await scale.store.submitReview(cardID: first, rating: .easy, now: now)
        // The unlock waits for a later day under the shared rule.
        #expect(try await scale.newQueue(now.addingTimeInterval(10)).isEmpty)
        let tomorrow = StudyDay.nextRollover(after: now, rolloverMinutes: StudyDay.defaultRolloverMinutes).addingTimeInterval(60)
        let next = try await scale.newQueue(tomorrow)
        #expect(next.count == 1)
        #expect(try await scale.state().cards[try #require(next.first)]?.isLocked == false)
    }

    @Test func practiceAllowanceIsIgnoredForSharedFamiliesButLocksApply() async throws {
        let scale = try await scaleFixture()
        defer { scale.cleanUp() }
        // A Context Example envelope gives the item a shared family.
        let metadata = FieldDef(name: "Context provenance", type: .text)
        var type = scale.type
        type.fields.append(metadata)
        _ = try await scale.store.updateItemType(type)
        var item = scale.item
        let json = String(decoding: try JSONSerialization.data(withJSONObject: [
            "format": "neoanki-context-example", "groupID": UUID().uuidString,
            "target": ["expression": "scale", "language": "en"],
        ]), as: UTF8.self)
        item.fields.append(.init(fieldID: metadata.id, value: .text(json)))
        _ = try await scale.store.updateItem(item, now: practiceBase)
        let queue = try await scale.newQueue(now)
        #expect(queue.count == 1)
        #expect(try await scale.state().cards[try #require(queue.first)]?.isLocked == false)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: now) == .init(waiting: 0, locked: 8))
    }

    @Test func synchronizedReviewsAndSetupEditsRefreshTheProjection() async throws {
        let scale = try await scaleFixture()
        defer { scale.cleanUp() }
        let first = try await scale.card("C major · Right hand", 0)
        let successor = try await scale.card("C major · Right hand", 1)
        #expect(try await !scale.eligible(successor, now))
        // A review arriving through sync unlocks the successor.
        try await scale.store.applySynchronizedReview(ReviewLog(
            cardID: first, reviewedAt: now, rating: .easy, elapsedDays: 0, scheduledDays: 0,
            phaseBefore: .new, durationMs: 1_000))
        #expect(try await scale.state().cards[successor]?.isLocked == false)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: now).locked == 7)

        // Turning progression off makes every stage available; with one per
        // study day the item introduces one card.
        var type = scale.type
        type.templates[0].cardCreation?.progression = nil
        type.templates[0].cardCreation?.newCardsFromOneItem = nil
        _ = try await scale.store.updateItemType(type)
        #expect(try await scale.store.practiceSetupStates(itemID: scale.item.id).isEmpty)
        #expect(try await scale.store.practiceIntroductionCounts(asOf: now) == .init())
        #expect(try await scale.store.practiceSetupState(forCardID: first) == nil)
    }

    @Test func practiceEligibilityStaysIndexBounded() async throws {
        let scale = try await scaleFixture(keys: fullKeys, hands: fullHands, tempos: fullTempos)
        defer { scale.cleanUp() }
        let database = await scale.store.database
        let day = try await scale.store.studyDayKey(asOf: now)
        let card = try await scale.card("D major · Right hand", 0)
        let single = try await database.newCardEligibilityQueryPlan(cardID: card, scope: .all, asOf: now, studyDay: day)
        let all = try await database.dueEligibilityQueryPlan(scope: .all, asOf: now, studyDay: day)
        for plan in [single, all] {
            #expect(!plan.isEmpty)
            #expect(!plan.contains { $0.contains("SCAN practice") || $0.contains("SCAN study_practice_cards") }, "\(plan)")
            #expect(!plan.contains { $0.contains("SCAN peer_card") }, "\(plan)")
        }
        #expect(!single.contains { $0.hasPrefix("SCAN cards") }, "\(single)")
    }

    @Test func ordinaryLibrariesKeepAnEmptyProjection() async throws {
        let root = TestTemporaryDirectory.url.appendingPathComponent("practice-ordinary-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ItemStore(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await store.bootstrap()
        let basic = try await store.defaultItemType()
        let item = Item(itemTypeID: basic.id, fields: [
            .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Q")),
            .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("A")),
        ])
        _ = try await store.createItem(item, now: practiceBase)
        let card = try #require(try await store.fetchDueCards(asOf: now).first)
        _ = try await store.submitReview(cardID: card.id, rating: .good, now: now)
        #expect(try await store.dueCount(asOf: now.addingTimeInterval(1)) >= 0)
        let database = await store.database
        #expect(try await !database.hasPracticeCards())
        #expect(try await database.pendingPracticeItemCountForTesting() == 0)
        #expect(try await store.practiceSetupState(forCardID: card.id) == nil)
    }

    // MARK: - Admission reasons

    /// The batch answer, checked against the one-card path for every card.
    private func admission(_ scale: ScaleFixture, _ ids: [UUID], scope: DeckScope = .allDecks,
                           at instant: Date) async throws -> [UUID: PracticeAdmissionReason] {
        let batch = try await scale.store.practiceAdmission(cardIDs: ids, scope: scope, asOf: instant)
        #expect(batch.count == Set(ids).count)
        for id in ids {
            let single = try await scale.store.practiceAdmission(cardIDs: [id], scope: scope, asOf: instant)
            #expect(single[id] == batch[id], "card \(id)")
            let eligible = try await scale.store.isNewStudyCardEligible(cardID: id, scope: scope, asOf: instant)
            #expect(eligible == (batch[id] == .availableNow), "card \(id)")
        }
        return batch
    }

    @Test func admissionNamesTheAllowanceLockAndNewState() async throws {
        let scale = try await scaleFixture(limit: .perStudyDay(2))
        defer { scale.cleanUp() }
        let cRight = try await scale.card("C major · Right hand", 0)
        let cLeft = try await scale.card("C major · Left hand", 0)
        let gRight = try await scale.card("G major · Right hand", 0)
        let gLeft = try await scale.card("G major · Left hand", 0)
        let successor = try await scale.card("C major · Right hand", 1)
        let all = Array(try await scale.state().cards.keys)
        let before = try await admission(scale, all, at: now)
        #expect(before[cRight] == .availableNow)
        #expect(before[cLeft] == .availableNow)
        #expect(before[gRight] == .otherVariationsFirst)
        #expect(before[gLeft] == .otherVariationsFirst)
        #expect(before[successor] == .locked)
        #expect(before.values.filter { $0 == .locked }.count == 8)

        _ = try await scale.store.submitReview(cardID: cRight, rating: .easy, now: now)
        _ = try await scale.store.submitReview(cardID: cLeft, rating: .good, now: now.addingTimeInterval(1))
        let later = now.addingTimeInterval(10)
        let after = try await admission(scale, all, at: later)
        #expect(after[cRight] == .notNew)
        #expect(after[cLeft] == .notNew)
        #expect(after[gRight] == .itemAllowanceUsed)
        #expect(after[successor] == .itemAllowanceUsed)
        let missing = UUID()
        #expect(try await scale.store.practiceAdmission(cardIDs: [missing], scope: .allDecks, asOf: later) == [missing: .other])
    }

    @Test func admissionNamesTheDeckLimit() async throws {
        let scale = try await scaleFixture(limit: .perStudyDay(2), deckLimit: 1)
        defer { scale.cleanUp() }
        let window = [try await scale.card("C major · Right hand", 0), try await scale.card("C major · Left hand", 0)]
        let reasons = try await admission(scale, window + [try await scale.card("G major · Right hand", 0)], at: now)
        #expect(Set(window.compactMap { reasons[$0] }) == [.availableNow, .deckLimit])
        #expect(reasons[try await scale.card("G major · Right hand", 0)] == .otherVariationsFirst)
    }

    @Test func admissionReportsOtherHolds() async throws {
        let scale = try await scaleFixture(limit: .perStudyDay(2))
        defer { scale.cleanUp() }
        let cRight = try await scale.card("C major · Right hand", 0)
        let cLeft = try await scale.card("C major · Left hand", 0)
        // Out of scope.
        #expect(try await admission(scale, [cRight], scope: .unassigned, at: now)[cRight] == .other)
        // Not yet due.
        #expect(try await admission(scale, [cRight], at: practiceBase.addingTimeInterval(-60))[cRight] == .other)
        // Suspended: the next card in rank takes its slot.
        try await scale.store.database.execute("UPDATE cards SET is_suspended = 1 WHERE id = ?;",
                                               bindings: [.text(cRight.uuidString)])
        let reasons = try await admission(scale, [cRight, cLeft, try await scale.card("G major · Right hand", 0)], at: now)
        #expect(reasons[cRight] == .other)
        #expect(reasons[try await scale.card("G major · Right hand", 0)] == .availableNow)

        // A one-per-day progression setup's family hold is `.other`.
        let shared = try await scaleFixture(limit: nil)
        defer { shared.cleanUp() }
        let firstStages = Array(try await shared.state().cards.filter { !$0.value.isLocked }.map(\.key))
        let held = try await admission(shared, firstStages, at: now)
        #expect(held.values.filter { $0 == .availableNow }.count == 1)
        #expect(held.values.filter { $0 == .other }.count == 3)
    }

    @Test func versionFortyThreeLibrariesGainThePracticeProjection() async throws {
        let root = TestTemporaryDirectory.url.appendingPathComponent("practice-v43-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fresh = root.appendingPathComponent("fresh.sqlite")
        let upgraded = root.appendingPathComponent("upgraded.sqlite")
        do {
            let database = try SQLiteDatabase(path: fresh)
            try await database.migrate()
            let other = try SQLiteDatabase(path: upgraded)
            try await other.migrate()
            for name in practiceObjectNames(at: upgraded) where name.type == "trigger" {
                try await other.execute("DROP TRIGGER \(name.name);")
            }
            for table in ["study_practice_cards", "study_practice_dirty_items", "study_practice_state"] {
                try await other.execute("DROP TABLE \(table);")
            }
            try await other.execute("UPDATE schema_version SET version = 43;")
        }
        #expect(practiceObjectNames(at: upgraded).isEmpty)
        let store = try ItemStore(databaseURL: upgraded)
        try await store.bootstrap()
        #expect(practiceObjectNames(at: upgraded) == practiceObjectNames(at: fresh))
        #expect(practiceObjectNames(at: fresh).count == 15)
    }
}

extension SQLiteDatabase {
    fileprivate func pendingPracticeItemCountForTesting() throws -> Int {
        Int(try query("SELECT COUNT(*) AS count FROM study_practice_dirty_items;").first?["count"] as? Int64 ?? -1)
    }
}

private struct SchemaObject: Hashable, Comparable {
    let type: String
    let name: String
    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.type, lhs.name) < (rhs.type, rhs.name) }
}

private func practiceObjectNames(at url: URL) -> [SchemaObject] {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_close(handle) }
    var statement: OpaquePointer?
    let sql = "SELECT type, name FROM sqlite_master WHERE name LIKE '%study_practice%';"
    guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(statement) }
    var names: [SchemaObject] = []
    while sqlite3_step(statement) == SQLITE_ROW {
        names.append(SchemaObject(type: String(cString: sqlite3_column_text(statement, 0)),
                                  name: String(cString: sqlite3_column_text(statement, 1))))
    }
    return names.sorted()
}

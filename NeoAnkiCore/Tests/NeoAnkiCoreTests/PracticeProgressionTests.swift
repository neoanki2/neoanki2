import Foundation
import Testing
@testable import NeoAnkiCore

/// Pure replay rules for practice progression. Scheduler and persistence
/// behavior is covered separately; these pin the unlock, recovery, and
/// introduction-order rules of `docs/proposals/practice-progression.md`.
struct PracticeProgressionTests {
    struct Fixture {
        let keyColumn = FieldDef(name: "Key", type: .text)
        let handColumn = FieldDef(name: "Hand", type: .text)
        let bpmColumn = FieldDef(name: "BPM", type: .number)
        let keys: ItemList
        let hands: ItemList
        let tempos: ItemList
        let type: ItemType
        let template: Template
        let item: Item

        init(keys keyNames: [String] = ["C major", "G major"],
             hands handNames: [String] = ["Right hand", "Left hand"],
             tempos bpms: [Double] = [60, 63, 66],
             sharedHands: Bool = false,
             progression: Bool = true,
             limit: ItemIntroductionLimit? = .perStudyDay(6)) {
            let keyColumn = keyColumn, handColumn = handColumn, bpmColumn = bpmColumn
            keys = ItemList(name: "Key", columns: [keyColumn], sharedRows: keyNames.map {
                ItemListRow(values: [FieldValue(fieldID: keyColumn.id, value: .text($0))])
            })
            hands = ItemList(name: "Hand", columns: [handColumn], sharedRows: handNames.map {
                ItemListRow(values: [FieldValue(fieldID: handColumn.id, value: .text($0))])
            })
            tempos = ItemList(name: "Tempos", columns: [bpmColumn], sharedRows: bpms.map {
                ItemListRow(values: [FieldValue(fieldID: bpmColumn.id, value: .number($0))])
            })
            var template = BuiltInItemTypes.basic.templates[0]
            template.cardCreation = CardCreation(
                listIDs: [keys.id, hands.id, tempos.id],
                progression: progression
                    ? PracticeProgressionSettings(listID: tempos.id, sharedProgressListIDs: sharedHands ? [hands.id] : [])
                    : nil,
                newCardsFromOneItem: limit
            )
            self.template = template
            var type = BuiltInItemTypes.basic
            type.templates = [template]
            type.lists = [keys, hands, tempos]
            self.type = type
            item = Item(itemTypeID: type.id, fields: [])
        }

        var cards: [Card] { CardGenerator.cards(for: item, type: type, deterministicIDs: true) }

        func card(_ key: String, _ hand: String, _ bpm: Double) -> Card {
            cards.first { card in
                func label(_ list: ItemList) -> String {
                    let row = card.rowSelections.first { $0.listID == list.id }!.rowID
                    return PracticeProgression.rowLabel(list.sharedRows!.first { $0.id == row }!, in: list)
                }
                return label(keys) == key && label(hands) == hand && label(tempos) == "\(Int(bpm)) BPM"
            }!
        }

        func evaluate(_ reviews: [(Card, ReviewRating)], start: Date = Date(timeIntervalSince1970: 1_000_000)) -> PracticeSetupState {
            var byCard: [UUID: [PracticeProgression.Review]] = [:]
            for (offset, entry) in reviews.enumerated() {
                byCard[entry.0.id, default: []].append(.init(id: UUID(), reviewedAt: start.addingTimeInterval(Double(offset) * 60),
                                                            sequence: Int64(offset), rating: entry.1))
            }
            return PracticeProgression.evaluate(template: template, type: type, item: item, cards: cards.map {
                .init(id: $0.id, rowSelections: $0.rowSelections, reviews: byCard[$0.id] ?? [])
            })
        }
    }

    @Test func freshSetupMakesEveryFirstStageAvailableAndLocksTheRest() {
        let fixture = Fixture(keys: (1...12).map { "Key \($0)" }, hands: ["Right", "Left", "Together"],
                              tempos: [60, 63, 66, 69, 72, 76, 80])
        let state = PracticeProgression.preview(template: fixture.template, type: fixture.type, item: fixture.item)
        #expect(state.cardCount == 252)
        #expect(state.tracks.count == 36)
        #expect(state.availableCount == 36)
        #expect(state.lockedCount == 216)
        #expect(state.tracks.first?.label == "Key 1 · Right")
        #expect(state.tracks.first?.stages.map(\.label) == ["60 BPM", "63 BPM", "66 BPM", "69 BPM", "72 BPM", "76 BPM", "80 BPM"])
    }

    @Test func sharedProgressFoldsHandsIntoOneTrackPerKey() {
        let fixture = Fixture(keys: (1...12).map { "Key \($0)" }, hands: ["Right", "Left", "Together"],
                              tempos: [60, 63, 66, 69, 72, 76, 80], sharedHands: true)
        let state = PracticeProgression.preview(template: fixture.template, type: fixture.type, item: fixture.item)
        #expect(state.tracks.count == 12)
        #expect(state.availableCount == 36)
        #expect(state.tracks[0].stages[0].cardIDs.count == 3)
        #expect(state.tracks[0].label == "Key 1")
    }

    @Test func easyUnlocksOnlyTheNextStageOfThatTrack() {
        let fixture = Fixture()
        let c60 = fixture.card("C major", "Right hand", 60)
        let state = fixture.evaluate([(c60, .easy)])
        #expect(state.cards[fixture.card("C major", "Right hand", 63).id]?.isLocked == false)
        #expect(state.cards[fixture.card("C major", "Right hand", 66).id]?.isLocked == true)
        #expect(state.cards[fixture.card("C major", "Left hand", 63).id]?.isLocked == true)
        #expect(state.cards[fixture.card("G major", "Right hand", 63).id]?.isLocked == true)
    }

    @Test func twoCleanAttemptsInARowQualifyRegardlessOfDays() {
        let fixture = Fixture()
        let c60 = fixture.card("C major", "Right hand", 60)
        let c63 = fixture.card("C major", "Right hand", 63).id
        #expect(fixture.evaluate([(c60, .good)]).cards[c63]?.isLocked == true)
        // Both attempts one minute apart, on the same study day.
        #expect(fixture.evaluate([(c60, .good), (c60, .good)]).cards[c63]?.isLocked == false)
        #expect(fixture.evaluate([(c60, .good), (c60, .hard), (c60, .good)]).cards[c63]?.isLocked == true)
    }

    @Test func sharedProgressEasyOnAnyHandUnlocksEveryHand() {
        let fixture = Fixture(sharedHands: true)
        let state = fixture.evaluate([(fixture.card("C major", "Left hand", 60), .easy)])
        #expect(state.cards[fixture.card("C major", "Right hand", 63).id]?.isLocked == false)
        #expect(state.cards[fixture.card("C major", "Left hand", 63).id]?.isLocked == false)
        #expect(state.cards[fixture.card("G major", "Left hand", 63).id]?.isLocked == true)
    }

    @Test func againPausesUnlocksAndTwoCleanAttemptsInARowRecover() {
        let fixture = Fixture()
        let c60 = fixture.card("C major", "Right hand", 60)
        let c63 = fixture.card("C major", "Right hand", 63)
        let c66 = fixture.card("C major", "Right hand", 66).id
        let paused: [(Card, ReviewRating)] = [(c60, .easy), (c63, .good), (c60, .again), (c63, .easy)]
        let pending = fixture.evaluate(paused)
        #expect(pending.cards[c63.id]?.isLocked == false)
        #expect(pending.cards[c66]?.isLocked == true)
        #expect(pending.track(containing: c66)?.stages[2].status == .pendingRecovery(stages: [0]))
        #expect(fixture.evaluate(paused + [(c60, .good), (c60, .hard), (c60, .good)]).cards[c66]?.isLocked == true)
        #expect(fixture.evaluate(paused + [(c60, .good), (c60, .good)]).cards[c66]?.isLocked == false)
    }

    @Test func reviewedStagesStayUnlockedAndUnusedUnlocksRelockWhenEvidenceDisappears() {
        let fixture = Fixture()
        let c63 = fixture.card("C major", "Right hand", 63)
        // Undo removed the Easy at 60, but 63 has its own review.
        #expect(fixture.evaluate([(c63, .good)]).cards[c63.id]?.isLocked == false)
        #expect(fixture.evaluate([]).cards[c63.id]?.isLocked == true)
    }

    @Test func variationsComeFirstThenEarnedStagesInUnlockOrder() {
        let fixture = Fixture()
        let state = fixture.evaluate([(fixture.card("G major", "Left hand", 60), .easy),
                                      (fixture.card("C major", "Right hand", 60), .easy)])
        let ranked = state.cards.values.filter { !$0.isLocked }.sorted { $0.introductionRank < $1.introductionRank }
        let firstStages = ranked.prefix(4).map(\.stageIndex)
        #expect(firstStages == [0, 0, 0, 0])
        #expect(ranked[0].cardID == fixture.card("C major", "Right hand", 60).id)
        #expect(ranked[1].cardID == fixture.card("C major", "Left hand", 60).id)
        #expect(ranked[4].cardID == fixture.card("G major", "Left hand", 63).id)
        #expect(ranked[5].cardID == fixture.card("C major", "Right hand", 63).id)
    }

    @Test func changesDescribeProgressUnlockPauseAndResume() {
        let fixture = Fixture()
        let c60 = fixture.card("C major", "Right hand", 60)
        let c63 = fixture.card("C major", "Right hand", 63)
        func change(_ before: [(Card, ReviewRating)], _ grade: (Card, ReviewRating)) -> [PracticeProgressionChange] {
            let old = fixture.evaluate(before).track(containing: grade.0.id)!
            let new = fixture.evaluate(before + [grade]).track(containing: grade.0.id)!
            return PracticeProgressionChange.changes(from: old, to: new, gradedCardID: grade.0.id)
        }
        #expect(change([], (c60, .good)) == [.cleanAttempt(stage: 0, count: 1, required: 2)])
        #expect(change([(c60, .good)], (c60, .good)) == [.unlocked(stage: 1)])
        #expect(change([(c60, .easy), (c63, .good)], (c60, .again)) == [.paused(atStage: 0)])
        let paused: [(Card, ReviewRating)] = [(c60, .easy), (c63, .good), (c60, .again)]
        #expect(change(paused, (c63, .easy)) == [.pendingRecovery(stage: 2, recoveringStages: [0])])
        #expect(change(paused + [(c63, .easy), (c60, .good)], (c60, .good)) == [.resumed(unlocked: [2])])
    }

    @Test func practiceAllowanceWithoutProgressionKeepsEveryCardAvailable() {
        let fixture = Fixture(progression: false)
        let state = PracticeProgression.preview(template: fixture.template, type: fixture.type, item: fixture.item)
        #expect(state.lockedCount == 0)
        #expect(state.tracks.count == 12)
        #expect(PracticeProgression.applies(to: fixture.template))
    }

    @Test func settingsRoundTripAndStayAbsentByDefault() throws {
        let plain = try JSONEncoder().encode(CardCreation(listIDs: [UUID()]))
        #expect(!String(decoding: plain, as: UTF8.self).contains("progression"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("newCardsFromOneItem"))
        #expect(CardCreation(newCardsFromOneItem: .onePerStudyDay).newCardsFromOneItem == nil)
        for limit in [ItemIntroductionLimit.perStudyDay(6), .deckLimitOnly] {
            let creation = CardCreation(listIDs: [UUID()], progression: .init(listID: UUID(), cleanAttempt: "Even notes"),
                                        newCardsFromOneItem: limit)
            let decoded = try JSONDecoder().decode(CardCreation.self, from: JSONEncoder().encode(creation))
            #expect(decoded == creation)
        }
    }
}

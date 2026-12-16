import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@Suite struct PracticeLadderStarterTests {
    private func ladder() throws -> (draft: ItemTypeStudioDraft, type: ItemType) {
        let draft = ItemTypeStarter.practiceLadder.makeDraft()
        return (draft, try draft.candidateItemType())
    }

    private func scale(_ type: ItemType) -> Item {
        let exercise = type.fields.first { $0.name == "Exercise" }!.id
        return Item(itemTypeID: type.id, fields: [.init(fieldID: exercise, value: .text("Major scale"))])
    }

    @Test func oneItemPreparesTheWholeLadderWithNoFurtherSetup() throws {
        let (draft, type) = try ladder()
        #expect(draft.validationIssues.isEmpty)
        #expect(type.lists.map(\.name) == ["Key", "Hand", "Tempo"])
        #expect(type.lists.map { $0.sharedRows?.count } == [12, 3, 7])
        let play = try #require(type.templates.first)
        #expect(play.name == "Play")
        #expect(play.response == .onYourOwn)
        let creation = try #require(play.cardCreation)
        #expect(creation.progression?.listID == type.lists[2].id)
        #expect(creation.progression?.sharedProgressListIDs == [])
        #expect(creation.progression?.cleanAttempt == "Correct notes, even rhythm, steady pulse at the shown tempo")
        #expect(creation.introductionLimit == .perStudyDay(6))

        let item = scale(type)
        #expect(CardGenerator.cards(for: item, type: type).count == 252)
        let state = PracticeProgression.preview(template: play, type: type, item: item)
        #expect(state.tracks.count == 36)
        #expect(state.availableCount == 36)
        #expect(state.lockedCount == 216)
        #expect(state.tracks.first?.label == "C major · Right hand")
        #expect(state.tracks.first?.stages.map(\.label) == ["60 BPM", "63 BPM", "66 BPM", "69 BPM", "72 BPM", "76 BPM", "80 BPM"])
    }

    @Test func promptShowsExerciseKeyHandAndTempoWithNotesAsTheAnswer() throws {
        let (_, type) = try ladder()
        let play = type.templates[0]
        let columns = Dictionary(uniqueKeysWithValues: type.lists.flatMap(\.columns).map { ($0.id, $0.name) })
        let fields = Dictionary(uniqueKeysWithValues: type.fields.map { ($0.id, $0.name) })
        let names = play.components.map { component -> String in
            guard case let .field(id) = component.source else { return "" }
            return fields[id] ?? columns[id] ?? ""
        }
        #expect(names == ["Exercise", "Key", "Hand", "BPM", "Practice Notes"])
        #expect(play.components.last?.purpose == .expectedAnswer)
        #expect(play.components.last?.presentation.reveal == .hiddenUntilAnswer)
    }

    @Test func removingTheTempoListReturnsTheSetupToVariations() {
        var draft = ItemTypeStarter.practiceLadder.makeDraft()
        let kept = draft.lists.prefix(2).map(\.id)
        draft.removeList(id: draft.lists[2].id)
        #expect(draft.cardSetups[0].cardCreation?.listIDs == kept)
        #expect(draft.cardSetups[0].cardCreation?.progression == nil)
        // Like a removed field, the prompt's BPM mapping needs repair before Save.
        #expect(draft.validationIssues.map(\.message) == ["Choose an existing field."])
    }

    @Test func copiesShareThePortableSchema() throws {
        let first = try ItemTypeStarter.practiceLadder.makeDraft().candidateItemType()
        let second = try ItemTypeStarter.practiceLadder.makeDraft().candidateItemType()
        #expect(Set(first.lists.map(\.id)).isDisjoint(with: second.lists.map(\.id)))
        #expect(try first.portableSchemaDigest() == second.portableSchemaDigest())
    }
}

@Suite struct PracticeProgressionAuthoringTests {
    private let key = ItemList(name: "Key", columns: [FieldDef(name: "Key", type: .text)])
    private let hand = ItemList(name: "Hand", columns: [FieldDef(name: "Hand", type: .text)])
    private let tempo = ItemList(name: "Tempo", columns: [FieldDef(name: "BPM", type: .number)])
    private var lists: [ItemList] { [key, hand, tempo] }
    private var flat: CardCreation { CardCreation(listIDs: [key.id, hand.id, tempo.id]) }

    @Test func listsAreVariationsUntilOneBecomesTheProgression() {
        #expect(lists.map { PracticeProgressionAuthoring.role(of: $0.id, in: flat) } == [.variation, .variation, .variation])
        let edit = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: flat, lists: lists)
        #expect(edit.creation.progression?.listID == tempo.id)
        #expect(PracticeProgressionAuthoring.role(of: tempo.id, in: edit.creation) == .progression)

        // At most one Progression list: choosing another moves the role.
        let moved = PracticeProgressionAuthoring.setRole(.progression, for: hand.id, in: edit.creation, lists: lists)
        #expect(moved.creation.progression?.listID == hand.id)
        #expect(PracticeProgressionAuthoring.role(of: tempo.id, in: moved.creation) == .variation)
        #expect(moved.note == nil)

        let cleared = PracticeProgressionAuthoring.setRole(.variation, for: hand.id, in: moved.creation, lists: lists)
        #expect(cleared.creation.progression == nil)
        // The allowance the author now has stays until they change it.
        #expect(cleared.creation.introductionLimit == .perStudyDay(6))
    }

    @Test func enablingProgressionOnOnePerDaySwitchesToUpToSixAndSaysWhy() {
        let edit = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: flat, lists: lists)
        #expect(edit.creation.introductionLimit == .perStudyDay(6))
        #expect(edit.note == "Switched to Up to 6 per study day. With One per study day, only one Key and Hand combination would start each day, and an earned Tempo stage could not join the same session.")

        let deck = PracticeProgressionAuthoring.setLimit(.deckLimitOnly, in: flat)
        let kept = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: deck, lists: lists)
        #expect(kept.creation.introductionLimit == .deckLimitOnly)
        #expect(kept.note == nil)
    }

    @Test func sharingAppliesOnlyToVariationListsInAuthoredOrder() {
        let progression = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: flat, lists: lists).creation
        var shared = PracticeProgressionAuthoring.setSharing(.sharesProgress, for: hand.id, in: progression)
        shared = PracticeProgressionAuthoring.setSharing(.sharesProgress, for: key.id, in: shared)
        #expect(shared.progression?.sharedProgressListIDs == [key.id, hand.id])
        #expect(PracticeProgressionAuthoring.setSharing(.sharesProgress, for: tempo.id, in: shared) == shared)
        let separate = PracticeProgressionAuthoring.setSharing(.advancesSeparately, for: key.id, in: shared)
        #expect(separate.progression?.sharedProgressListIDs == [hand.id])
        // Without a Progression list there is nothing to share.
        #expect(PracticeProgressionAuthoring.setSharing(.sharesProgress, for: hand.id, in: flat) == flat)

        // Making a shared list the Progression list drops its sharing.
        let swapped = PracticeProgressionAuthoring.setRole(.progression, for: hand.id, in: separate, lists: lists).creation
        #expect(swapped.progression?.sharedProgressListIDs == [])
    }

    @Test func deselectingAListClearsItsRoleAndSharing() {
        var creation = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: flat, lists: lists).creation
        creation = PracticeProgressionAuthoring.setSharing(.sharesProgress, for: hand.id, in: creation)
        let withoutHand = PracticeProgressionAuthoring.setSelected(false, list: hand, in: creation)
        #expect(withoutHand.listIDs == [key.id, tempo.id])
        #expect(withoutHand.progression?.sharedProgressListIDs == [])
        let withoutTempo = PracticeProgressionAuthoring.setSelected(false, list: tempo, in: withoutHand)
        #expect(withoutTempo.progression == nil)
        #expect(PracticeProgressionAuthoring.useItemOnly(creation).progression == nil)
        var template = BuiltInItemTypes.basic.templates[0]
        template.cardCreation = withoutHand
        let type = ItemType(name: "Scale", fields: BuiltInItemTypes.basic.fields, templates: [template], lists: lists)
        #expect(throws: Never.self) { try ItemTypeValidation.validate(type) }
    }

    @Test func limitsClampAndStoreOnlyNonDefaultValues() {
        #expect(PracticeProgressionAuthoring.setLimit(.perStudyDay, count: 0, in: flat).introductionLimit == .perStudyDay(1))
        #expect(PracticeProgressionAuthoring.setLimit(.perStudyDay, count: 5000, in: flat).introductionLimit == .perStudyDay(999))
        #expect(PracticeProgressionAuthoring.setLimit(.perStudyDay, in: flat).introductionLimit == .perStudyDay(6))
        let one = PracticeProgressionAuthoring.setLimit(.onePerStudyDay, in: PracticeProgressionAuthoring.setLimit(.deckLimitOnly, in: flat))
        #expect(one.newCardsFromOneItem == nil)
        #expect(ItemIntroductionLimitChoice.allCases.map { $0.title(count: 6) } == [
            "One per study day", "Up to 6 per study day", "Deck limit only",
        ])
    }

    @Test func cleanAttemptKeepsTypingAndDropsBlankText() {
        let creation = PracticeProgressionAuthoring.setRole(.progression, for: tempo.id, in: flat, lists: lists).creation
        let typed = PracticeProgressionAuthoring.setCleanAttempt("Even rhythm ", in: creation)
        #expect(typed.progression?.cleanAttempt == "Even rhythm ")
        #expect(PracticeProgressionAuthoring.setCleanAttempt("  ", in: typed).progression?.cleanAttempt == nil)
        #expect(PracticeProgressionAuthoring.setCleanAttempt("Ignored", in: flat) == flat)
    }

    @Test func labelsMatchTheDocumentedStrings() {
        #expect(CardCreationListRole.allCases.map(\.title) == ["Variation", "Progression"])
        #expect(CardCreationListRole.allCases.map(\.detail) == ["Available from the start", "Stages unlock through practice"])
        #expect(CardCreationProgressSharing.allCases.map(\.title) == ["Advances separately", "Shares progress"])
        #expect(PracticeProgressionAuthoring.unlockRuleLine == "Unlock next stage: Easy or two clean performances in a row")
    }
}

@Suite struct CardCreationPreviewSummaryTests {
    @Test func theLadderPreviewNamesCountsStagesAndSamples() throws {
        let draft = ItemTypeStarter.practiceLadder.makeDraft()
        let summary = try #require(CardCreationPreviewSummary.make(setup: draft.cardSetups[0], draft: draft))
        #expect(summary.headline == "252 cards · 36 tracks · 36 available · 216 locked")
        #expect(summary.stageOrder == "60 → 63 → 66 → 69 → 72 → 76 → 80 BPM")
        #expect(summary.samples == [
            "C major · Right hand · 60 BPM · Available",
            "C major · Right hand · 63 BPM · Locked",
            "C major · Left hand · 60 BPM · Available",
        ])
    }

    @Test func sharedProgressFoldsHandsIntoKeyTracks() throws {
        var draft = ItemTypeStarter.practiceLadder.makeDraft()
        let hand = draft.lists[1].id
        let creation = try #require(draft.cardSetups[0].cardCreation)
        draft.cardSetups[0].cardCreation = PracticeProgressionAuthoring.setSharing(.sharesProgress, for: hand, in: creation)
        let summary = try #require(CardCreationPreviewSummary.make(setup: draft.cardSetups[0], draft: draft))
        #expect(summary.headline == "252 cards · 12 tracks · 36 available · 216 locked")
        #expect(summary.samples.first == "C major · Right hand · 60 BPM · Available")
        #expect(summary.samples.last == "G major · Right hand · 60 BPM · Available")
    }

    @Test func withoutProgressionOnlyTheCardCountShows() throws {
        var draft = ItemTypeStarter.practiceLadder.makeDraft()
        let creation = try #require(draft.cardSetups[0].cardCreation)
        let edit = PracticeProgressionAuthoring.setRole(.variation, for: draft.lists[2].id, in: creation, lists: draft.lists)
        draft.cardSetups[0].cardCreation = PracticeProgressionAuthoring.setSelected(false, list: draft.lists[2], in: edit.creation)
        let summary = try #require(CardCreationPreviewSummary.make(setup: draft.cardSetups[0], draft: draft))
        #expect(summary.headline == "36 cards")
        #expect(summary.stageOrder == nil)
        #expect(summary.samples == ["C major · Right hand", "C major · Left hand", "C major · Hands together"])
    }

    @Test func perItemRowsExplainWhereCardsComeFrom() throws {
        var draft = ItemTypeStarter.practiceLadder.makeDraft()
        draft.lists[0].sharedRows = nil
        let summary = try #require(CardCreationPreviewSummary.make(setup: draft.cardSetups[0], draft: draft))
        #expect(summary.headline == "Cards depend on each item")
        #expect(summary.note == "Key rows come from each item.")
    }

    @Test func stageOrderWritesASharedUnitOnceAndShortensLongLadders() {
        #expect(CardCreationPreviewSummary.stageOrder(["60 BPM", "63 BPM"]) == "60 → 63 BPM")
        #expect(CardCreationPreviewSummary.stageOrder(["Slow", "Medium", "Fast"]) == "Slow → Medium → Fast")
        #expect(CardCreationPreviewSummary.stageOrder((1...12).map { "\($0 * 10) BPM" }) == "10 → 20 → 30 … 120 BPM")
        #expect(CardCreationPreviewSummary.stageOrder([]) == nil)
    }
}

@Suite struct CardCreationRowLabelExplanationTests {
    @Test func aNewSharedTempoRowIsNamedByItsLabelAndCount() throws {
        let draft = ItemTypeStarter.practiceLadder.makeDraft()
        let previous = try draft.candidateItemType()
        var updated = previous
        let bpm = updated.lists[2].columns[0].id
        updated.lists[2].sharedRows?.append(ItemListRow(values: [FieldValue(fieldID: bpm, value: .number(84))]))
        let exercise = previous.fields[0].id
        let item = Item(itemTypeID: previous.id, fields: [.init(fieldID: exercise, value: .text("Major scale"))])
        let preview = CardCreationPreview(
            existing: CardGenerator.cards(for: item, type: previous),
            desired: CardGenerator.cards(for: item, type: updated),
            context: CardCreationContext(previousType: previous, updatedType: updated, original: item, updated: item)
        )
        #expect(preview.added == 36)
        #expect(preview.changes.first?.reason == .listRowAdded(list: "Tempo", row: 8, label: "84 BPM"))
        #expect(CardCreationExplanation.lines(for: preview) == [
            "Play: 84 BPM · 36 cards — new Tempo row; they start as new cards.",
        ])

        var removed = previous
        removed.lists[2].sharedRows?.removeFirst()
        let retired = CardCreationPreview(
            existing: CardGenerator.cards(for: item, type: previous),
            desired: CardGenerator.cards(for: item, type: removed),
            context: CardCreationContext(previousType: previous, updatedType: removed, original: item, updated: item)
        )
        #expect(CardCreationExplanation.lines(for: retired) == [
            "Play: 60 BPM · 36 cards — Tempo row removed; their schedules are deleted, recorded reviews are kept.",
        ])
    }
}

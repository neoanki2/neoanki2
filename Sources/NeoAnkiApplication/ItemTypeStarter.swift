import Foundation
import NeoAnkiCore

/// The starter gallery offered when creating an item type. Choosing a starter
/// opens an ordinary, unsaved Studio draft: saving creates an independent,
/// fully editable item type. Starters are never seeded into a library and are
/// not hidden built-ins.
///
/// Portable identity: each recipe is deterministic in name, field order and
/// kinds, and Card setup composition. Portable decks match item types by a
/// UUID-independent schema digest, so an unedited copy made from the same
/// starter in another library is recognized as the same schema on import,
/// while an edited copy is treated as its own revision.
public enum ItemTypeStarter: String, CaseIterable, Identifiable, Sendable {
    case basic
    case definition
    case workedExample
    case diagram
    case procedure
    case quotation
    case listening
    case imageOcclusion
    case practiceLadder

    public var id: String { rawValue }

    /// Starters shown under the gallery's second group.
    public static let gallery: [ItemTypeStarter] = [
        .definition, .workedExample, .diagram, .procedure, .quotation, .listening, .practiceLadder,
    ]

    /// The stable recipe identifier. It is versioned so a future recipe change
    /// is a new starter rather than a silent schema change.
    public var recipeID: String { "neoanki.starter.\(rawValue).v1" }

    public var title: String {
        switch self {
        case .basic: "Basic"
        case .definition: "Definition"
        case .workedExample: "Worked Example"
        case .diagram: "Diagram"
        case .procedure: "Procedure"
        case .quotation: "Quotation"
        case .listening: "Listening"
        case .imageOcclusion: "Image Occlusion"
        case .practiceLadder: "Practice Ladder"
        }
    }

    public var summary: String {
        switch self {
        case .basic: "Front and back. Start from a blank, two-field card."
        case .definition: "Term, definition, and an example. Add the reverse card per item."
        case .workedExample: "A problem, its answer, and the steps that reach it."
        case .diagram: "Hide labeled parts of an image and recall each one."
        case .procedure: "Put the steps of a process back in order, one step per line."
        case .quotation: "Blank out words of a quote, with its author and source."
        case .listening: "Hear a recording, then recall its transcript and meaning."
        case .imageOcclusion: "Hide regions of an image and recall each one."
        case .practiceLadder: "Every key and hand from the start; faster tempos unlock as you play cleanly."
        }
    }

    public var systemImage: String {
        switch self {
        case .basic: "rectangle.on.rectangle"
        case .definition: "character.book.closed"
        case .workedExample: "function"
        case .diagram: "photo.on.rectangle.angled"
        case .procedure: "list.number"
        case .quotation: "quote.opening"
        case .listening: "ear"
        case .imageOcclusion: "rectangle.dashed"
        case .practiceLadder: "metronome"
        }
    }

    public func makeDraft(id: UUID = UUID()) -> ItemTypeStudioDraft {
        switch self {
        case .basic:
            return .new(id: id)
        case .imageOcclusion:
            return .newImageOcclusion(id: id)
        case .definition:
            let term = ItemTypeFieldDraft(name: "Term", type: .text, isRequired: true)
            let definition = ItemTypeFieldDraft(name: "Definition", type: .richText, isRequired: true)
            let example = ItemTypeFieldDraft(name: "Example", type: .richText, isRequired: false)
            let reverse = ItemTypeFieldDraft(name: "Also Ask in Reverse", type: .checkbox, isRequired: false)
            let fields = [term, definition, example, reverse]
            let forward = Self.setup("Term to Definition", .reveal, fields, [
                .init(source: .field(term.id), region: .primary, purpose: .question),
                .init(source: .field(definition.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
                .init(source: .field(example.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer),
            ])
            var backward = Self.setup("Definition to Term", .reveal, fields, [
                .init(source: .field(definition.id), region: .primary, purpose: .question),
                .init(source: .field(term.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
                .init(source: .field(example.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer),
            ])
            // The reverse card is opt-in per item.
            backward.cardCreation = CardCreation(checkedFieldIDs: [reverse.id])
            return .init(id: id, name: title, fields: fields, setups: [forward, backward])
        case .workedExample:
            let problem = ItemTypeFieldDraft(name: "Problem", type: .richText, isRequired: true)
            let answer = ItemTypeFieldDraft(name: "Answer", type: .text, isRequired: true)
            let steps = ItemTypeFieldDraft(name: "Steps", type: .richText, isRequired: false)
            let fields = [problem, answer, steps]
            let solve = Self.setup("Solve", .reveal, fields, [
                .init(source: .field(problem.id), region: .primary, purpose: .question),
                .init(source: .field(answer.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
                .init(source: .field(steps.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer),
            ])
            return .init(id: id, name: title, fields: fields, setups: [solve])
        case .diagram:
            let diagram = ItemTypeFieldDraft(name: "Diagram", type: .imageOcclusion, isRequired: true)
            let labels = ItemTypeFieldDraft(name: "Labels", type: .richText, isRequired: false)
            let fields = [diagram, labels]
            // The starter's known applicable fields make construction infallible.
            var setup = try! CardSetupStarter.imageOcclusion.makeCardSetup(fields: fields)
            setup.name = "Name the Part"
            setup.components.append(.init(source: .field(labels.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer))
            return .init(id: id, name: title, fields: fields, setups: [setup])
        case .procedure:
            let procedure = ItemTypeFieldDraft(name: "Procedure", type: .text, isRequired: true)
            let steps = ItemTypeFieldDraft(name: "Steps", type: .richText, isRequired: true)
            let notes = ItemTypeFieldDraft(name: "Notes", type: .richText, isRequired: false)
            let fields = [procedure, steps, notes]
            let order = Self.setup("Put the Steps in Order", .arrange, fields, [
                .init(source: .field(procedure.id), region: .primary, purpose: .question),
                .init(source: .field(steps.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
                .init(source: .field(notes.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer),
            ])
            return .init(id: id, name: title, fields: fields, setups: [order])
        case .quotation:
            let quote = ItemTypeFieldDraft(name: "Quote", type: .cloze, isRequired: true)
            let author = ItemTypeFieldDraft(name: "Author", type: .text, isRequired: false)
            let source = ItemTypeFieldDraft(name: "Source", type: .text, isRequired: false)
            let fields = [quote, author, source]
            var complete = try! CardSetupStarter.cloze.makeCardSetup(fields: fields)
            complete.name = "Complete the Quote"
            complete.components.append(.init(source: .field(author.id), region: .supporting, purpose: .supporting))
            complete.components.append(.init(source: .field(source.id), region: .supporting, purpose: .supporting))
            return .init(id: id, name: title, fields: fields, setups: [complete])
        case .listening:
            let audio = ItemTypeFieldDraft(name: "Audio", type: .audio, isRequired: true)
            let transcript = ItemTypeFieldDraft(name: "Transcript", type: .richText, isRequired: true)
            let meaning = ItemTypeFieldDraft(name: "Meaning", type: .richText, isRequired: false)
            let fields = [audio, transcript, meaning]
            let listen = Self.setup("Listen and Recall", .reveal, fields, [
                .init(source: .field(audio.id), region: .primary, purpose: .question),
                .init(source: .field(transcript.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
                .init(source: .field(meaning.id), region: .supporting, purpose: .supporting, reveal: .hiddenUntilAnswer),
            ])
            return .init(id: id, name: title, fields: fields, setups: [listen])
        case .practiceLadder:
            return Self.practiceLadder(id: id, title: title)
        }
    }

    /// Lists for the Practice Ladder starter, in authored order.
    public static let practiceLadderKeys = ["C", "G", "D", "A", "E", "B", "F♯", "D♭", "A♭", "E♭", "B♭", "F"]
        .map { "\($0) major" }
    public static let practiceLadderHands = ["Right hand", "Left hand", "Hands together"]
    public static let practiceLadderTempos: [Double] = [60, 63, 66, 69, 72, 76, 80]
    public static let practiceLadderCleanAttempt = "Correct notes, even rhythm, steady pulse at the shown tempo"

    /// Every key and hand is available from the start. Tempo is the
    /// progression, so one item ("Major scale") prepares 12 × 3 × 7 = 252
    /// cards in 36 tracks with no further setup.
    private static func practiceLadder(id: UUID, title: String) -> ItemTypeStudioDraft {
        let exercise = ItemTypeFieldDraft(name: "Exercise", type: .text, isRequired: true)
        let notes = ItemTypeFieldDraft(name: "Practice Notes", type: .richText, isRequired: false)
        let fields = [exercise, notes]
        func list(_ name: String, column: FieldDef, values: [ContentValue]) -> ItemList {
            ItemList(name: name, columns: [column], sharedRows: values.map {
                ItemListRow(values: [FieldValue(fieldID: column.id, value: $0)])
            })
        }
        let keyColumn = FieldDef(name: "Key", type: .text, isRequired: true)
        let handColumn = FieldDef(name: "Hand", type: .text, isRequired: true)
        let bpmColumn = FieldDef(name: "BPM", type: .number, isRequired: true)
        let key = list("Key", column: keyColumn, values: practiceLadderKeys.map { .text($0, lang: nil) })
        let hand = list("Hand", column: handColumn, values: practiceLadderHands.map { .text($0, lang: nil) })
        let tempo = list("Tempo", column: bpmColumn, values: practiceLadderTempos.map(ContentValue.number))
        let components: [CardSetupComponentDraft] = [
            .init(source: .field(exercise.id), region: .label, purpose: .supporting),
            .init(source: .field(keyColumn.id), region: .primary, purpose: .question),
            .init(source: .field(handColumn.id), region: .primary, purpose: .question),
            .init(source: .field(bpmColumn.id), region: .primary, purpose: .question),
            .init(source: .field(notes.id), region: .secondary, purpose: .expectedAnswer, reveal: .hiddenUntilAnswer),
        ]
        var play = Self.setup("Play", .reveal, fields + [keyColumn, handColumn, bpmColumn].map(ItemTypeFieldDraft.init),
                              components)
        play.chooseLayout(.focus)
        play.cardCreation = CardCreation(
            listIDs: [key.id, hand.id, tempo.id],
            progression: PracticeProgressionSettings(listID: tempo.id, cleanAttempt: practiceLadderCleanAttempt),
            newCardsFromOneItem: .progressionDefault
        )
        var draft = ItemTypeStudioDraft(id: id, name: title, fields: fields, setups: [play])
        draft.lists = [key, hand, tempo]
        return draft
    }

    private static func setup(
        _ name: String,
        _ interaction: Interaction,
        _ fields: [ItemTypeFieldDraft],
        _ components: [CardSetupComponentDraft]
    ) -> CardSetupDraft {
        let recommendation = CardSetupRecommendation.make(
            components: components,
            interaction: interaction,
            fields: fields
        )
        return CardSetupDraft(
            name: name,
            layout: recommendation.layout,
            interaction: interaction,
            learningRoute: recommendation.learningRoute,
            components: components,
            recommendation: recommendation,
            isLayoutManuallySelected: false
        )
    }
}

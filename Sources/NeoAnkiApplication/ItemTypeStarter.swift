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

    public var id: String { rawValue }

    /// Starters shown under the gallery's second group.
    public static let gallery: [ItemTypeStarter] = [
        .definition, .workedExample, .diagram, .procedure, .quotation, .listening,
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
        }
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

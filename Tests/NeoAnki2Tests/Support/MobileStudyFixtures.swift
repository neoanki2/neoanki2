import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// One structured exercise per mode for the headless grammar journey.
enum MobileGrammarExerciseFixture {
    static func seed(mode raw: String, library: any LibraryRepository) async throws {
        guard let mode = StudyExercise.Mode(rawValue: raw == "replacement" ? "target" : raw) else { return }
        let exercise: StudyExercise
        let solution: String
        let cue: String
        switch mode {
        case .target where raw == "replacement":
            exercise = .init(mode: .target, parts: ["We ", " the service."],
                             targets: [.init(original: "need call", choices: ["need to call", "need call"])],
                             answers: [["need to call"]])
            solution = "We need to call the service."
            cue = "We must call the service"
        case .target:
            exercise = .init(mode: .target, parts: ["Then I opened ", " file from another folder."],
                             targets: [.init(choices: ["a", "an", "the"], allowsOmission: true)], answers: [["a"]])
            solution = "Then I opened a file from another folder."
            cue = "A different file"
        case .rewrite:
            exercise = .init(mode: .rewrite, prompt: "It works.", answers: [["Does it work?"]])
            solution = "Does it work?"
            cue = "Yes/no question"
        case .choose:
            exercise = .init(mode: .choose, options: [
                .init(id: "wrong", label: "I need an advice."),
                .init(id: "right", label: "I need advice."),
            ], correctOptionID: "right")
            solution = "I need advice."
            cue = "Standard American English"
        }
        let field = FieldDef(name: "Exercise", type: .studyExercise, isRequired: true)
        let type = ItemType(name: "Grammar exercise fixture", fields: [field], templates: [
            Template(name: mode.title, layout: .split, components: [
                TemplateComponent(region: .label, purpose: .supporting, source: .literal(cue)),
                TemplateComponent(region: .primary, purpose: .question, source: .field(field.id)),
                TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .literal(solution),
                                  presentation: .init(reveal: .hiddenUntilAnswer)),
            ], interaction: mode == .choose ? .choose : .type,
               skill: .init(input: .text, output: .freeResponse, operation: .apply)),
        ])
        _ = try await library.createItemType(type)
        _ = try await library.createItem(Item(
            itemTypeID: type.id, fields: [.init(fieldID: field.id, value: .studyExercise(exercise))]
        ))
    }
}

/// A fitted Kanji card for the headless fit-study-area journey.
enum MobileFitStudyAreaFixture {
    static func seed(library: any LibraryRepository) async throws {
        let character = FieldDef(name: "Character", type: .text, isRequired: true)
        let keyword = FieldDef(name: "Keyword", type: .text, isRequired: true)
        let mnemonic = FieldDef(name: "Mnemonic", type: .text)
        let notes = FieldDef(name: "Notes", type: .text)
        let template = Template(
            name: "Character → keyword",
            layout: .focus,
            components: [
                TemplateComponent(region: .primary, purpose: .question, source: .field(character.id)),
                TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(keyword.id),
                                  presentation: Presentation(reveal: .hiddenUntilAnswer)),
                TemplateComponent(region: .supporting, purpose: .supporting, source: .field(mnemonic.id),
                                  presentation: Presentation(reveal: .hiddenUntilAnswer)),
                TemplateComponent(region: .supporting, purpose: .supporting, source: .field(notes.id),
                                  presentation: Presentation(reveal: .hiddenUntilAnswer)),
            ],
            interaction: .reveal,
            skill: Skill(input: .image, output: .text, operation: .recall),
            fitStudyArea: true
        )
        let itemType = ItemType(
            name: "Kanji Academy",
            fields: [character, keyword, mnemonic, notes],
            templates: [template]
        )
        _ = try await library.createItemType(itemType)
        _ = try await library.createItem(Item(
            itemTypeID: itemType.id,
            fields: [
                FieldValue(fieldID: character.id, value: .text("日")),
                FieldValue(fieldID: keyword.id, value: .text("day; sun")),
                FieldValue(fieldID: mnemonic.id, value: .text("The sun crossing the horizon.")),
                FieldValue(fieldID: notes.id, value: .text("Read as nichi or jitsu.")),
            ]
        ))
    }
}

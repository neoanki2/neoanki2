import Darwin
import Foundation
import NeoAnkiCore

@main
struct NeoAnkiDeckCLI {
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.first == "generate-ui-fixtures", arguments.count == 2 else {
            writeError("Usage: neoanki-deck generate-ui-fixtures <output-directory>\n")
            exit(EXIT_FAILURE)
        }
        do {
            try await generateUIFixtures(into: arguments[1])
        } catch {
            writeError("\(error.localizedDescription)\n")
            exit(EXIT_FAILURE)
        }
    }

    private static func generateUIFixtures(into outputPath: String) async throws {
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoanki-ui-fixtures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let source = try await makeStore(in: work.appendingPathComponent("source", isDirectory: true))
        let deck = try await source.createDeck(Deck(name: "Portable Import"))
        _ = try await source.createItem(
            Item(
                itemTypeID: BuiltInItemTypes.basicID,
                fields: [
                    FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Imported Front")),
                    FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Imported Back")),
                ],
                deckID: deck.id
            )
        )
        let minimalURL = output.appendingPathComponent("minimal.neodeck")
        try await PortableDeck.export(deckID: deck.id, from: source, to: minimalURL)

        let conflictSource = try await makeStore(in: work.appendingPathComponent("conflict-source", isDirectory: true))
        var customType = try ItemTypeBuilder.makeItemType(
            name: "Portable Custom",
            fields: [
                FieldDef(name: "Prompt", type: .text, isRequired: true),
                FieldDef(name: "Answer", type: .text, isRequired: true),
            ]
        )
        _ = try await conflictSource.createItemType(customType)
        let conflictDeck = try await conflictSource.createDeck(Deck(name: "Conflict Deck"))
        _ = try await conflictSource.createItem(
            Item(
                itemTypeID: customType.id,
                fields: [
                    FieldValue(fieldID: customType.fields[0].id, value: .text("Conflict Q")),
                    FieldValue(fieldID: customType.fields[1].id, value: .text("Conflict A")),
                ],
                deckID: conflictDeck.id
            )
        )
        let firstURL = work.appendingPathComponent("conflict-first.neodeck")
        try await PortableDeck.export(deckID: conflictDeck.id, from: conflictSource, to: firstURL)

        customType.name = "Portable Custom Revised"
        _ = try await conflictSource.updateItemType(customType)
        let conflictURL = output.appendingPathComponent("conflict.neodeck")
        try await PortableDeck.export(deckID: conflictDeck.id, from: conflictSource, to: conflictURL)

        let firstOutput = output.appendingPathComponent("conflict-first.neodeck")
        try FileManager.default.copyItem(at: firstURL, to: firstOutput)

        let basicJSON = """
        {
          "itemType": "Basic",
          "rows": [
            { "Front": "Fixture Question", "Back": "Fixture Answer" }
          ]
        }
        """
        try basicJSON.write(
            to: output.appendingPathComponent("basic-item-type.json"),
            atomically: true,
            encoding: .utf8
        )

        let mediaJSON = """
        {
          "itemType": "Basic",
          "rows": [
            { "Front": "Media Question", "Back": "Media Answer" }
          ]
        }
        """
        try mediaJSON.write(
            to: output.appendingPathComponent("import-with-media.json"),
            atomically: true,
            encoding: .utf8
        )

        // The Store review journey imports image and voice decks. Its image is
        // the committed media fixture, so the journey can verify exact bytes.
        let cover = output.appendingPathComponent("media/cover.png")
        if FileManager.default.fileExists(atPath: cover.path) {
            let reviewSource = try await makeStore(in: work.appendingPathComponent("store-review", isDirectory: true))
            try await writeStoreReviewDeck(from: reviewSource, image: Data(contentsOf: cover),
                                           to: output.appendingPathComponent("store-review.neodeck"))
        }

        print("Generated UI fixtures in \(output.path)")
    }

    private static func writeStoreReviewDeck(from store: ItemStore, image: Data, to destination: URL) async throws {
        let prompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
        let picture = FieldDef(name: "Image", type: .image, isRequired: true)
        let imageType = try await store.createItemType(ItemType(name: "Store Image", fields: [prompt, picture], templates: [
            Template(name: "Image", prompt: Side(slots: [Slot(source: .field(prompt.id))]),
                     answer: Side(slots: [Slot(source: .field(picture.id))]), interaction: .reveal,
                     skill: Skill(input: .text, output: .text, operation: .recall)),
        ]))
        let voicePrompt = FieldDef(name: "Prompt", type: .text, isRequired: true)
        let voiceType = try await store.createItemType(ItemType(name: "Store Voice", fields: [voicePrompt], templates: [
            Template(name: "Private Response", prompt: Side(slots: [Slot(source: .field(voicePrompt.id))]),
                     answer: Side(slots: []), interaction: .audioSubmission,
                     skill: Skill(input: .text, output: .audio, operation: .reproduce)),
        ]))
        let root = try await store.createDeck(Deck(name: "Store Import"))
        let images = try await store.createDeck(Deck(name: "Images", parentID: root.id))
        let voice = try await store.createDeck(Deck(name: "Voice", parentID: root.id))
        let reserved = try await store.reserveMedia(data: image, kind: .image, altText: "Store review cover")
        _ = try await store.createItem(Item(itemTypeID: imageType.id, fields: [
            FieldValue(fieldID: prompt.id, value: .text("Sandbox image question")),
            FieldValue(fieldID: picture.id, value: .media(reserved.reference)),
        ], deckID: images.id))
        _ = try await store.createItem(Item(itemTypeID: voiceType.id, fields: [
            FieldValue(fieldID: voicePrompt.id, value: .text("Describe what you learned today")),
        ], deckID: voice.id))
        try await PortableDeck.export(deckID: root.id, from: store, to: destination)
    }

    private static func makeStore(in directory: URL) async throws -> ItemStore {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let media = try MediaStore(rootDirectory: directory)
        let store = try ItemStore(
            databaseURL: directory.appendingPathComponent("library.sqlite"),
            mediaStore: media
        )
        try await store.bootstrap()
        return store
    }

    private static func writeError(_ message: String) {
        FileHandle.standardError.write(Data(message.utf8))
    }
}

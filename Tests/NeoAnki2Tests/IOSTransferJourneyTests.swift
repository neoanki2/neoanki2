import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI
@testable import PoemDeckBuilder
@testable import ProseDeckBuilder

/// Headless coverage of the iOS transfer, builder, and backup journeys in
/// `Platforms/iOSUITests/NeoAnki2MobileUITests.swift`. The tests run the Transfer
/// screen's import review, the builders' preview and creation steps, the
/// source editors' models, and the shared backup model against a real SQLite
/// library.
@MainActor
struct IOSTransferJourneyTests {
    private func write(_ text: String, named name: String, in library: IOSJourneyLibrary) throws -> URL {
        let url = library.root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func items(in deckID: UUID, of library: IOSJourneyLibrary) async throws -> [Item] {
        var items: [Item] = []
        for summary in try await library.repository.listItems() {
            if let item = try await library.repository.item(id: summary.id)?.item, item.deckID == deckID { items.append(item) }
        }
        return items
    }

    @Test func transferPreviewImportAndConcealment() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        #expect(MobileLibraryTool.importExport.title == "Import or Export")
        let review = MobileImportReview(model: library.model)
        await review.prepare(.success(try write(MobileImportReview.Fixture.sampleJSON, named: "Sample.json", in: library)))

        // Review Import lists the file's question.
        let preview = try #require(review.pending)
        let payload = try #require(preview.payload)
        #expect(MobileImportPreview.previewRows(of: payload).flatMap { $0 }.contains("Imported question"))
        #expect(preview.canImport)

        await review.importPending()
        #expect(review.progressMessage == "Imported 1 item")
        #expect(review.pending == nil)

        // The Library row shows the question but conceals the answer.
        let rows = try await library.model.loadBrowse(scope: .allDecks)
        let row = try #require(rows.first { $0.title.hasPrefix("Imported question") })
        #expect(library.model.concealsAnswers)
        #expect(MobileLibraryRowPresentation.title(row) == "Imported question")
        #expect(MobileLibraryRowPresentation.subtitle(row, concealsAnswers: library.model.concealsAnswers) == nil)
    }

    @Test func importRowProblemsThenFixedFileImports() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        let review = MobileImportReview(model: library.model)
        await review.replace(with: try write(MobileImportReview.Fixture.rowsJSON(fixed: false), named: "Rows.json", in: library))
        #expect(review.pending?.canImport == true)

        // Import validates the whole file; nothing is saved and the review stays open.
        await review.importPending()
        let issues = try #require(review.pending?.issues)
        let rows = Set(issues.issues.map(\.row))
        #expect(rows.contains(2))
        #expect(rows.contains(3))
        #expect(!rows.contains(1))
        #expect(review.pending?.canImport == false)
        #expect(try await library.repository.listItems().isEmpty)

        // Choosing the fixed file replaces the review in place and imports.
        let reviewID = review.pending?.id
        await review.replace(with: try write(MobileImportReview.Fixture.rowsJSON(fixed: true), named: "Rows.json", in: library))
        #expect(review.pending?.id == reviewID)
        #expect(review.pending?.issues == nil)
        #expect(review.pending?.canImport == true)
        await review.importPending()
        #expect(review.progressMessage == "Imported 3 items")
        #expect(try await library.repository.listItems().count == 3)
    }

    /// Import part of `testSyncConflictRecoveryAndImportFailure`: an unreadable
    /// file raises Import Failed and leaves Choose File available.
    @Test func unreadableImportFileFailsAndLeavesChooseFileAvailable() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        let review = MobileImportReview(model: library.model)
        await review.prepare(.success(try write(MobileImportReview.Fixture.invalidJSON, named: "Sample.json", in: library)))
        #expect(review.errorMessage?.isEmpty == false)
        #expect(review.pending == nil)
        #expect(!review.isWorking)
        #expect(try await library.repository.listItems().isEmpty)
    }

    @Test func poemBuilderPreviewImportAndValidation() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        // Create › New Deck "Poems", then Build Deck › Poem Deck.
        #expect(DeckBuilderRegistry.bundled.features.map(\.descriptor.title).contains("Poem Deck"))
        try await library.model.createDeck(name: "Poems", parentID: nil, newCardsPerDay: nil)
        await library.model.refresh()
        let poems = try library.deck(named: "Poems")

        var input = PoemDeckInput(destinationDeckID: poems.id, author: "A Writer", title: "A Small Poem")
        #expect(PoemDeckBuilderView.previewError(for: input, poem: PoemDeckGenerator.parse(input.text)) == .tooFewLines)
        #expect(PoemDeckBuilderError.tooFewLines.localizedDescription == "Enter at least two nonblank lines.")

        input.text = "First line\nSecond line\nThird line"
        let poem = PoemDeckGenerator.parse(input.text)
        #expect(PoemDeckBuilderView.previewError(for: input, poem: poem) == nil)
        let cards = PoemCardPlanner.cards(for: poem, title: input.title)
        #expect(poem.lines.first?.text == "First line")
        #expect(PoemDeckBuilderView.openingSummary(cards) == "Opening-line card included.")
        #expect(cards.first?.prompt == "Recall the first line.")
        #expect(PoemDeckBuilderView.lineSummary(poem, cards: cards) == "3 lines · 1 stanza · 3 cards")

        // Import creates the generated deck under Poems.
        let poemInput = input
        let creation = try await GeneratedDeckCreation.preparing { try PoemDeckGenerator.prepare(input: poemInput) }
        _ = try await library.model.createGeneratedDeck(creation.prepared, parentDeckID: creation.parentDeckID,
                                                        context: creation.command)
        await library.model.refresh()
        let generated = try library.deck(named: "A Small Poem")
        #expect(generated.parentID == poems.id)

        // Browse a line, Edit opens the poem source editor.
        let lines = try await items(in: generated.id, of: library)
        let line = try #require(lines.first { $0.fields.contains { $0.value == .text("First line") } })
        let type = try await library.itemType(named: "Poem Line")
        let context = try #require(GeneratedDeckEditorContext(item: line, itemType: type, deckName: generated.name))
        #expect(context.kind == .poem)
        let editor = PoemDeckEditorModel(library: library.repository, deckID: context.deckID,
                                         itemTypeID: context.itemTypeID, deckName: context.deckName)
        await editor.load()
        #expect(editor.errorMessage == nil)
        editor.sourceText += " revised"
        editor.sourceDidChange()
        #expect(!editor.canSave)
        editor.preparePreview()
        #expect(editor.canSave)
        try await editor.save()
        let revised = try await items(in: generated.id, of: library)
        #expect(revised.contains { $0.fields.contains { $0.value == .text("Third line revised") } })
    }

    @Test func prosePreviewImportAndEditing() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        #expect(DeckBuilderRegistry.bundled.features.map(\.descriptor.title).contains("Prose Deck"))
        try await library.model.createDeck(name: "Reading", parentID: nil, newCardsPerDay: nil)
        await library.model.refresh()
        let reading = try library.deck(named: "Reading")

        // Review shows the parsed units; Add creates the deck.
        let input = ProseDeckInput(destinationDeckID: reading.id, title: "A Passage",
                                   text: "A first sentence.\n\nA second paragraph.")
        let units = ProseText.parse(input.text)
        #expect(units.map(\.text) == ["A first sentence.", "A second paragraph."])
        let creation = try await GeneratedDeckCreation.preparing {
            try ProseDeckGenerator.prepare(input: input, reviewedUnits: units)
        }
        _ = try await library.model.createGeneratedDeck(creation.prepared, parentDeckID: creation.parentDeckID,
                                                        context: creation.command)
        await library.model.refresh()
        let passage = try library.deck(named: "A Passage")
        #expect(passage.parentID == reading.id)

        // Browse a Prose Unit, Edit, append a sentence, review, and save.
        let type = try await library.itemType(named: "Prose Unit")
        let item = try #require(try await items(in: passage.id, of: library).first)
        let context = try #require(GeneratedDeckEditorContext(item: item, itemType: type, deckName: passage.name))
        #expect(context.kind == .prose)
        let editor = ProseDeckEditorModel(library: library.repository, deckID: context.deckID, itemTypeID: context.itemTypeID)
        await editor.load()
        #expect(editor.errorMessage == nil)
        editor.sourceText += " Revised."
        #expect(editor.preparePreview())
        #expect(editor.preview?.hasChanges == true)
        try await editor.save()
        let saved = try await items(in: passage.id, of: library)
        // The appended sentence becomes a third unit after the second paragraph.
        #expect(saved.count == 3)
        #expect(saved.contains { $0.fields.contains { $0.value == .text("Revised.") } })
        // The saved item reloads as a Prose Unit.
        #expect(saved.allSatisfy { $0.itemTypeID == type.id })
    }

    @Test func libraryBackupVerifyAndRestoreReplacesLaterChanges() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        library.model.libraryRestorePlan = .beside(libraryDirectory: library.root, syncStateNames: [])
        try await library.model.createDeck(name: "Backed Up Deck", parentID: nil, newCardsPerDay: nil)

        let backups = try #require(library.model.makeLibraryBackupModel())
        let prepared = try #require(await backups.prepareBackup())
        let saved = library.root.appendingPathComponent(prepared.lastPathComponent)
        try FileManager.default.moveItem(at: prepared, to: saved)
        backups.finishBackupExport(.success(saved))
        #expect(backups.notice?.title == "Backup Saved")
        #expect(await backups.verifyBackup(at: saved) != nil)
        #expect(backups.notice?.title == "Backup Verified")

        try await library.model.createDeck(name: "Created After Backup", parentID: nil, newCardsPerDay: nil)
        await backups.reviewRestore(from: saved)
        #expect(backups.pendingRestore != nil)
        #expect(await backups.confirmRestore())
        #expect(backups.notice?.title == "Library Restored")

        // Home lists the backed-up deck and not the later one.
        let names = library.model.decks.map(\.name)
        #expect(names.contains("Backed Up Deck"))
        #expect(!names.contains("Created After Backup"))
    }
}

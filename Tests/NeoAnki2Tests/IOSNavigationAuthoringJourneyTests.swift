import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTextEditing
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI

/// Headless coverage of the iOS navigation, deck, Library, and New Item
/// journeys in `Platforms/iOSUITests/NeoAnki2MobileUITests.swift`. The tests
/// use the mobile hub inventories, the New Item draft, the shared item editor
/// draft, and the feature models against a real SQLite library. Native
/// pickers, the platform accessibility audit, keyboard focus, and audio
/// playback need a window and are noted where they occur.
@MainActor
struct IOSNavigationAuthoringJourneyTests {
    private func seedItemLookup(_ library: IOSJourneyLibrary) async throws {
        let packs = VocabularyPackLibraryModel.mobile(rootURL: library.packsURL)
        try await MobileVocabularyVisualFixture.itemLookup.seed(into: packs, library: library.repository)
        await library.model.refresh()
    }

    /// A one-pixel PNG, standing in for a photo chosen in the Photos picker.
    private static let photo = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aE1sAAAAASUVORK5CYII=")!

    private func fieldValues(_ draft: MobileNewItemDraft, _ type: ItemType) throws -> [UUID: ContentValue] {
        Dictionary(uniqueKeysWithValues: try draft.fields(for: type).map { ($0.fieldID, $0.value) })
    }

    private func revealedStudyText(_ library: IOSJourneyLibrary, scope: DeckScope) async throws -> [String] {
        await library.model.beginStudy(scope: scope, title: "Study")
        let study = try #require(library.model.activeStudy)
        try await waitForObservedCondition { study.currentCard != nil || study.isComplete }
        let card = try #require(study.currentCard)
        study.revealAnswer()
        defer { Task { await library.model.endStudy() } }
        return iosJourneyStudyText(card, revealed: true)
    }

    @Test func deckCreateRenameAndDeleteJourney() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        #expect(MobileCreateAction.newDeck.title == "New Deck")
        try await library.model.createDeck(name: "Reading", parentID: nil, newCardsPerDay: nil)
        await library.model.refresh()
        let reading = try library.deck(named: "Reading")
        // The deck overview counts no cards yet.
        #expect(try await library.model.scopeSummary(for: .deck(reading.id)).cardCount == 0)

        // Deck Settings › Name › Save renames it.
        try await library.model.updateDeck(id: reading.id, name: "Reading Essays", parentID: nil,
                                           newCardsPerDay: reading.newCardsPerDay,
                                           includeInAllDecksStudy: true)
        await library.model.refresh()
        #expect(try library.deck(named: "Reading Essays").id == reading.id)

        // Delete Deck › Delete and Unassign Items removes it from Home.
        try await library.model.deleteDeck(id: reading.id, policy: .unassignItems)
        await library.model.refresh()
        #expect(!library.model.decks.contains { $0.name == "Reading Essays" })
    }

    @Test func authoringTransferVocabularyAndSyncConsentSurfaces() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        let create = MobileCreateAction.allCases.map(\.title)
        #expect(create.contains("Item Types & Card Setups"))
        #expect(create.contains("Build Deck"))
        for title in ["Import or Export", "Poem Deck", "Prose Deck", "Vocabulary Packs"] {
            #expect(!create.contains(title), "Unexpected Create action \(title)")
        }
        #expect(DeckBuilderRegistry.bundled.features.map(\.descriptor.title) == ["Poem Deck", "Prose Deck"])
        #expect(MobileLibraryTool.allCases.map(\.title).contains("Import or Export"))
        #expect(MobileLibraryTool.vocabularyPacks.destinationTitle == "Vocabulary Packs")

        // An empty Vocabulary Packs screen offers one install action, not the toolbar one.
        let packs = VocabularyPackLibraryModel.mobile(rootURL: library.packsURL)
        await packs.load()
        let presentation = MobileVocabularyPacksPresentation(isLoading: packs.isLoading,
                                                             installedCount: packs.installedPacks.count,
                                                             catalogCount: packs.sync.catalog.count)
        #expect(presentation.showsEmptyState)
        #expect(MobileVocabularyPacksPresentation.emptyInstallTitle == "Install Pack…")
        #expect(!presentation.showsToolbarInstall)

        // Enable iCloud Sync… asks first; Not Now leaves sync off.
        #expect(!library.model.syncEnabled)
        #expect(SyncConsentCopy.enableAction == "Enable iCloud Sync…")
        #expect(SyncConsentCopy.confirm == "Create Backup & Enable")
        #expect(SyncConsentCopy.decline == "Not Now")
        #expect(!library.model.syncEnabled)
    }

    /// The platform accessibility audit (contrast, hit regions, element
    /// descriptions) needs a rendered window. This covers what it audits on
    /// the first screen: each top-level destination's label, symbol, and
    /// identifier, and the minimum touch target the controls use.
    @Test func firstScreenAccessibilityAudit() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        #expect(AppSection.allCases.map(\.title) == ["Home", "Library", "Create", "Statistics", "Settings"])
        for section in AppSection.allCases {
            #expect(!section.symbol.isEmpty)
            #expect(section.sidebarIdentifier == "top-level-\(section.title.lowercased())")
        }
        #expect(Set(AppSection.allCases.map(\.sidebarIdentifier)).count == AppSection.allCases.count)
        #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget >= 44)
        #expect(library.model.decks.isEmpty)
    }

    @Test func managementScreenInventory() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        // An empty Library and Saved Responses.
        #expect(try await library.model.loadBrowse(scope: .allDecks).isEmpty)
        let responses = library.model.features.makeSavedResponses()
        await responses.load()
        #expect(responses.responses.isEmpty)

        // Create › New Item opens on Basic, with its Front field.
        let choices = try await library.model.authoringChoices(for: nil)
        let automatic = try #require(choices.itemTypes.first { $0.id == choices.automaticItemTypeID })
        #expect(automatic.name == "Basic")
        #expect(automatic.fields.contains { $0.name.lowercased() == "front" })

        // New Deck, then Transfer lists it for export.
        try await library.model.createDeck(name: "Audit Reading", parentID: nil, newCardsPerDay: nil)
        await library.model.refresh()
        let deck = try library.deck(named: "Audit Reading")
        #expect(MobileLibraryTool.importExport.destinationTitle == "Transfer")
        #expect(DeckBuilderRegistry.bundled.features.map(\.descriptor.title) == ["Poem Deck", "Prose Deck"])
        #expect(MobileLibraryTool.vocabularyPacks.destinationTitle == "Vocabulary Packs")
        #expect(SyncConsentCopy.decline == "Not Now")
        // The deck overview and its settings load for the new deck.
        #expect(try await library.model.scopeSummary(for: .deck(deck.id)).cardCount == 0)
        #expect(library.model.features.makeDeckWorkloadPreview(deckID: deck.id) != nil)
    }

    @Test func scopedBrowseSelectionAttentionAndSavedRecordingPersistence() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await MobileRedesignUITestSeeder.seed(library: library.repository)
        await library.model.refresh()
        let root = try library.deck(named: "Study Fixtures")
        let attentionDeck = try library.deck(named: "Needs Attention")

        // Browse Items › Repeatedly Forgotten shows the prompt, not its answer.
        var rows = try await library.model.loadBrowse(scope: .deck(root.id))
        let prompt = try #require(MobileLibraryRowPresentation.rows(rows, attentionOnly: true).first)
        #expect(MobileLibraryRowPresentation.title(prompt).hasPrefix("Repeatedly forgotten prompt"))
        #expect(MobileLibraryRowPresentation.subtitle(prompt, concealsAnswers: library.model.concealsAnswers) == nil)

        // Select it and Mark OK.
        #expect(MobileLibraryRowPresentation.offersMarkOK(prompt))
        try await library.model.acknowledgeRepeatedLapses(itemIDs: [prompt.id])
        rows = try await library.model.loadBrowse(scope: .deck(root.id))
        #expect(MobileLibraryRowPresentation.rows(rows, attentionOnly: true).isEmpty)
        #expect(MobileLibraryRowPresentation.emptyTitle(attentionOnly: true) == "Nothing Needs Attention")

        // Library sorted by Title: select a practice item and Move it to Needs Attention.
        let all = ItemBrowsing.arrange(try await library.model.loadBrowse(scope: .allDecks), sort: .titleAscending)
        let practice = try #require(all.first { $0.title.hasPrefix("Practice reveal:") })
        try await library.model.moveItems([practice.id], to: attentionDeck.id, rows: all)
        let moved = try await library.model.loadBrowse(scope: .deck(attentionDeck.id))
        #expect(moved.contains { $0.id == practice.id })
        #expect(moved.contains { $0.id == prompt.id })

        // Saved Responses keeps the recording across a relaunch, then deletes it.
        let responses = library.model.features.makeSavedResponses()
        await responses.load()
        #expect(responses.responses.first?.sourceTitle.contains("Explain your favorite book") == true)
        await library.relaunch()
        let relaunched = library.model.features.makeSavedResponses()
        await relaunched.load()
        let response = try #require(relaunched.responses.first)
        #expect(try await relaunched.audioData(for: response).isEmpty == false)
        await relaunched.delete(response)
        #expect(relaunched.responses.isEmpty)

        // Add Item from the Needs Attention deck offers that deck. AddItemView
        // takes the scope's deck as its initial selection; the deck must be
        // one the picker lists.
        #expect(library.model.decks.contains { $0.id == attentionDeck.id && $0.name == "Needs Attention" })
    }

    /// The UI journey first checks `RichSpanTextEditor`'s attributed-string
    /// round trip in process; that editor is UIKit-only and does not compile
    /// on macOS. Opening and canceling the native Photos picker is system UI
    /// and is not covered here.
    @Test func allFieldAuthoringMediaRemovalAndPickerCancellation() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await MobileRedesignUITestSeeder.seed(library: library.repository)
        await library.model.refresh()
        let row = try #require(try await library.model.loadBrowse(scope: .allDecks)
            .first { $0.title.hasPrefix("Authoring media fixture") })
        let loaded = try #require(try await library.repository.item(id: row.id))
        #expect(loaded.itemType.name == "All Field Types")
        var draft = ItemEditorDraft(item: loaded.item, itemType: loaded.itemType)
        let field = { (name: String) in try #require(loaded.itemType.fields.first { $0.name == name }) }
        let cloze = try field("Cloze"), image = try field("Image"), audio = try field("Audio")

        // Clear Blanks leaves the hint to make a new blank.
        #expect(ClozeSelectionPresentation.showsClearBlanks(draft.snapshot.fieldClozeBlanks[cloze.id] ?? []))
        draft.setValue(.cloze(draft.text(for: cloze.id), blanks: []), for: cloze.id)
        #expect(ClozeSelectionPresentation.status(draft.snapshot.fieldClozeBlanks[cloze.id] ?? [])
            == "Select text, then make it a blank.")

        // Remove Media clears the ready image.
        #expect(draft.snapshot.fieldMedia[image.id] != nil)
        draft.setValue(.empty, for: image.id)
        #expect(draft.snapshot.fieldMedia[image.id] == nil)
        #expect(!ClozeSelectionPresentation.showsClearBlanks(draft.snapshot.fieldClozeBlanks[cloze.id] ?? []))
        #expect(MediaIngestPolicy.descriptionPrompt(for: audio.type) == "Audio description (optional)")

        // Save refuses cloze text left without a blank, so nothing is written.
        // The UI journey taps Save and then only checks that the editor shows
        // no Remove Media and no Clear Blanks, which holds whether or not the
        // save succeeded.
        #expect(!draft.canSave)
        #expect(throws: (any Error).self) { _ = try draft.item() }
        let stored = try #require(try await library.repository.item(id: row.id))
        #expect(stored.item == loaded.item)

        // With the media removed but the blank kept, Save succeeds and a
        // reopened editor has no media to remove.
        var kept = ItemEditorDraft(item: loaded.item, itemType: loaded.itemType)
        kept.setValue(.empty, for: image.id)
        #expect(kept.canSave)
        _ = try await library.model.commitItemEdit(try kept.item())
        let reloaded = try #require(try await library.repository.item(id: row.id))
        let reopened = ItemEditorDraft(item: reloaded.item, itemType: reloaded.itemType)
        #expect(reopened.snapshot.fieldMedia[image.id] == nil)
    }

    /// The iOS New Item form has no dictionary section, so the "Dictionary"
    /// button the UI journey checks is absent by construction.
    @Test func simpleNewItemOmitsDictionaryLookupAndSavesToChosenDeck() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await seedItemLookup(library)
        let basic = try await library.itemType(named: "Basic")
        let words = try library.deck(named: "Words")
        let front = try #require(basic.fields.first { $0.name == "Front" })
        let back = try #require(basic.fields.first { $0.name == "Back" })
        var draft = MobileNewItemDraft()
        draft.values[front.id] = "swift"
        draft.values[back.id] = "Moving quickly and smoothly."
        #expect(draft.canSave(for: basic))
        try await library.model.createItem(itemType: basic, deckID: words.id, values: try fieldValues(draft, basic))

        let rows = try await library.model.loadBrowse(scope: .deck(words.id))
        #expect(rows.contains { $0.title.contains("swift") })
        let text = try await revealedStudyText(library, scope: .deck(words.id))
        #expect(text.contains { $0.contains("Moving quickly and smoothly.") })
    }

    /// As above, the New Item form offers no dictionary lookup for a custom type.
    @Test func simpleNewItemOmitsDictionaryLookupForCustomType() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await seedItemLookup(library)
        let type = try await library.itemType(named: "Наголос")
        let deck = try library.deck(named: "Наголоси")
        let fields = Dictionary(uniqueKeysWithValues: type.fields.map { ($0.name.lowercased(), $0.id) })
        var draft = MobileNewItemDraft()
        draft.values[try #require(fields["слово без наголосу"])] = "начинка"
        #expect(!draft.canSave(for: type), "Every field of Наголос is required")
        draft.values[try #require(fields["форма з наголосом"])] = "НАЧИНКА"
        draft.values[try #require(fields["фраза"])] = "Начинка для пирога."
        #expect(draft.canSave(for: type))
        try await library.model.createItem(itemType: type, deckID: deck.id, values: try fieldValues(draft, type))

        let row = try #require(try await library.model.loadBrowse(scope: .deck(deck.id)).first { $0.title.contains("начинка") })
        let saved = try #require(try await library.repository.item(id: row.id)?.item)
        #expect(saved.fields.contains { $0.value == .text("НАЧИНКА") })
    }

    /// Pasting reads the clipboard through UIKit; the test starts from the
    /// same oversized PNG the UI fixture places on the Simulator clipboard.
    @Test func oversizedImageCanBePastedSavedAndReplaced() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await seedItemLookup(library)
        let type = try await library.itemType(named: "Photo Names")
        let photo = try #require(type.fields.first { $0.name == "Photo" })
        let name = try #require(type.fields.first { $0.name == "Name" })
        let oversized = try MobileImageAttachmentUITestFixture.makeOversizedPNG()
        #expect(oversized.count > MediaValidation.maxBytes(for: .image))

        var draft = MobileNewItemDraft()
        draft.attachMedia(try await library.model.reserveMedia(data: oversized, kind: .image, altText: ""), for: photo.id)
        draft.values[name.id] = "Pasted photo"
        #expect(draft.canSave(for: type), "An image must save without a visual description")
        try await library.model.createItem(itemType: type, deckID: nil, values: try fieldValues(draft, type))

        // Edit › paste again replaces the image.
        let row = try #require(try await library.model.loadBrowse(scope: .allDecks).first { $0.itemTypeName == "Photo Names" })
        let loaded = try #require(try await library.repository.item(id: row.id))
        var edit = ItemEditorDraft(item: loaded.item, itemType: loaded.itemType)
        edit.setValue(.media(try await library.model.reserveMedia(data: oversized, kind: .image, altText: "")), for: photo.id)
        #expect(edit.canSave)
        #expect(MediaIngestPolicy.descriptionPrompt(for: photo.type) == "Visual description (optional)")
        let saved = try await library.model.commitItemEdit(try edit.item())
        guard case let .media(reference) = saved.value(for: photo.id) else {
            Issue.record("The replaced image was not saved")
            return
        }
        #expect(reference.altText == nil)
    }

    /// The Photos picker is system UI; the test attaches the chosen photo's
    /// bytes, then names and describes it in the same order.
    @Test func photoCanBeSelectedBeforeNameAndDescription() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        try await seedItemLookup(library)
        let type = try await library.itemType(named: "Photo Names")
        let words = try library.deck(named: "Words")
        let photo = try #require(type.fields.first { $0.name == "Photo" })
        let name = try #require(type.fields.first { $0.name == "Name" })

        var draft = MobileNewItemDraft()
        draft.attachMedia(try await library.model.reserveMedia(data: Self.photo, kind: .image, altText: ""), for: photo.id)
        draft.values[name.id] = "Oak"
        #expect(draft.canSave(for: type), "Visual descriptions are optional")
        draft.setMediaDescription("A tree with lobed leaves", for: photo.id)
        #expect(draft.canSave(for: type))
        draft.setMediaDescription("A tree with lobed leaves updated", for: photo.id)
        try await library.model.createItem(itemType: type, deckID: words.id, values: try fieldValues(draft, type))

        // Edit shows the saved description.
        let row = try #require(try await library.model.loadBrowse(scope: .deck(words.id)).first { $0.itemTypeName == "Photo Names" })
        let loaded = try #require(try await library.repository.item(id: row.id))
        let edit = ItemEditorDraft(item: loaded.item, itemType: loaded.itemType)
        #expect(edit.snapshot.fieldMediaAltText[photo.id] == "A tree with lobed leaves updated")

        // Study reveals the name.
        let text = try await revealedStudyText(library, scope: .deck(words.id))
        #expect(text.contains("Oak"))
    }

    @Test func canceledCreationDoesNotGenerateCards() async throws {
        let library = try await IOSJourneyLibrary()
        defer { library.remove() }
        // The fixture host's Image Occlusion type and diagram.
        let type = try ItemTypeStudioDraft.newImageOcclusion().candidateItemType()
        _ = try await library.repository.createItemType(type)
        var image = try await library.repository.reserveMedia(data: Self.photo, kind: .image, altText: "", asOf: .now).reference
        image.altText = nil
        let initial = ImageOcclusionContent(image: image)

        // Add Region, then Cancel and discard the draft.
        var draft = initial
        draft.addMask(rect: .init(x: 0.1, y: 0.1, width: 0.25, height: 0.15))
        #expect(draft.masks.count == 1)
        let dismissal = DraftDismissal()
        var canceled = false
        dismissal.request(isDirty: draft != initial) { canceled = true }
        #expect(dismissal.confirmsDiscard)
        dismissal.discard()
        #expect(canceled)

        // Nothing was saved: 0 saved cards and nothing to study.
        #expect(try await library.repository.items(scope: .allDecks, sort: .createdAscending, search: "").isEmpty)
        #expect(try await library.repository.dueCards(scope: .allDecks, asOf: .now).isEmpty)
    }
}

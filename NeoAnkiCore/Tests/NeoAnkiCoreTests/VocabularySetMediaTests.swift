import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

// Sets mined from a video carry the frame and the sentence's audio. The Vocabulary Set gains them
// in place when the first such set is saved, without changing any existing card or review identity.

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x41])
private let m4a = Data([0x00, 0x00, 0x00, 0x14]) + Data("ftypM4A ".utf8) + Data([0, 0, 0, 0]) + Data("M4A ".utf8)

private func store() throws -> ItemStore {
    try ItemStore(databaseURL: TestTemporaryDirectory.url
        .appendingPathComponent("vocabulary-media-\(UUID().uuidString).sqlite"), starterItemTypes: [])
}

private func draft(_ expression: String = "playa", sentence: String = "Mañana vamos a la playa con mis primos.") -> VocabularySetDraft {
    VocabularySetDraft(term: .init(language: "es", expression: expression), meaning: "beach", meaningLanguage: "en",
                       sentence: sentence)
}

private func attachments(_ store: ItemStore) async throws -> VocabularySetAttachments {
    let frame = try await store.reserveMedia(data: png, kind: .image)
    let audio = try await store.reserveMedia(data: m4a, kind: .audio)
    return VocabularySetAttachments(
        source: ItemSource(title: "Un día en la playa", url: URL(string: "https://www.youtube.com/watch?v=fixture"),
                           excerpt: "Mañana vamos a la playa con mis primos.", locator: .timestamp(seconds: 83),
                           capturedAt: Date(timeIntervalSince1970: 1_767_225_600)),
        screenshot: frame.reference, audio: audio.reference
    )
}

@Test func theMediaDefinitionIsAValidCompatibleVocabularySet() throws {
    let media = try #require(VocabularySet.withMedia(VocabularySet.itemType))
    try ItemTypeValidation.validate(media)
    #expect(VocabularySet.supportsDefinition(media) && VocabularySet.hasMedia(media))
    #expect(media.templates.map(\.id) == VocabularySet.itemType.templates.map(\.id))
    #expect(VocabularySet.withMedia(media) == media)
    // A definition from either side of the upgrade merges into the media one.
    #expect(VocabularySet.extending(VocabularySet.itemType, with: media) == media)
    #expect(VocabularySet.extending(media, with: VocabularySet.itemType) == media)
    // The cloze card would say the missing word, so its audio waits for the answer.
    let production = try #require(media.templates.first { $0.id == VocabularySet.productionID })
    let audio = try #require(production.components.first { $0.source == .field(VocabularySet.audioField.id) })
    #expect(audio.presentation == .init(reveal: .hiddenUntilAnswer, media: .playOnTap))
    // Media fields without the media setups, or the setups without the fields, are not the preset.
    var fieldsOnly = VocabularySet.itemType
    fieldsOnly.fields += [VocabularySet.screenshotField, VocabularySet.audioField]
    #expect(VocabularySet.supportsDefinition(fieldsOnly) && !VocabularySet.hasMedia(fieldsOnly))
    var setupsOnly = media
    setupsOnly.fields.removeAll { $0.id == VocabularySet.audioField.id }
    #expect(!VocabularySet.supportsDefinition(setupsOnly))
}

@Test func theFirstMinedSetUpgradesTheLibraryInPlace() async throws {
    let store = try store()
    try await store.bootstrap()
    let now = Date(timeIntervalSince1970: 1_767_225_600)
    let plain = try await store.createVocabularySet(draft("primos"), now: now)
    let plainCards = try await store.database.fetchCards(for: plain)
    let due = try #require(try await store.fetchDueCards(asOf: now).first)
    let receipt = try await store.submitReviewWithReceipt(cardID: due.id, rating: .good, now: now)
    let prompt = try #require(try await store.reviewLog(id: receipt.reviewLogID).vocabularyPrompt)
    #expect(!VocabularySet.hasMedia(try #require(try await store.fetchItem(id: plain)).itemType))

    let mined = try await store.createVocabularySet(draft(), attachments: try await attachments(store), now: now)
    let (item, type) = try #require(try await store.fetchItem(id: mined))
    #expect(VocabularySet.hasMedia(type))
    #expect(item.source?.locator == .timestamp(seconds: 83))
    #expect(try await store.database.fetchCards(for: mined).count == 2)
    // The earlier set keeps its cards, and reviews keep the same prompt identity.
    #expect(try await store.database.fetchCards(for: plain).map(\.id) == plainCards.map(\.id))
    let card = try #require(try await store.database.fetchCard(id: due.id))
    let earlier = try #require(try await store.fetchItem(id: plain))
    #expect(VocabularySet.prompt(for: card, item: earlier.item, type: type) == prompt)
    // Nothing fills its media region, so the study stage collapses the layout to focus.
    let reading = try #require(type.templates.first { $0.id == VocabularySet.readingID })
    let bound = try #require(CardGenerator.boundItem(earlier.item, type: type, selections: card.rowSelections))
    #expect(!SideContent.resolvedComponents(for: reading, from: bound).contains { $0.region == .media })
    #expect(SideContent.resolvedComponents(for: reading, from: item).contains { $0.region == .media })
    #expect(try await store.mediaAsset(hash: try #require(item.value(for: VocabularySet.audioField.id)?.mediaReference).assetHash)?.refCount == 1)

    // Later sets without media still save into the upgraded definition.
    _ = try await store.createVocabularySet(draft("mañana"), now: now)
}

@Test func aRetryOfAMinedSetReturnsItAndAConflictingOneIsRefused() async throws {
    let store = try store()
    try await store.bootstrap()
    let id = UUID()
    let first = try await attachments(store)
    #expect(try await store.createVocabularySet(draft(), id: id, attachments: first) == id)
    // The retry reserved the same bytes again, and its source was accepted later.
    var retry = try await attachments(store)
    retry.source?.capturedAt = Date(timeIntervalSince1970: 1_767_225_700)
    #expect(try await store.createVocabularySet(draft(), id: id, attachments: retry) == id)
    #expect(try await store.countItems(itemTypeID: VocabularySet.typeID) == 1)
    var other = try await attachments(store)
    other.source?.locator = .timestamp(seconds: 90)
    await #expect(throws: VocabularySetError.self) {
        try await store.createVocabularySet(draft(), id: id, attachments: other)
    }
    await #expect(throws: VocabularySetError.self) {
        try await store.createVocabularySet(draft(), attachments: .init(screenshot: first.audio))
    }
}

@Test func aMinedSetKeepsItsOneExample() async throws {
    let store = try store()
    try await store.bootstrap()
    let mined = try await store.createVocabularySet(draft(), attachments: try await attachments(store))
    let another = draft(sentence: "La playa estaba llena de gente.")
    #expect(try await store.matchingVocabularySets(another).isEmpty)
    await #expect(throws: VocabularySetError.self) {
        try await store.appendVocabularyExample(another, to: mined, exampleID: UUID())
    }
    let plain = try await store.createVocabularySet(draft(sentence: "Fuimos a la playa ayer."))
    #expect(try await store.matchingVocabularySets(another).map(\.id) == [plain])
}

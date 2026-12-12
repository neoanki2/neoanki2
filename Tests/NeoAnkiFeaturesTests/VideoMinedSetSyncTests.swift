import Foundation
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import Testing

/// Milestone 2 evidence: a sentence mined from a video, with its frame, its audio, and the moment
/// it was said, syncs to a second device. There the Vocabulary Set has the media setups, the media
/// bytes are present, the source opens at the moment, and a review there syncs back.
@MainActor
@Test func aSetMinedFromAVideoSyncsWithItsMediaAndMoment() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("video-mined-set-sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let domainTime = Date(timeIntervalSince1970: 1_765_000_000)
    let clock = SyncContractClock(origin: domainTime)
    let cloud = try SyncContractCloud(directory: root.appendingPathComponent("server"))

    struct Device {
        let repository: SQLiteLibraryRepository
        let service: OfflineFirstSyncService
    }
    func makeDevice(_ name: String) throws -> Device {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
        let metadata = SyncMetadataStore(directory: directory.appendingPathComponent("sync"))
        let transport = SyncContractTransport(cloud: cloud, deviceID: name, metadata: metadata)
        let service = OfflineFirstSyncService(repository: repository,
            adapter: SQLiteLibrarySyncAdapter(repository: repository), transport: transport, metadataStore: metadata,
            timing: clock.timing(for: name), backupURL: { directory.appendingPathComponent("backup.sqlite") })
        return Device(repository: repository, service: service)
    }

    let mac = try makeDevice("mac")
    let phone = try makeDevice("phone")
    try await mac.repository.bootstrap()
    try await phone.repository.bootstrap()

    // 1. The phone already has a set from Reading Mode, in the original definition.
    let reading = try await phone.repository.createVocabularySet(VocabularySetDraft(
        term: .init(language: "es", expression: "primos"), meaning: "cousins", meaningLanguage: "en",
        sentence: "Vamos con mis primos."), id: UUID())

    // 2. The Mac saves a set mined from a video, as the Chrome companion does through the API.
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x41])
    let m4a = Data([0x00, 0x00, 0x00, 0x14]) + Data("ftypM4A ".utf8) + Data([0, 0, 0, 0]) + Data("M4A ".utf8)
    let frame = try await mac.repository.reserveMedia(data: png, kind: .image, altText: "Video frame", asOf: domainTime)
    let audio = try await mac.repository.reserveMedia(data: m4a, kind: .audio, altText: "", asOf: domainTime)
    let source = ItemSource(title: "Un día en la playa", url: URL(string: "https://www.youtube.com/watch?v=fixture"),
                            excerpt: "Mañana vamos a la playa con mis primos.", locator: .timestamp(seconds: 83),
                            capturedAt: domainTime)
    let mined = try await mac.repository.createVocabularySet(VocabularySetDraft(
        term: .init(language: "es", expression: "playa"), meaning: "beach", meaningLanguage: "en",
        sentence: "Mañana vamos a la playa con mis primos."), id: UUID(),
        attachments: .init(source: source, screenshot: frame.reference, audio: audio.reference))

    // 3. Both sync, so each device sees the other's set.
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()
    await phone.service.synchronizeAndWait()

    let copy = try #require(try await phone.repository.item(id: mined))
    #expect(copy.item.source == source)
    #expect(VocabularySet.hasMedia(copy.itemType))
    #expect(ItemSourcePresentation(source).openLink == URL(string: "https://www.youtube.com/watch?v=fixture&t=83s"))
    for (field, bytes) in [(VocabularySet.screenshotField.id, png), (VocabularySet.audioField.id, m4a)] {
        let reference = try #require(copy.item.value(for: field)?.mediaReference)
        #expect(try await phone.repository.mediaBytes(hash: reference.assetHash).1 == bytes)
    }
    // The phone's earlier set now uses the upgraded definition too, with its cards unchanged.
    #expect(try await phone.repository.cards().filter { $0.itemID == reading }.count == 2)
    #expect(try await mac.repository.item(id: reading) != nil)

    // 4. The phone reviews the mined set's recognition card and syncs it back.
    let card = try #require(try await phone.repository.cards().first {
        $0.itemID == mined && $0.templateID == VocabularySet.readingID })
    _ = try await phone.repository.submitReview(cardID: card.id, rating: .good,
        asOf: domainTime.addingTimeInterval(60), durationMilliseconds: 1_000)
    await phone.service.synchronizeAndWait()
    await mac.service.synchronizeAndWait()
    #expect(try await mac.repository.card(id: card.id).memory.reps == 1)
    #expect(await mac.service.issues().isEmpty)
    #expect(await phone.service.issues().isEmpty)
}

import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCloudSync

private actor PairTransport: CloudSyncTransport {
    var received: [SyncRecordEnvelope] = []
    var sent: [SyncRecordEnvelope] = []
    func start() async throws {}
    func stop() async {}
    func enqueue(_ records: [SyncRecordEnvelope]) async throws { sent += records }
    func fetchPendingChanges() async throws -> [SyncRecordEnvelope] { received }
    func receive(_ value: [SyncRecordEnvelope]) { received = value }
    func sentRecords() -> [SyncRecordEnvelope] { sent }
}

private func pairRepository() async throws -> (SQLiteLibraryRepository, URL, Void) {
    let directory = TestTemporaryDirectory.url.appendingPathComponent("language-pair-sync-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await repository.bootstrap()
    return (repository, directory, ())
}

@Test func languagePairsSyncThroughKnownWordsAndTheLatestEditWins() async throws {
    let (local, localDirectory, _) = try await pairRepository()
    let (remote, remoteDirectory, _) = try await pairRepository()
    defer { try? FileManager.default.removeItem(at: localDirectory); try? FileManager.default.removeItem(at: remoteDirectory) }
    let pairs = [LanguagePair(learningLanguage: "ja", meaningLanguage: "en"), LanguagePair(learningLanguage: "uk", meaningLanguage: "en")]
    try await remote.setLanguagePairs([LanguagePair(learningLanguage: "fr", meaningLanguage: "en")])
    try await local.setLanguagePairs([LanguagePair(learningLanguage: "de", meaningLanguage: "en")])
    try await local.setLanguagePairs(pairs)

    let transport = PairTransport()
    let sender = VocabularyJudgmentSyncService(repository: local, transport: transport,
        metadata: SyncMetadataStore(directory: localDirectory.appendingPathComponent("known-words-sync")))
    try await sender.synchronize()
    let sent = await transport.sentRecords()
    #expect(sent.map(\.resourceKind) == ["languagePairs"], "Only the latest edit leaves the device.")
    try await sender.synchronize()
    #expect(await transport.sentRecords().count == 1, "A sent edit is not sent again.")

    let incoming = PairTransport()
    await incoming.receive(sent)
    let recipient = VocabularyJudgmentSyncService(repository: remote, transport: incoming,
        metadata: SyncMetadataStore(directory: remoteDirectory.appendingPathComponent("known-words-sync")))
    try await recipient.synchronize()
    #expect(try await remote.languagePairs() == pairs)
    #expect(await incoming.sentRecords().isEmpty, "The replaced older edit stays local.")
}

import Foundation
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

@Test func languagePairsNormalizeTagsAndKeepOnePairPerLearningLanguage() throws {
    let pairs = try LanguagePair.validated([
        LanguagePair(learningLanguage: " JA ", meaningLanguage: "en"),
        LanguagePair(learningLanguage: "pt_BR", meaningLanguage: "en-GB"),
        LanguagePair(learningLanguage: "ja", meaningLanguage: "uk"),
    ])
    #expect(pairs == [LanguagePair(learningLanguage: "ja", meaningLanguage: "en"), LanguagePair(learningLanguage: "pt-br", meaningLanguage: "en-gb")])
    #expect(throws: LanguagePairError.invalidLanguage("e")) { try LanguagePair.validated([LanguagePair(learningLanguage: "ja", meaningLanguage: "e")]) }
    #expect(throws: LanguagePairError.invalidLanguage("japanese language")) {
        try LanguagePair.validated([LanguagePair(learningLanguage: "Japanese language", meaningLanguage: "en")])
    }
    let many = (0..<(LanguagePair.maximumCount + 1)).map { LanguagePair(learningLanguage: "x\(String(UnicodeScalar(UInt8(97 + $0 % 26))))-\($0)", meaningLanguage: "en") }
    #expect(throws: LanguagePairError.tooMany) { try LanguagePair.validated(many) }
}

@Test func aRegionalLearningLanguageFallsBackToItsLanguagesPair() {
    let pairs = [LanguagePair(learningLanguage: "pt", meaningLanguage: "en"), LanguagePair(learningLanguage: "zh-hant", meaningLanguage: "ja")]
    #expect(LanguagePair.meaningLanguage(for: "pt-BR", in: pairs) == "en")
    #expect(LanguagePair.meaningLanguage(for: "zh-hant", in: pairs) == "ja")
    #expect(LanguagePair.meaningLanguage(for: "zh", in: pairs) == nil)
    #expect(LanguagePair.meaningLanguage(for: "uk", in: pairs) == nil)
}

@Test func languagePairsPersistInTheLibrary() async throws {
    let url = TestTemporaryDirectory.url.appendingPathComponent("language-pairs-\(UUID().uuidString).sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    #expect(try await store.languagePairs() == [])
    let pairs = [LanguagePair(learningLanguage: "uk", meaningLanguage: "en"), LanguagePair(learningLanguage: "ja", meaningLanguage: "en")]
    try await store.setLanguagePairs(pairs)
    let reopened = try ItemStore(databaseURL: url)
    try await reopened.bootstrap()
    #expect(try await reopened.languagePairs() == pairs, "Pairs survive a relaunch, in their order.")
    await #expect(throws: LanguagePairError.self) { try await reopened.setLanguagePairs([LanguagePair(learningLanguage: "1", meaningLanguage: "en")]) }
    #expect(try await reopened.languagePairs() == pairs, "A rejected change keeps the stored pairs.")
}

@Test func theLatestLanguagePairsEditWinsAndOnlyLocalEditsNeedSyncing() async throws {
    let url = TestTemporaryDirectory.url.appendingPathComponent("language-pairs-\(UUID().uuidString).sqlite")
    let store = try ItemStore(databaseURL: url)
    try await store.bootstrap()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let local = try await store.setLanguagePairs([LanguagePair(learningLanguage: "ja", meaningLanguage: "en")], now: start)
    #expect(try await store.unsyncedLanguagePairsChange() == local)

    let older = LanguagePairsChange(pairs: [LanguagePair(learningLanguage: "uk", meaningLanguage: "en")], changedAt: start.addingTimeInterval(-60))
    #expect(try await store.mergeLanguagePairsChanges([older]) == false, "An older edit from another device is ignored.")
    #expect(try await store.unsyncedLanguagePairsChange() == local, "The local edit still has to be sent.")

    let invalid = LanguagePairsChange(pairs: [LanguagePair(learningLanguage: "1", meaningLanguage: "en")], changedAt: start.addingTimeInterval(120))
    let newer = LanguagePairsChange(pairs: [LanguagePair(learningLanguage: "de", meaningLanguage: "uk")], changedAt: start.addingTimeInterval(60))
    #expect(try await store.mergeLanguagePairsChanges([invalid, newer, older]))
    #expect(try await store.languagePairs() == newer.pairs)
    #expect(try await store.unsyncedLanguagePairsChange() == nil, "A received edit is already in iCloud.")

    // A local edit replaces the received one even when this clock is behind.
    let edit = try await store.setLanguagePairs([LanguagePair(learningLanguage: "es", meaningLanguage: "en")], now: start)
    #expect(edit.supersedes(newer))
    #expect(try await store.unsyncedLanguagePairsChange() == edit)
    try await store.markLanguagePairsChangeSynced(edit.id)
    #expect(try await store.unsyncedLanguagePairsChange() == nil)
}

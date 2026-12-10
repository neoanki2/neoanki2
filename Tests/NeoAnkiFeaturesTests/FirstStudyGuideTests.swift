import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
@testable import NeoAnkiFeatures
import Testing

private final class MemorySampleDeckMarkers: SampleDeckMarkerStoring, @unchecked Sendable {
    var sampleDeckID: UUID?
}

@Suite @MainActor struct FirstStudyGuideTests {
    private let instant = Date(timeIntervalSince1970: 1_800_000_000)

    private func repository() async throws -> (URL, SQLiteLibraryRepository) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("first-study-\(UUID())")
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        return (root, repository)
    }

    @Test func freshLibraryHasNoSampleContentUntilRequested() async throws {
        let (root, repository) = try await repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let guide = FirstStudyGuide(library: repository, markers: MemorySampleDeckMarkers())
        #expect(guide.sampleDeckID == nil)
        #expect(try await repository.scopeSummary(scope: .allDecks, asOf: instant).itemCount == 0)
        #expect(try await repository.deckSummaries(asOf: instant).isEmpty)
        #expect(FirstStudyGuide.offersSampleDeck(libraryItemCount: 0))
        #expect(!FirstStudyGuide.offersSampleDeck(libraryItemCount: 1))
    }

    @Test func sampleDeckIsSmallDueNowAndRemovableInOneAction() async throws {
        let (root, repository) = try await repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let markers = MemorySampleDeckMarkers()
        let guide = FirstStudyGuide(library: repository, markers: markers)

        let id = try await guide.createSampleDeck(asOf: instant)
        #expect(markers.sampleDeckID == id && guide.sampleDeckID == id)
        let decks = try await repository.deckSummaries(asOf: instant)
        #expect(decks.map(\.name) == [SampleDeck.name])
        let summary = try await repository.scopeSummary(scope: .deck(id), asOf: instant)
        #expect(summary.itemCount == SampleDeck.cards.count)
        #expect(try await repository.dueCount(scope: .deck(id), asOf: instant) == SampleDeck.cards.count)
        // It uses the seeded Basic type instead of adding another type.
        #expect(try await repository.loadItemTypes().itemTypes.count == BuiltInItemTypes.all.count)

        // Content now exists, so the offer is withdrawn and a repeat is refused.
        await #expect(throws: SampleDeckError.libraryNotEmpty) { try await guide.createSampleDeck(asOf: instant) }

        try await guide.removeSampleDeck(asOf: instant)
        #expect(guide.sampleDeckID == nil && markers.sampleDeckID == nil)
        #expect(try await repository.deckSummaries(asOf: instant).isEmpty)
        #expect(try await repository.scopeSummary(scope: .allDecks, asOf: instant).itemCount == 0)
    }

    @Test func recreatesBasicWhenTheSeededTypeWasDeleted() async throws {
        let (root, repository) = try await repository()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await repository.deleteItemType(id: BuiltInItemTypes.basicID)
        let id = try await SampleDeck.create(on: repository, asOf: instant)
        #expect(try await repository.scopeSummary(scope: .deck(id), asOf: instant).itemCount == SampleDeck.cards.count)
    }

    @Test func markerForAMissingDeckIsForgotten() async throws {
        let (root, repository) = try await repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let markers = MemorySampleDeckMarkers()
        markers.sampleDeckID = UUID()
        let guide = FirstStudyGuide(library: repository, markers: markers)
        guide.reconcile(deckIDs: [])
        #expect(guide.sampleDeckID == nil && markers.sampleDeckID == nil)
    }

    @Test func studyHintFollowsOnlyTheFirstItemOfAnEmptyLibrary() async throws {
        let (root, repository) = try await repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LibraryFeatureModel(library: repository, sampleDeckMarkers: MemorySampleDeckMarkers())
        await model.bootstrap()
        let basic = try #require(model.itemTypes.first { $0.id == BuiltInItemTypes.basicID })
        try await model.createItem(itemType: basic, deckID: nil, values: [
            BuiltInItemTypes.frontFieldID: .text("Question"), BuiltInItemTypes.backFieldID: .text("Answer"),
        ])
        #expect(model.firstStudy.showsFirstItemHint)
        model.firstStudy.dismissFirstItemHint()
        await model.refresh()
        try await model.createItem(itemType: basic, deckID: nil, values: [
            BuiltInItemTypes.frontFieldID: .text("Second"), BuiltInItemTypes.backFieldID: .text("Answer"),
        ])
        #expect(!model.firstStudy.showsFirstItemHint, "The hint must not reappear once the library has content")
    }
}

import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing

/// The import review both shells configure. Mac journeys are covered by
/// `ImportModelTests`/`MacImportJourneyTests`, iOS ones by
/// `IOSTransferJourneyTests`; these pin the configuration differences.
@Suite @MainActor struct ImportReviewModelTests {
    @MainActor private struct Fixture {
        let root: URL
        let model: LibraryFeatureModel

        init() async throws {
            root = TestTemporaryDirectory.url.appendingPathComponent("import-review-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
            model = LibraryFeatureModel(library: repository)
            await model.bootstrap()
        }

        func write(_ name: String, _ data: Data) throws -> URL {
            let url = root.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }

        func review(_ configuration: ImportReviewConfiguration) -> ImportReviewModel {
            ImportReviewModel(configuration: configuration,
                authoringChoices: { [model] in try await model.authoringChoices(for: $0) },
                importItems: { [model] request in
                    (try await model.importItems(request.data, format: request.format, itemTypeID: request.itemTypeID,
                        deckID: request.deckID, skipsExistingItems: request.skipsExistingItems), nil)
                })
        }
    }

    private static let staged = ImportReviewConfiguration(acceptsPortableDecks: true, stagesPrivateCopy: true,
        previewsRows: true, closesWhenFinished: true, closesOnUnexpectedFailure: true)

    @Test func everyConfigurationRejectsAnOversizedFileBeforeReadingIt() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let large = try fixture.write("large.json", Data(repeating: 0x20, count: ImportLimits.maxPayloadBytes + 1))
        for configuration in [Self.staged, ImportReviewConfiguration(asksForMediaDirectory: true)] {
            let review = fixture.review(configuration)
            #expect(await review.select(large) == false)
            #expect(review.pending == nil)
            #expect(review.errorMessage?.contains("larger than 5 MB") == true)
        }
    }

    @Test func aStagedReviewReadsItsPrivateCopyAndRemovesItWhenFinished() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.write("items.json",
            Data(#"{"itemType":"Basic","rows":[{"Front":"Staged","Back":"Answer"}]}"#.utf8))
        let review = fixture.review(Self.staged)
        #expect(await review.select(source))
        let selection = try #require(review.pending)
        #expect(selection.url != source)
        #expect(selection.format.title == "JSON")
        #expect(selection.payload?.rows.count == 1)
        try FileManager.default.removeItem(at: source)

        #expect(await review.importPending())
        #expect(review.pending == nil)
        #expect(review.progressMessage == "Imported 1 item")
        #expect(!FileManager.default.fileExists(atPath: selection.url.path))
    }

    @Test func csvNeedsAnOfferedItemTypeAndPortableDecksNeedOptingIn() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let csv = try fixture.write("items.csv", Data("Front,Back\nAlpha,Beta\n".utf8))
        let review = fixture.review(ImportReviewConfiguration())
        #expect(await review.select(csv))
        #expect(review.needsItemTypeSelection)
        #expect(review.itemTypeID == BuiltInItemTypes.basicID, "The only offered type is preselected")
        review.itemTypeID = nil
        #expect(!review.canImport)
        review.itemTypeID = BuiltInItemTypes.basicID
        #expect(await review.importPending())
        #expect(review.finishedReport?.importedCount == 1)
        #expect(review.pending != nil, "A review that does not close itself stays until the shell closes it")

        let deck = try fixture.write("deck.\(PortableDeck.fileExtension)", Data())
        #expect(await review.select(deck) == false)
        #expect(review.errorMessage == "Choose a JSON or CSV file.")
        let mobile = fixture.review(Self.staged)
        #expect(await mobile.select(try fixture.write("notes.txt", Data())) == false)
        #expect(mobile.errorMessage == "Choose a .neodeck, .json, or .csv file.")
    }

    @Test func rowProblemsKeepTheReviewOpenWithoutAnAlert() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.write("rows.json",
            Data(#"{"itemType":"Basic","rows":[{"Front":"One","Back":"1"},{"Front":"Two"}]}"#.utf8))
        let review = fixture.review(Self.staged)
        #expect(await review.select(source))
        #expect(await review.importPending() == false)
        #expect(review.rowFailure?.issues.map(\.row) == [2])
        #expect(review.errorMessage == nil)
        #expect(review.pending != nil)
        #expect(!review.canImport, "A staged copy cannot change, so the fixed file is chosen again")
        review.cancel()
        #expect(review.pending == nil && review.rowFailure == nil)
    }

    @Test func onlyAReviewThatAsksForMediaFoldersWaitsForOne() async throws {
        let fixture = try await Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let source = try fixture.write("media.json",
            Data(#"{"itemType":"Basic","rows":[{"Front":{"path":"a.png"},"Back":"1"}]}"#.utf8))
        let mac = fixture.review(ImportReviewConfiguration(asksForMediaDirectory: true))
        #expect(await mac.select(source))
        #expect(mac.requiresMediaDirectory && !mac.canImport)
        #expect(mac.selectMediaDirectory(source) == false, "A file is not a media folder")
        #expect(mac.selectMediaDirectory(fixture.root))
        #expect(mac.canImport)

        let mobile = fixture.review(Self.staged)
        #expect(await mobile.select(source))
        #expect(!mobile.requiresMediaDirectory)
        mobile.cancel()
    }
}

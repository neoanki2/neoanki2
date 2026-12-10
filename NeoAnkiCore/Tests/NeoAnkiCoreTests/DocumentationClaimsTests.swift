import Foundation
import NeoAnkiTestSupport
import Testing

@testable import NeoAnkiCore

private struct DocumentationClaims: Decodable {
    struct Evidence: Decodable {
        let article: String
        let source: String
    }

    struct Media: Decodable {
        let article: String
        let source: String
        let maximumBytes: [String: Int]
        let allowedExtensions: [String: [String]]
    }

    struct ItemImport: Decodable {
        let article: String
        let source: String
        let maximumPayloadBytes: Int
        let maximumRows: Int
        let maximumFieldsPerRow: Int
        let maximumFieldBytes: Int
        let csvEncoding: String
        let maximumReportedRowIssues: Int
    }

    struct PortableDeck: Decodable {
        let article: String
        let source: String
        let formatVersion: Int
        let maximumFileBytes: Int64
        let maximumDecks: Int
        let maximumItemTypes: Int
        let maximumItems: Int
        let maximumFieldsPerType: Int
        let maximumTemplatesPerType: Int
        let maximumTagsPerItem: Int
        let maximumMediaAssets: Int
        let maximumTotalMediaBytes: Int64
    }

    struct Scheduling: Decodable {
        let article: String
        let source: String
        let minimumReviewOutcomes: Int
        let minimumReviewsPerCardForOutcome: Int
        let automaticMinimumNewReviewLogs: Int
        let automaticGrowthPercent: Int
        let automaticStaleIntervalDays: Int
    }

    struct Scheduler: Decodable {
        let article: String
        let source: String
        let model: String
        let reviewMinimumIntervalDays: Int
        let learningPolicy: String
        let defaultRequestRetention: Double
        let defaultMaximumIntervalDays: Int
    }

    let schemaVersion: Int
    let media: Media
    let itemImport: ItemImport
    let portableDeck: PortableDeck
    let scheduling: Scheduling
    let scheduler: Scheduler
}

private func documentationClaims() throws -> DocumentationClaims {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let url = repositoryRoot.appendingPathComponent("docs/claims.json")
    return try JSONDecoder().decode(
        DocumentationClaims.self,
        from: Data(contentsOf: url)
    )
}

@Test func documentationClaimsMatchProductionConstants() throws {
    let claims = try documentationClaims()
    #expect(claims.schemaVersion == 1)

    let mediaKinds: [(String, MediaKind)] = [
        ("audio", .audio),
        ("image", .image),
        ("gif", .gif),
        ("video", .video),
    ]
    for (name, kind) in mediaKinds {
        #expect(claims.media.maximumBytes[name] == MediaValidation.maxBytes(for: kind))
        #expect(Set(claims.media.allowedExtensions[name] ?? []) == MediaValidation.allowedExtensions(for: kind))
    }

    #expect(claims.itemImport.maximumPayloadBytes == ImportLimits.maxPayloadBytes)
    #expect(claims.itemImport.maximumRows == ImportLimits.maxRows)
    #expect(claims.itemImport.maximumFieldsPerRow == ImportLimits.maxFieldsPerRow)
    #expect(claims.itemImport.maximumFieldBytes == ImportLimits.maxFieldStringBytes)
    #expect(claims.itemImport.csvEncoding == "UTF-8")
    #expect(claims.itemImport.maximumReportedRowIssues == ImportValidationFailure.reportedIssueLimit)
    #expect(throws: ImportError.self) {
        try CSVImportAdapter(itemTypeName: "Basic").parse(Data([0xFF, 0xFE]))
    }

    let portable = PortableDeckLimits.default
    #expect(claims.portableDeck.formatVersion == PortableDeck.version)
    #expect(claims.portableDeck.maximumFileBytes == portable.maximumFileBytes)
    #expect(claims.portableDeck.maximumDecks == portable.maximumDecks)
    #expect(claims.portableDeck.maximumItemTypes == portable.maximumItemTypes)
    #expect(claims.portableDeck.maximumItems == portable.maximumItems)
    #expect(claims.portableDeck.maximumFieldsPerType == portable.maximumFieldsPerType)
    #expect(claims.portableDeck.maximumTemplatesPerType == portable.maximumTemplatesPerType)
    #expect(claims.portableDeck.maximumTagsPerItem == portable.maximumTagsPerItem)
    #expect(claims.portableDeck.maximumMediaAssets == portable.maximumMediaAssets)
    #expect(claims.portableDeck.maximumTotalMediaBytes == portable.maximumTotalMediaBytes)

    #expect(
        claims.scheduling.minimumReviewOutcomes
            == FSRSOptimizer.defaultMinimumObservations
    )
    #expect(
        claims.scheduling.minimumReviewsPerCardForOutcome
            == FSRSOptimizer.minimumReviewsPerCardForOutcome
    )
    #expect(
        claims.scheduling.automaticMinimumNewReviewLogs
            == FSRSOptimizationSchedule.defaultMinimumNewReviewLogs
    )
    #expect(
        Double(claims.scheduling.automaticGrowthPercent) / 100
            == FSRSOptimizationSchedule.defaultGrowthFraction
    )
    #expect(
        Double(claims.scheduling.automaticStaleIntervalDays) * 86_400
            == FSRSOptimizationSchedule.defaultStaleInterval
    )
    #expect(
        FSRSOptimizationSchedule.defaultMinimumReviewLogs
            == claims.scheduling.minimumReviewOutcomes
    )

    let scheduler = FSRSScheduler.Parameters()
    #expect(claims.scheduler.model == "FSRS-\(FSRSScheduler.Parameters.modelVersion)")
    #expect(
        claims.scheduler.reviewMinimumIntervalDays
            == FSRSScheduler.Parameters.minimumInterval
    )
    #expect(claims.scheduler.learningPolicy == LearningScheduler.policyIdentifier)
    #expect(
        claims.scheduler.defaultRequestRetention
            == scheduler.requestRetention
    )
    #expect(
        claims.scheduler.defaultMaximumIntervalDays
            == scheduler.maximumInterval
    )
}

@Test func documentedExampleDeckImports() async throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("example-deck-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("library.sqlite"))
    try await store.bootstrap()
    defer { try? FileManager.default.removeItem(at: directory) }
    let result = try await PortableDeck.importDeck(
        from: repositoryRoot.appendingPathComponent("docs/examples/Biology.neodeck"), into: store
    )
    #expect(result.itemCount == 2)
    #expect(try await store.deck(id: #require(result.deckIDs.first)).name == "Biology")
}

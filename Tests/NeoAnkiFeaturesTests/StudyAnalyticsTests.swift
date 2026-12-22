import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

@testable import NeoAnkiFeatures

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct StudyAnalyticsTests {
    private let endpoint = URL(string: "https://reports.example/v1/study-counts")!
    private let now = Date(timeIntervalSince1970: 20_000 * 86_400)

    @Test func consentGatesCollectionAndRevocationDiscardsPendingCounts() async throws {
        let directory = TestTemporaryDirectory.url.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (reports, output) = AsyncStream<StudyAnalyticsReport>.makeStream()
        var received = reports.makeAsyncIterator()
        let analytics = StudyAnalytics(endpoint: endpoint, directory: directory, clock: { [now] in now },
                                       uploadInterval: .seconds(60)) { _, report in
            output.yield(report)
        }

        #expect(!analytics.isEnabled)
        analytics.recordCompletedReview()
        try analytics.setEnabled(true)
        analytics.recordCompletedReview()
        analytics.recordCompletedReview()
        let first = try #require(await received.next())
        #expect(first.days == [.init(day: 20_000, reviews: 2)])

        analytics.recordCompletedReview()
        try analytics.setEnabled(false)
        #expect(!analytics.isEnabled)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "consent.json").path))
        analytics.recordCompletedReview()
        try analytics.setEnabled(true)
        analytics.recordCompletedReview()
        let next = try #require(await received.next())
        #expect(next.days == [.init(day: 20_000, reviews: 1)])
        #expect(next.installationID != first.installationID)
    }

    @Test func offlineCountsSurviveRestartAndRetainTheSameInstallationID() async throws {
        let directory = TestTemporaryDirectory.url.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (reports, output) = AsyncStream<StudyAnalyticsReport>.makeStream()
        var received = reports.makeAsyncIterator()
        let offline = StudyAnalytics(endpoint: endpoint, directory: directory, clock: { [now] in now }) { _, report in
            output.yield(report)
            throw URLError(.notConnectedToInternet)
        }
        try offline.setEnabled(true)
        offline.recordCompletedReview()
        let first = try #require(await received.next())

        let online = StudyAnalytics(endpoint: endpoint, directory: directory, clock: { [now] in now }) { _, report in
            output.yield(report)
        }
        #expect(online.isEnabled)
        online.flush()
        let retry = try #require(await received.next())
        #expect(retry == first)
        #expect(retry.days == [.init(day: 20_000, reviews: 1)])
    }

    @Test func nativeStudyCountsSavedGradesWithoutDoubleCountingGradeChanges() async throws {
        let directory = TestTemporaryDirectory.url.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ItemStore(databaseURL: directory.appending(path: "library.sqlite"))
        try await store.bootstrap()
        _ = try await PerformanceFixtures.seedBasicItems(count: 2, in: store)
        let analytics = StudyAnalytics(
            endpoint: endpoint, directory: directory.appending(path: "analytics"), clock: { [now] in now }
        ) { _, _ in throw URLError(.notConnectedToInternet) }
        let model = StudyFeatureModel(library: SQLiteLibraryRepository(store: store), scope: .allDecks,
                                      title: "Test", studyAnalytics: analytics)

        await model.start()
        await model.grade(.easy)
        #expect(model.reviewedCount == 1)
        try analytics.setEnabled(true)
        await model.grade(.easy)
        #expect(model.reviewedCount == 2)
        await model.changeLastGrade(to: .good)
        #expect(model.pendingGradeUndo?.rating == .good)

        let (reports, output) = AsyncStream<StudyAnalyticsReport>.makeStream()
        var received = reports.makeAsyncIterator()
        let exporter = StudyAnalytics(
            endpoint: endpoint, directory: directory.appending(path: "analytics"), clock: { [now] in now }
        ) { _, report in output.yield(report) }
        exporter.flush()
        let report = try #require(await received.next())
        #expect(report.days == [.init(day: 20_000, reviews: 1)])
    }
}

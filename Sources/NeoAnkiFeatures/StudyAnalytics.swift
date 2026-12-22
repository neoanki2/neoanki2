import Foundation
import Observation

/// Each report replaces a day's cumulative count, so retrying the same report cannot add reviews.
struct StudyAnalyticsReport: Codable, Equatable, Sendable {
    struct Day: Codable, Equatable, Sendable {
        let day: Int
        let reviews: Int
    }

    let installationID: UUID
    let days: [Day]
}

@MainActor
@Observable
public final class StudyAnalytics {
    public static let shared = StudyAnalytics(
        endpoint: endpoint(from: Bundle.main.object(forInfoDictionaryKey: "NeoAnkiStudyAnalyticsURL") as? String),
        directory: URL.applicationSupportDirectory.appending(path: "NeoAnki2 Study Analytics", directoryHint: .isDirectory)
    )

    private struct Consent: Codable {
        let installationID: UUID
        var totals: [Int: Int] = [:]
        var uploaded: [Int: Int] = [:]
    }

    private static let retainedDays = 90
    private static let maximumDailyReviews = 100_000

    @ObservationIgnored private var consent: Consent?
    @ObservationIgnored private var uploadTask: Task<Void, Never>?
    @ObservationIgnored private var nextUpload: ContinuousClock.Instant?
    private let stateFile: URL
    private let clock: @Sendable () -> Date
    private let upload: @Sendable (URL, StudyAnalyticsReport) async throws -> Void
    private let uploadInterval: Duration
    private let endpoint: URL?

    public private(set) var isEnabled: Bool
    public var isAvailable: Bool { endpoint != nil }

    init(
        endpoint: URL?,
        directory: URL,
        clock: @escaping @Sendable () -> Date = { .now },
        uploadInterval: Duration = .seconds(60),
        upload: @escaping @Sendable (URL, StudyAnalyticsReport) async throws -> Void = StudyAnalytics.send
    ) {
        self.endpoint = endpoint
        self.clock = clock
        self.upload = upload
        self.uploadInterval = uploadInterval
        let file = directory.appending(path: "consent.json")
        self.stateFile = file
        let state = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Consent.self, from: $0) }
        self.consent = state
        self.isEnabled = state != nil && endpoint != nil
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            guard isAvailable, !isEnabled else { return }
            try save(Consent(installationID: UUID()))
            isEnabled = true
        } else {
            // Remove persisted permission before returning. A failed removal leaves the switch on.
            do { try FileManager.default.removeItem(at: stateFile) }
            catch let error as CocoaError where error.code == .fileNoSuchFile {}
            consent = nil
            isEnabled = false
            uploadTask?.cancel()
            uploadTask = nil
            nextUpload = nil
        }
    }

    func recordCompletedReview() {
        guard isEnabled, var state = consent else { return }
        let day = today
        let oldest = day - Self.retainedDays + 1
        state.totals = state.totals.filter { $0.key >= oldest }
        state.uploaded = state.uploaded.filter { $0.key >= oldest }
        state.totals[day] = min((state.totals[day] ?? 0) + 1, Self.maximumDailyReviews)
        // Analytics failures must not interrupt grading.
        try? save(state)
        flush()
    }

    /// Schedules pending counts when the app returns to the foreground or another review completes.
    public func flush() {
        guard uploadTask == nil, isEnabled, let endpoint, let state = consent,
              !pendingDays(in: state).isEmpty else { return }
        let deadline = nextUpload
        uploadTask = Task { [weak self] in
            if let deadline { try? await ContinuousClock().sleep(until: deadline) }
            guard !Task.isCancelled, let self else { return }
            await self.sendPending(to: endpoint)
        }
    }

    private var today: Int { Int(floor(clock().timeIntervalSince1970 / 86_400)) }

    private func pendingDays(in state: Consent) -> [StudyAnalyticsReport.Day] {
        let day = today
        return state.totals.compactMap { date, count in
            guard date >= day - Self.retainedDays + 1, date <= day, count > (state.uploaded[date] ?? 0)
            else { return nil }
            return StudyAnalyticsReport.Day(day: date, reviews: count)
        }.sorted { $0.day < $1.day }
    }

    private func sendPending(to endpoint: URL) async {
        guard let state = consent else { return }
        let days = pendingDays(in: state)
        guard !days.isEmpty else { uploadTask = nil; return }
        nextUpload = ContinuousClock.now.advanced(by: uploadInterval)
        let report = StudyAnalyticsReport(installationID: state.installationID, days: days)
        do {
            try await upload(endpoint, report)
        } catch {
            if !Task.isCancelled { uploadTask = nil }
            return
        }
        guard !Task.isCancelled, var current = consent, current.installationID == state.installationID else { return }
        uploadTask = nil
        for day in days { current.uploaded[day.day] = day.reviews }
        do { try save(current) }
        catch { return }
        flush()
    }

    private func save(_ value: Consent) throws {
        var directory = stateFile.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        #endif
        try JSONEncoder().encode(value).write(to: stateFile, options: .atomic)
        consent = value
    }

    static func endpoint(from value: String?) -> URL? {
        guard let value, let components = URLComponents(string: value),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path == "/v1/study-counts" else { return nil }
        return components.url
    }

    nonisolated private static func send(to endpoint: URL, report: StudyAnalyticsReport) async throws {
        var request = URLRequest(url: endpoint, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(report)
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw URLError(.badServerResponse) }
    }

    nonisolated private static let session = URLSession(
        configuration: .ephemeral, delegate: RejectAnalyticsRedirects(), delegateQueue: nil
    )
}

private final class RejectAnalyticsRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

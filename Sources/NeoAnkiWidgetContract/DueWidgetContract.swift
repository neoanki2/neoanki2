import Foundation

// The due-count widget and the iOS app share only this module. It stays
// Foundation-only so the widget extension links no library, sync, or UI code.

public struct DueWidgetDeckSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let dueCount: Int
    public let nextDueAt: Date?

    public init(id: UUID, name: String, dueCount: Int, nextDueAt: Date?) {
        self.id = id
        self.name = name
        self.dueCount = max(0, dueCount)
        self.nextDueAt = nextDueAt
    }
}

/// The privacy-limited projection the app publishes for the widget: counts,
/// dates, and up to three deck names, never prompts or answers.
public struct DueWidgetSnapshot: Codable, Sendable, Equatable {
    public let totalDueCount: Int
    public let nextDueAt: Date?
    public let decks: [DueWidgetDeckSummary]
    public let updatedAt: Date

    public init(totalDueCount: Int, nextDueAt: Date?, decks: [DueWidgetDeckSummary], updatedAt: Date = .now) {
        self.totalDueCount = max(0, totalDueCount)
        self.nextDueAt = nextDueAt
        self.decks = Array(decks.prefix(3))
        self.updatedAt = updatedAt
    }

    /// The widget shows counts, the next due date, and decks, never
    /// `updatedAt`. An identical display needs no timeline reload.
    public func hasSameDisplay(as other: DueWidgetSnapshot) -> Bool {
        totalDueCount == other.totalDueCount && nextDueAt == other.nextDueAt && decks == other.decks
    }
}

/// Identifiers both processes must agree on. The suite name also appears in
/// both targets' App Group entitlements; the key names a stored format, so a
/// changed encoding needs a new key rather than a reinterpretation of this one.
public enum DueWidgetContract {
    public static let appGroupSuiteName = "group.com.neoanki2.shared"
    public static let snapshotKey = "due-widget-snapshot-v1"
    public static let widgetKind = "NeoAnkiDueWidget"

    public static func encode(_ snapshot: DueWidgetSnapshot) throws -> Data {
        try JSONEncoder().encode(snapshot)
    }

    public static func decode(_ data: Data) -> DueWidgetSnapshot? {
        try? JSONDecoder().decode(DueWidgetSnapshot.self, from: data)
    }

    /// The last published snapshot, or `nil` when none was written or it
    /// cannot be read.
    public static func loadSnapshot(from defaults: UserDefaults?) -> DueWidgetSnapshot? {
        defaults?.data(forKey: snapshotKey).flatMap(decode)
    }

    /// Opens study of every deck (the whole widget's tap target).
    public static var studyAllDecksURL: URL {
        NeoAnkiURL.make(host: "study", queryItems: [URLQueryItem(name: "kind", value: "all")])
    }

    /// Opens one deck, including its subdecks.
    public static func deckURL(_ id: UUID) -> URL {
        NeoAnkiURL.make(host: "scope", queryItems: [
            URLQueryItem(name: "kind", value: "deck"), URLQueryItem(name: "id", value: id.uuidString),
        ])
    }
}

/// Builds `neoanki2://` links. `AppDeepLink` in NeoAnkiApplication parses
/// them and builds every other link through this function too.
public enum NeoAnkiURL {
    public static let scheme = "neoanki2"

    public static func make(host: String, queryItems: [URLQueryItem]) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else { preconditionFailure("Invalid NeoAnki2 link host: \(host)") }
        return url
    }
}

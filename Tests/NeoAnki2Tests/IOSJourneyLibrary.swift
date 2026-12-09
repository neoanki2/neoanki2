import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

/// A disposable SQLite library opened through the same feature model the iOS
/// app composes in `Platforms/iOS/NeoAnkiIOSApp.swift`, for the iOS journey tests.
@MainActor
final class IOSJourneyLibrary {
    let root: URL
    let repository: SQLiteLibraryRepository
    private(set) var model: LibraryFeatureModel

    init() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ios-journey-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        model = Self.makeModel(repository)
        await model.bootstrap(startSync: false)
    }

    var packsURL: URL { root.appendingPathComponent("Vocabulary Packs", isDirectory: true) }

    /// Opens the same database again, as a relaunch does.
    func relaunch() async {
        model = Self.makeModel(repository)
        await model.bootstrap(startSync: false)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func deck(named name: String) throws -> DeckSummary {
        guard let deck = model.decks.first(where: { $0.name == name }) else { throw IOSJourneyError.missing(name) }
        return deck
    }

    func itemType(named name: String) async throws -> ItemType {
        guard let type = try await repository.loadItemTypes().itemTypes.first(where: { $0.name == name }) else {
            throw IOSJourneyError.missing(name)
        }
        return type
    }

    private static func makeModel(_ repository: SQLiteLibraryRepository) -> LibraryFeatureModel {
        LibraryFeatureModel(library: repository, sampleDeckMarkers: IOSJourneySampleMarkers())
    }
}

enum IOSJourneyError: Error { case missing(String) }

private final class IOSJourneySampleMarkers: SampleDeckMarkerStoring, @unchecked Sendable {
    var sampleDeckID: UUID?
}

/// Text a study screen shows for `card`: prompt content before reveal, and
/// every component after it.
func iosJourneyStudyText(_ card: DueCard, revealed: Bool) -> [String] {
    SideContent.resolvedComponents(for: card.template, from: card.item).compactMap { component in
        let decision = ContentVisibilityPolicy.decision(for: component.value, revealMode: component.presentation.reveal,
                                                        isAnswerRevealed: revealed)
        guard decision.rendering == .content else { return nil }
        switch component.value {
        case let .text(text, _): return text
        case let .rich(spans): return spans.map(\.text).joined()
        case let .cloze(text, blanks): return ClozeValidation.displayText(from: text, blanks: blanks, revealed: revealed)
        default: return nil
        }
    }
}

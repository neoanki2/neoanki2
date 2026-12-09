import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Remembers which deck on this device was created as the sample deck, so its
/// one-step removal can be offered. The marker is device-local on purpose: it
/// is a presentation hint, not library data. On other devices the synced deck
/// is ordinary content and is removed with the normal deck deletion.
public protocol SampleDeckMarkerStoring: AnyObject, Sendable {
    var sampleDeckID: UUID? { get set }
}

public final class UserDefaultsSampleDeckMarkerStore: SampleDeckMarkerStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "neoanki.firstStudy.sampleDeckID"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var sampleDeckID: UUID? {
        get { defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: key) }
    }
}

/// The optional path from an empty library to a first review: an explicitly
/// requested sample deck and a short "Study now" hint after the first item.
/// Nothing here creates content on its own.
@MainActor @Observable
public final class FirstStudyGuide {
    public private(set) var sampleDeckID: UUID?
    public private(set) var showsFirstItemHint = false
    public private(set) var isWorking = false

    @ObservationIgnored private let library: any LibraryRepository
    @ObservationIgnored private let markers: any SampleDeckMarkerStoring

    public init(library: any LibraryRepository, markers: any SampleDeckMarkerStoring = UserDefaultsSampleDeckMarkerStore()) {
        self.library = library
        self.markers = markers
        sampleDeckID = markers.sampleDeckID
    }

    /// The sample deck is offered only while the whole library is empty.
    public static func offersSampleDeck(libraryItemCount: Int) -> Bool { libraryItemCount == 0 }

    /// Creates the sample deck on request and returns its identifier.
    public func createSampleDeck(asOf now: Date = .now) async throws -> UUID {
        guard !isWorking else { throw SampleDeckGuideBusy() }
        isWorking = true
        defer { isWorking = false }
        let id = try await SampleDeck.create(on: library, asOf: now)
        markers.sampleDeckID = id
        sampleDeckID = id
        // The sample deck goes straight to study; no separate hint is needed.
        showsFirstItemHint = false
        return id
    }

    /// Deletes the sample deck with its items and cards in one action.
    public func removeSampleDeck(asOf now: Date = .now) async throws {
        guard let id = sampleDeckID, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        let context = NativeCommandContext(operation: "remove-sample-deck", input: Data(id.uuidString.utf8))
        _ = try await NativeLibraryCommands.perform(on: library, context: context) {
            try await library.commitDeckDeletion(id: id, policy: .deleteSubtreeAndItems, asOf: now)
        }
        forgetSampleDeck()
    }

    /// Drops a marker whose deck no longer exists (deleted here or elsewhere).
    public func reconcile(deckIDs: Set<UUID>) {
        guard let id = sampleDeckID, !deckIDs.contains(id) else { return }
        forgetSampleDeck()
    }

    /// Call after the learner saves an item. The hint appears only for the
    /// first item of a previously empty library.
    public func itemCreated(libraryWasEmpty: Bool) {
        if libraryWasEmpty { showsFirstItemHint = true }
    }

    public func dismissFirstItemHint() { showsFirstItemHint = false }

    private func forgetSampleDeck() {
        markers.sampleDeckID = nil
        sampleDeckID = nil
    }
}

public struct SampleDeckGuideBusy: LocalizedError, Sendable {
    public var errorDescription: String? { "The sample deck is already being prepared." }
}

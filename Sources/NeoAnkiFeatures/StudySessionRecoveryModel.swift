import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// The home-screen offer to resume the study session saved on this device.
/// Only cheap checks run here; the session revalidates every card on resume.
@MainActor @Observable
public final class StudySessionRecoveryModel {
    public struct Offer: Equatable, Sendable {
        public let scope: DeckScope
        public let title: String
        public let reviewedCount: Int
        public let remainingEstimate: Int
        public let undoableGradeCount: Int
        public let savedAt: Date
    }

    public private(set) var offer: Offer?
    private let library: any LibraryBrowsing
    private var store: StudySessionSnapshotStore?
    private var didResolveStore = false
    private let clock: @Sendable () -> Date

    public init(library: any LibraryBrowsing, clock: @escaping @Sendable () -> Date = { .now }) {
        self.library = library
        self.clock = clock
    }

    public func refresh() async {
        if !didResolveStore {
            didResolveStore = true
            store = await (library as? any LibraryStudySessionRecovering)?.studySessionSnapshotStore()
        }
        guard let store, let snapshot = store.load() else {
            offer = nil
            return
        }
        let now = clock()
        guard let libraryID = try? await library.libraryID() else { return }
        let rollover = (try? await (library as? any LibraryScheduling)?.studyDayRolloverMinutes())
            ?? StudyDay.defaultRolloverMinutes
        guard snapshot.validity(libraryID: libraryID, now: now, rolloverMinutes: rollover) == .valid else {
            store.clear()
            offer = nil
            return
        }
        offer = Offer(scope: snapshot.scope.scope, title: snapshot.title, reviewedCount: snapshot.reviewedCount,
                      remainingEstimate: snapshot.remainingEstimate,
                      undoableGradeCount: snapshot.undoStack.count, savedAt: snapshot.savedAt)
    }

    /// Forget the saved session. Committed reviews are unaffected.
    public func discard() {
        store?.clear()
        offer = nil
    }

    /// Hide the offer while its session is open, so it cannot be resumed twice.
    public func consume() { offer = nil }
}

public extension StudySessionRecoveryModel.Offer {
    /// "3 reviewed · about 12 left"
    var summary: String {
        var parts = ["\(reviewedCount) reviewed"]
        if remainingEstimate > 0 { parts.append("about \(remainingEstimate) left") }
        return parts.joined(separator: " · ")
    }
}

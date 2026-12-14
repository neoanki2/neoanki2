import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// Course progress for the deck home on both platforms. It loads the scope's
/// course path and reports where the learner stands; the hosts only render it.
@MainActor
@Observable
public final class CourseFeatureModel {
    public private(set) var progress: CourseProgress?
    public private(set) var scope: DeckScope?

    @ObservationIgnored private let loadProgress: @Sendable (DeckScope) async -> CourseProgress?
    @ObservationIgnored private var generation = 0

    /// A library without courses always reports no progress.
    public convenience init(library: Any) {
        let courses = library as? any LibraryCourseStudying
        self.init { scope in try? await courses?.courseProgress(in: scope) }
    }

    public init(loadProgress: @escaping @Sendable (DeckScope) async -> CourseProgress?) {
        self.loadProgress = loadProgress
    }

    /// A strict course's next lesson can open in study now, even with no cards due.
    public var isLessonReady: Bool { progress?.isLessonReady ?? false }

    /// Clears progress for a different scope first, so a stale course never
    /// shows on another deck while the new one loads.
    public func load(scope: DeckScope) async {
        generation &+= 1
        let current = generation
        if self.scope != scope {
            self.scope = scope
            progress = nil
        }
        let loaded = await loadProgress(scope)
        guard current == generation, !Task.isCancelled else { return }
        progress = loaded
    }
}

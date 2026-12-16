import Foundation
import NeoAnkiApplication
import NeoAnkiCore

/// Deck home's practice counts beside New: **Waiting** cards are available
/// but held for a later introduction slot, **Locked** stages need more
/// practice. Both appear only when nonzero, so libraries without practice
/// progression read exactly as before.
public struct StudyPracticeCounts: Equatable, Sendable {
    public let waiting: Int
    public let locked: Int

    public init(_ counts: PracticeIntroductionCounts?) {
        waiting = max(0, counts?.waiting ?? 0)
        locked = max(0, counts?.locked ?? 0)
    }

    public var isEmpty: Bool { waiting == 0 && locked == 0 }

    /// "30 waiting", "216 locked", in that order, nonzero only.
    public var parts: [String] {
        [(waiting, "waiting"), (locked, "locked")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
    }

    /// New counts unlocked cards awaiting their first grade. Locked stages
    /// have never been graded, so the store counts them as not started;
    /// they are reported as Locked instead. Waiting cards stay in New.
    public func newCount(notStarted: Int) -> Int {
        max(0, notStarted - locked)
    }
}

import Foundation
import NeoAnkiCore

/// Plain-language partitions of a scope's due work, read before a session.
/// Shared by Mac and mobile so both describe the same numbers the same way;
/// the study stage never shows them.
public struct ScopeDueBreakdown: Sendable, Equatable {
    public struct Part: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case due, learning, new }
        public var id: Kind { kind }
        public let kind: Kind
        public let count: Int
        public var text: String {
            switch kind {
            case .due: "\(count) due"
            case .learning: "\(count) learning"
            case .new: "\(count) new"
            }
        }
    }

    /// Nonzero partitions of the due headline: due reviews as one pile however
    /// long ago they fell due, then learning steps, then new material.
    public let parts: [Part]
    /// New cards the next study day would introduce, reported only once
    /// today's daily limits have used up the new-card allowance.
    public let newCardsTomorrowCount: Int

    public init(summary: ScopeSummary) {
        parts = [
            Part(kind: .due, count: summary.dueReviewCount),
            Part(kind: .learning, count: summary.dueLearningCount),
            Part(kind: .new, count: summary.availableNewCount),
        ].filter { $0.count > 0 }
        newCardsTomorrowCount = summary.newCardsTomorrowCount
    }

    /// The breakdown only helps when the headline mixes more than one kind.
    public var line: String? {
        parts.count > 1 ? parts.map(\.text).joined(separator: " · ") : nil
    }

    /// "Up to": edits and the rest of today's study can still change what the
    /// next day admits.
    public var newCardsTomorrowLine: String? {
        guard newCardsTomorrowCount > 0 else { return nil }
        let noun = newCardsTomorrowCount == 1 ? "new card" : "new cards"
        return "Up to \(newCardsTomorrowCount) \(noun) tomorrow."
    }
}

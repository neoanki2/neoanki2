import Foundation
import NeoAnkiCore

/// Plain-language partitions of a scope's due work, read before a session.
/// Shared by Mac and mobile so both describe the same numbers the same way;
/// the study stage never shows them.
public struct ScopeDueBreakdown: Sendable, Equatable {
    public struct Part: Sendable, Equatable, Identifiable {
        public enum Kind: String, Sendable { case overdue, dueToday, learning, new }
        public var id: Kind { kind }
        public let kind: Kind
        public let count: Int
        public var text: String {
            switch kind {
            case .overdue: "\(count) overdue"
            case .dueToday: "\(count) due today"
            case .learning: "\(count) learning"
            case .new: "\(count) new"
            }
        }
    }

    /// Nonzero partitions of the due headline, in the order they are studied
    /// against: missed work, today's reviews, learning steps, then new material.
    public let parts: [Part]
    /// New cards the next study day would introduce, reported only once
    /// today's daily limits have used up the new-card allowance.
    public let newCardsTomorrowCount: Int
    public let overdueReviewCount: Int
    /// Whole days the oldest overdue review has waited past its due date.
    public let oldestOverdueDays: Int?

    public init(summary: ScopeSummary, asOf now: Date = .now) {
        parts = [
            Part(kind: .overdue, count: summary.overdueReviewCount),
            Part(kind: .dueToday, count: summary.dueTodayReviewCount),
            Part(kind: .learning, count: summary.dueLearningCount),
            Part(kind: .new, count: summary.availableNewCount),
        ].filter { $0.count > 0 }
        newCardsTomorrowCount = summary.newCardsTomorrowCount
        overdueReviewCount = summary.overdueReviewCount
        oldestOverdueDays = summary.oldestOverdueAt.map { max(1, Int(now.timeIntervalSince($0) / 86_400)) }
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

    public var backlogLine: String? {
        guard overdueReviewCount > 0 else { return nil }
        let noun = overdueReviewCount == 1 ? "review is" : "reviews are"
        guard let days = oldestOverdueDays else { return "\(overdueReviewCount) \(noun) overdue." }
        let age = days == 1 ? "1 day" : "\(days) days"
        return "Backlog: \(overdueReviewCount) \(noun) overdue, the oldest by \(age)."
    }
}

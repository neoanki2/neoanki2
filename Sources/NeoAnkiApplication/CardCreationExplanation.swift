import Foundation
import NeoAnkiCore

/// Plain-language descriptions of the cards an edit adds or retires. Reasons
/// come from `CardCreationPreview`, which shares generation keys with
/// reconciliation; this type only words them.
public enum CardCreationExplanation {
    public struct Line: Hashable, Sendable {
        /// Nil for the trailing "more changes" note.
        public let kind: CardCreationChange.Kind?
        public let text: String
    }

    /// One line per distinct change. Identical lines across many items (an
    /// item-type edit) are grouped with a count, added changes first.
    public static func entries(for preview: CardCreationPreview, limit: Int = 8) -> [Line] {
        var order: [Line] = []
        var counts: [Line: Int] = [:]
        for change in preview.changes {
            let line = Line(kind: change.kind, text: describe(change))
            if counts[line] == nil { order.append(line) }
            counts[line, default: 0] += 1
        }
        var result = order.prefix(limit).map { line in
            let count = counts[line] ?? 1
            return count > 1 ? Line(kind: line.kind, text: "\(line.text) (\(count) cards)") : line
        }
        let hidden = order.count - min(order.count, limit)
        if hidden > 0 { result.append(Line(kind: nil, text: "\(hidden) more change\(hidden == 1 ? "" : "s") not shown.")) }
        return result
    }

    public static func lines(for preview: CardCreationPreview, limit: Int = 8) -> [String] {
        entries(for: preview, limit: limit).map(\.text)
    }

    public static func describe(_ change: CardCreationChange) -> String {
        let subject = subject(for: change.reason)
        let lead = change.cardSetupName.map { "\($0): \(subject)" }
            ?? subject.prefix(1).uppercased() + subject.dropFirst()
        switch change.kind {
        case .added:
            let outcome = change.startsSuspended ? "starts suspended" : "starts as a new card"
            return "\(lead) — \(outcome)."
        case .retired:
            return "\(lead) — its schedule is deleted; recorded reviews are kept."
        }
    }

    /// The short summary used where space is limited.
    public static func summary(for preview: CardCreationPreview) -> String {
        if preview.retired == 0, preview.added > 0, preview.kept == 0 {
            let suspended = preview.addedSuspended > 0 ? " \(preview.addedSuspended) start suspended." : ""
            return "Creates \(cards(preview.added)).\(suspended)"
        }
        if preview.retired == 0, preview.added > 0 {
            let suspended = preview.addedSuspended > 0 ? " \(preview.addedSuspended) start suspended." : ""
            return "Adds \(cards(preview.added)); \(cards(preview.kept)) keep their schedules.\(suspended)"
        }
        let counts = "Keep \(preview.kept), add \(preview.added), and retire \(preview.retired) cards."
        return preview.addedSuspended == 0 ? counts : counts + " \(preview.addedSuspended) new cards start suspended."
    }

    /// Summary plus every grouped change, for confirmations.
    public static func message(for preview: CardCreationPreview) -> String {
        ([summary(for: preview)] + lines(for: preview)).joined(separator: "\n")
    }

    private static func cards(_ count: Int) -> String { "\(count) card\(count == 1 ? "" : "s")" }

    private static func subject(for reason: CardCreationChangeReason) -> String {
        switch reason {
        case .cardSetupAdded: "new Card setup"
        case .cardSetupRemoved: "Card setup removed"
        case let .clozeGroupAdded(group): "new cloze Group \(group)"
        case let .clozeGroupRemoved(group): "cloze Group \(group) removed"
        case let .occlusionGroupAdded(group): "new image region Group \(group)"
        case let .occlusionGroupRemoved(group): "image region Group \(group) removed"
        case let .listRowAdded(list, row): row > 0 ? "new \(list) row \(row)" : "new \(list) row"
        case let .listRowRemoved(list, row): row > 0 ? "\(list) row \(row) removed" : "\(list) row removed"
        case .conditionMet: "its creation condition is now met"
        case .conditionNoLongerMet: "its creation condition is no longer met"
        }
    }
}

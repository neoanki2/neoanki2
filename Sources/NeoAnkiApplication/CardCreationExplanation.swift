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

    /// One line per distinct change. Identical changes across many items (an
    /// item-type edit) or rows (a new list row) are grouped with a count,
    /// added changes first. A named list row leads with its label and count,
    /// such as "Play: 60 BPM · 12 cards".
    public static func entries(for preview: CardCreationPreview, limit: Int = 8) -> [Line] {
        var order: [Group] = []
        var counts: [Group: Int] = [:]
        for change in preview.changes {
            let group = Group(kind: change.kind, cardSetupName: change.cardSetupName,
                              reason: change.reason, startsSuspended: change.startsSuspended)
            if counts[group] == nil { order.append(group) }
            counts[group, default: 0] += 1
        }
        var result = order.prefix(limit).map { group in
            let count = counts[group] ?? 1
            if let text = describeLabeledRow(group, count: count) { return Line(kind: group.kind, text: text) }
            let text = describe(kind: group.kind, cardSetupName: group.cardSetupName,
                                reason: group.reason, startsSuspended: group.startsSuspended)
            return Line(kind: group.kind, text: count > 1 ? "\(text) (\(count) cards)" : text)
        }
        let hidden = order.count - min(order.count, limit)
        if hidden > 0 { result.append(Line(kind: nil, text: "\(hidden) more change\(hidden == 1 ? "" : "s") not shown.")) }
        return result
    }

    private struct Group: Hashable {
        let kind: CardCreationChange.Kind
        let cardSetupName: String?
        let reason: CardCreationChangeReason
        let startsSuspended: Bool
    }

    /// "Play: 60 BPM · 12 cards — new Tempo row; they start as new cards."
    private static func describeLabeledRow(_ group: Group, count: Int) -> String? {
        let list: String, label: String
        switch group.reason {
        case let .listRowAdded(name, _, rowLabel?), let .listRowRemoved(name, _, rowLabel?):
            list = name; label = rowLabel
        default:
            return nil
        }
        let lead = group.cardSetupName.map { "\($0): \(label)" } ?? label
        let one = count == 1
        switch group.kind {
        case .added:
            let outcome = group.startsSuspended
                ? (one ? "it starts suspended" : "they start suspended")
                : (one ? "it starts as a new card" : "they start as new cards")
            return "\(lead) · \(cards(count)) — new \(list) row; \(outcome)."
        case .retired:
            let schedule = one ? "its schedule is deleted" : "their schedules are deleted"
            return "\(lead) · \(cards(count)) — \(list) row removed; \(schedule), recorded reviews are kept."
        }
    }

    public static func lines(for preview: CardCreationPreview, limit: Int = 8) -> [String] {
        entries(for: preview, limit: limit).map(\.text)
    }

    public static func describe(_ change: CardCreationChange) -> String {
        describe(kind: change.kind, cardSetupName: change.cardSetupName,
                 reason: change.reason, startsSuspended: change.startsSuspended)
    }

    private static func describe(kind: CardCreationChange.Kind, cardSetupName: String?,
                                 reason: CardCreationChangeReason, startsSuspended: Bool) -> String {
        let subject = subject(for: reason)
        let lead = cardSetupName.map { "\($0): \(subject)" }
            ?? subject.prefix(1).uppercased() + subject.dropFirst()
        switch kind {
        case .added:
            let outcome = startsSuspended ? "starts suspended" : "starts as a new card"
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
        case let .listRowAdded(list, row, label):
            label.map { "new \(list) row \($0)" } ?? (row > 0 ? "new \(list) row \(row)" : "new \(list) row")
        case let .listRowRemoved(list, row, label):
            label.map { "\(list) row \($0) removed" } ?? (row > 0 ? "\(list) row \(row) removed" : "\(list) row removed")
        case .conditionMet: "its creation condition is now met"
        case .conditionNoLongerMet: "its creation condition is no longer met"
        }
    }
}

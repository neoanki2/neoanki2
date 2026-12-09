import Foundation

/// Groups sync issues by what the learner can do about them.
public enum SyncIssueGroup: Int, Sendable, CaseIterable, Comparable {
    case conflicts, incoming, outgoing, attachments, history

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .conflicts: "Edited on More Than One Device"
        case .incoming: "Changes from Other Devices"
        case .outgoing: "Changes from This Device"
        case .attachments: "Attachments"
        case .history: "Study History"
        }
    }
}

/// Plain-language wording for a sync issue, with the technical detail kept
/// separately for troubleshooting. Works for issues persisted by any release.
public struct SyncIssuePresentation: Sendable, Equatable {
    public let group: SyncIssueGroup
    public let title: String
    public let message: String
    public let nextStep: String
    public let technicalDetail: String
    public let symbol: String

    /// Releases before 2026-12 stored the raw error after this prefix.
    static let legacyFailurePrefix = "Sync work was preserved for recovery: "
    static let legacyConflictSummary = "A change from another device was accepted. Your prior version is preserved."

    public init(_ issue: SyncIssue) {
        let group = Self.group(kind: issue.kind, resourceID: issue.resourceID)
        self.group = group
        let legacyDetail = issue.summary.hasPrefix(Self.legacyFailurePrefix)
            ? String(issue.summary.dropFirst(Self.legacyFailurePrefix.count)) : nil
        let isLegacyOrDefault = legacyDetail != nil || issue.summary == Self.legacyConflictSummary
            || issue.summary.isEmpty
        let restorable = issue.conflictCopy?.isRestorable == true
        title = Self.title(kind: issue.kind, group: group, cause: issue.cause)
        message = isLegacyOrDefault
            ? Self.message(kind: issue.kind, group: group, cause: issue.cause)
            : issue.summary
        nextStep = Self.nextStep(kind: issue.kind, group: group, cause: issue.cause, restorable: restorable)
        symbol = switch group {
        case .conflicts: "doc.on.doc"
        case .incoming: "icloud.and.arrow.down"
        case .outgoing: "icloud.and.arrow.up"
        case .attachments: "photo.badge.exclamationmark"
        case .history: "chart.bar"
        }
        var lines = ["Reference: \(issue.resourceID)", "Recorded: \(issue.createdAt.ISO8601Format())"]
        if let copy = issue.conflictCopy {
            lines.append("Preserved copy: \(copy.resourceKind) from device \(copy.sourceDeviceID)")
        }
        if let detail = issue.detail ?? legacyDetail, !detail.isEmpty { lines.append(detail) }
        technicalDetail = lines.joined(separator: "\n")
    }

    /// The summary stored with a new issue. Older releases display it as is.
    public static func summary(kind: SyncIssueKind, resourceID: String, cause: SyncIssueCause?) -> String {
        message(kind: kind, group: group(kind: kind, resourceID: resourceID), cause: cause)
    }

    public static func group(kind: SyncIssueKind, resourceID: String) -> SyncIssueGroup {
        switch kind {
        case .itemConflict, .deckConflict, .itemTypeConflict, .deleteVersusEdit: return .conflicts
        case .mediaFailure: return .attachments
        case .invalidRemoteChange:
            switch resourceID {
            case "sync-upload": return .outgoing
            case "sync-media": return .attachments
            case "sync-statistics", "sync-learningTime", "sync-knownWords": return .history
            default: return .incoming
            }
        }
    }

    private static func title(kind: SyncIssueKind, group: SyncIssueGroup, cause: SyncIssueCause?) -> String {
        if cause == .storageFull { return "iCloud Storage Is Full" }
        switch kind {
        case .itemConflict: return "An Item Changed on Two Devices"
        case .deckConflict: return "A Deck Changed on Two Devices"
        case .itemTypeConflict: return "An Item Type Changed on Two Devices"
        case .deleteVersusEdit: return "Deleted on One Device, Edited on Another"
        case .mediaFailure: return "An Attachment Couldn’t Sync"
        case .invalidRemoteChange:
            switch group {
            case .outgoing: return "Some Changes Haven’t Uploaded"
            case .attachments: return "An Attachment Couldn’t Sync"
            case .history: return "Study History Hasn’t Synced"
            default: return "Some Changes Couldn’t Be Applied"
            }
        }
    }

    private static func message(kind: SyncIssueKind, group: SyncIssueGroup, cause: SyncIssueCause?) -> String {
        switch group {
        case .conflicts:
            return kind == .deleteVersusEdit
                ? "NeoAnki2 kept the synced result. The other version is saved on this device."
                : "NeoAnki2 kept the synced version. Your earlier version is saved on this device."
        case .attachments:
            if cause == .storageFull {
                return "An image, audio, or video file couldn’t upload because iCloud storage is full. Your cards and reviews are safe."
            }
            return "An image, audio, or video file couldn’t be transferred or didn’t pass its integrity check. Your cards and reviews are safe; the attachment shows as missing until it arrives."
        case .outgoing:
            if cause == .storageFull {
                return "Your changes are saved on this device but can’t upload because iCloud storage is full."
            }
            return "Your changes are saved on this device and will upload once the problem clears."
        case .history:
            return "Statistics, learning time, or known words from this device are saved locally but haven’t synced yet."
        case .incoming:
            switch cause {
            case .newerFormat:
                return "Another device sent changes this version of NeoAnki2 can’t read. They are kept on this device and nothing in your library was changed."
            case .missingDependency:
                return "Some changes arrived before the decks or item types they need. They are kept on this device and nothing in your library was changed."
            default:
                return "Changes from another device are saved on this device but couldn’t be added to your library yet. Nothing in your library was changed."
            }
        }
    }

    private static func nextStep(kind: SyncIssueKind, group: SyncIssueGroup, cause: SyncIssueCause?,
                                 restorable: Bool) -> String {
        if cause == .storageFull { return "Free up iCloud storage, then choose Retry." }
        switch group {
        case .conflicts:
            return restorable
                ? "Choose Restore as New Copy to keep both versions, or Dismiss if you don’t need the earlier one."
                : "No action is needed. Dismiss this after you’ve checked the synced version."
        case .attachments:
            return "Choose Retry. If the file is still missing, use Check Missing Media to request it again, or re-add it on the device that has it."
        case .outgoing, .history:
            return "Choose Retry, or keep studying. NeoAnki2 also retries automatically."
        case .incoming:
            if cause == .newerFormat { return "Update NeoAnki2 on this device, then choose Retry." }
            return "Choose Retry. If it keeps happening, update NeoAnki2 on every device, then retry."
        }
    }
}

public extension Array where Element == SyncIssue {
    /// Issues grouped in display order, newest first within each group.
    func groupedForDisplay() -> [(group: SyncIssueGroup, issues: [SyncIssue])] {
        let grouped = Dictionary(grouping: self) { SyncIssueGroup.group(for: $0) }
        return grouped.keys.sorted().map { key in
            (key, grouped[key]!.sorted { $0.createdAt > $1.createdAt })
        }
    }
}

extension SyncIssueGroup {
    static func group(for issue: SyncIssue) -> SyncIssueGroup {
        SyncIssuePresentation.group(kind: issue.kind, resourceID: issue.resourceID)
    }
}

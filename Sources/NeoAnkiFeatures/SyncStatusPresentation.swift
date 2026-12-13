import Foundation
import NeoAnkiApplication

/// The words and symbols both app shells use for a sync state, matching the
/// user guide's "Sync status and issues" section.
public enum SyncStatusPresentation {
    /// The one-line status shown in Settings.
    public static func title(_ status: SyncStatus) -> String {
        switch status {
        case .offline: "Offline"
        case let .waitingForCloud(date): "iCloud busy · retries at \(time(date))"
        case .syncing: "Syncing"
        case .current: "Current"
        case .reconcilingCardUpdates: "Library and reviews up to date"
        case .accountUnavailable: "Account unavailable"
        case .needsAttention: "Needs attention"
        }
    }

    /// An SF Symbol name for the state.
    public static func symbol(_ status: SyncStatus) -> String {
        switch status {
        case .offline: "icloud.slash"
        case .waitingForCloud: "clock"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .current, .reconcilingCardUpdates: "checkmark.icloud"
        case .accountUnavailable: "person.crop.circle.badge.exclamationmark"
        case .needsAttention: "exclamationmark.icloud"
        }
    }

    /// Whether the state asks the user to open Sync Issues.
    public static func needsAttention(_ status: SyncStatus) -> Bool {
        if case .needsAttention = status { return true }
        return false
    }

    /// Progress lines below the title while card updates are still reconciling.
    public static func reconciliationLines(_ status: SyncStatus) -> [String] {
        guard case let .reconcilingCardUpdates(uploads, incoming, _) = status else { return [] }
        var lines: [String] = []
        if uploads > 0 { lines.append("\(uploads.formatted()) card updates to upload") }
        if incoming > 0 { lines.append("\(incoming.formatted()) card updates to apply") }
        return lines
    }

    /// When iCloud retries a reconciliation it had to postpone.
    public static func retryLine(_ status: SyncStatus) -> String? {
        guard case let .reconcilingCardUpdates(_, _, retryAt?) = status else { return nil }
        return "iCloud retries at \(time(retryAt))"
    }

    public static func attachmentUploads(_ count: Int) -> String {
        count == 1 ? "1 attachment to upload" : "\(count.formatted()) attachments to upload"
    }

    public static func attachmentDownloads(_ count: Int) -> String {
        count == 1 ? "1 attachment to download" : "\(count.formatted()) attachments to download"
    }

    private static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

/// The consent both shells ask for before a device first syncs. Declining
/// leaves sync off.
public enum SyncConsentCopy {
    public static let enableAction = "Enable iCloud Sync…"
    public static let title = "Enable iCloud Sync?"
    public static let confirm = "Create Backup & Enable"
    public static let decline = "Not Now"
    public static let message = "NeoAnki2 will create a verified local backup, then merge this library with your private iCloud library. Imported dictionaries upload automatically; other devices download them when you choose. Existing content is never replaced wholesale."
}

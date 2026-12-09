import NeoAnkiApplication
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct SyncStatusView: View {
    private let status: SyncStatus
    private let media: SyncMediaProgress
    private let openIssues: () -> Void

    public init(status: SyncStatus, media: SyncMediaProgress = .none, openIssues: @escaping () -> Void = {}) {
        self.status = status
        self.media = media
        self.openIssues = openIssues
    }

    /// Whether this view shows more than the one-line status label.
    public static func hasDetail(status: SyncStatus, media: SyncMediaProgress) -> Bool {
        if case .reconcilingCardUpdates = status { return true }
        return !media.isEmpty
    }

    public var body: some View {
        Group {
            if case .needsAttention = status {
                Button(action: openIssues) { label }
                    .buttonStyle(.plain)
                    .neoAnkiTouchTarget()
            } else if case let .reconcilingCardUpdates(uploads, incoming, retryAt) = status {
                VStack(alignment: .leading, spacing: 4) {
                    label
                    if uploads > 0 {
                        Text("\(uploads.formatted()) card updates to upload")
                    }
                    if incoming > 0 {
                        Text("\(incoming.formatted()) card updates to apply")
                    }
                    mediaLines
                    if let retryAt {
                        Text("iCloud retries at \(retryAt.formatted(date: .omitted, time: .shortened))")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if !media.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    label
                    mediaLines
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                label
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var mediaLines: some View {
        if media.pendingUploads > 0 {
            Text(media.pendingUploads == 1 ? "1 attachment to upload"
                 : "\(media.pendingUploads.formatted()) attachments to upload")
                .accessibilityIdentifier("sync-media-uploads")
        }
        if media.pendingDownloads > 0 {
            Text(media.pendingDownloads == 1 ? "1 attachment to download"
                 : "\(media.pendingDownloads.formatted()) attachments to download")
                .accessibilityIdentifier("sync-media-downloads")
        }
    }

    private var label: some View {
        Label(title, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(foregroundStyle)
    }

    private var title: String {
        switch status {
        case .offline: "Offline"
        case .waitingForCloud: "Waiting for iCloud"
        case .syncing: "Syncing"
        case .current: "Current"
        case .reconcilingCardUpdates: "Library and reviews up to date"
        case .accountUnavailable: "iCloud unavailable"
        case let .needsAttention(issueCount): "\(issueCount) sync issue\(issueCount == 1 ? "" : "s")"
        }
    }

    private var symbol: String {
        switch status {
        case .offline: "icloud.slash"
        case .waitingForCloud: "clock"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .current, .reconcilingCardUpdates: "checkmark.icloud"
        case .accountUnavailable: "person.crop.circle.badge.exclamationmark"
        case .needsAttention: "exclamationmark.icloud"
        }
    }

    private var foregroundStyle: Color {
        if case .needsAttention = status { return .orange }
        return .secondary
    }
}

/// Actions shared by the Mac and iOS Sync Issues screens.
public struct SyncIssueActions {
    public var retry: @MainActor (UUID) async -> Void
    public var dismiss: @MainActor (UUID) async -> Void
    public var restore: @MainActor (UUID) async throws -> Void

    public init(
        retry: @escaping @MainActor (UUID) async -> Void,
        dismiss: @escaping @MainActor (UUID) async -> Void,
        restore: @escaping @MainActor (UUID) async throws -> Void
    ) {
        self.retry = retry
        self.dismiss = dismiss
        self.restore = restore
    }
}

public struct SyncIssuesView: View {
    private let issues: [SyncIssue]
    private let actions: SyncIssueActions?
    @State private var busyIssueID: UUID?
    @State private var errorMessage: String?

    public init(issues: [SyncIssue], actions: SyncIssueActions? = nil) {
        self.issues = issues
        self.actions = actions
    }

    public var body: some View {
        Group {
            if issues.isEmpty {
                ContentUnavailableView(
                    "No Sync Issues",
                    systemImage: "checkmark.icloud",
                    description: Text("Problems that need your attention will appear here. Local study and editing keep working.")
                )
            } else {
                List {
                    ForEach(issues.groupedForDisplay(), id: \.group) { section in
                        Section(section.group.title) {
                            ForEach(section.issues) { issue in
                                SyncIssueRow(issue: issue, actions: actions, isBusy: busyIssueID != nil,
                                             perform: perform)
                            }
                        }
                    }
                }
                #if os(iOS)
                .buttonStyle(.borderless)
                #endif
            }
        }
        .navigationTitle("Sync Issues")
        .alert("Could Not Restore Copy", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "Please try again.") }
    }

    private func perform(_ id: UUID, _ action: @escaping @MainActor () async throws -> Void) {
        guard busyIssueID == nil else { return }
        busyIssueID = id
        Task { @MainActor in
            defer { busyIssueID = nil }
            do { try await action() }
            catch let error as UserFacingError { errorMessage = error.message }
            catch { errorMessage = (error as? LocalizedError)?.errorDescription ?? "Please try again." }
        }
    }
}

private struct SyncIssueRow: View {
    let issue: SyncIssue
    let actions: SyncIssueActions?
    let isBusy: Bool
    let perform: (UUID, @escaping @MainActor () async throws -> Void) -> Void
    @State private var showsDetails = false

    var body: some View {
        let presentation = SyncIssuePresentation(issue)
        VStack(alignment: .leading, spacing: 8) {
            Label(presentation.title, systemImage: presentation.symbol)
                .font(.headline)
            Text(presentation.message)
                .fixedSize(horizontal: false, vertical: true)
            Text(presentation.nextStep)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(issue.createdAt, format: .dateTime)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let actions {
                actionButtons(actions)
            }
            DisclosureGroup("Technical Details", isExpanded: $showsDetails) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(presentation.technicalDetail)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Copy Details", systemImage: "doc.on.clipboard") {
                        SyncIssueClipboard.copy(presentation.technicalDetail)
                    }
                    .accessibilityIdentifier("sync-issue-copy-details")
                }
                .padding(.top, 4)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 6)
        .accessibilityIdentifier("sync-issue-\(issue.id.uuidString)")
    }

    @ViewBuilder
    private func actionButtons(_ actions: SyncIssueActions) -> some View {
        let isConflict = SyncIssuePresentation.group(kind: issue.kind, resourceID: issue.resourceID) == .conflicts
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons(actions, isConflict: isConflict) }
            VStack(alignment: .leading, spacing: 8) { buttons(actions, isConflict: isConflict) }
        }
        .disabled(isBusy)
    }

    @ViewBuilder
    private func buttons(_ actions: SyncIssueActions, isConflict: Bool) -> some View {
        let id = issue.id
        if issue.conflictCopy?.isRestorable == true {
            Button("Restore as New Copy", systemImage: "doc.on.doc") {
                perform(id) { try await actions.restore(id) }
            }
            .buttonStyle(.borderedProminent)
            .neoAnkiTouchTarget()
            .accessibilityIdentifier("sync-issue-restore")
        }
        if !isConflict {
            Button("Retry", systemImage: "arrow.clockwise") {
                perform(id) { await actions.retry(id) }
            }
            .buttonStyle(.bordered)
            .neoAnkiTouchTarget()
            .accessibilityIdentifier("sync-issue-retry")
        }
        Button("Dismiss", systemImage: "xmark.circle", role: .destructive) {
            perform(id) { await actions.dismiss(id) }
        }
        .buttonStyle(.bordered)
        .neoAnkiTouchTarget()
        .accessibilityIdentifier("sync-issue-dismiss")
    }
}

/// Copies the device-local sync transfer summary for a support request.
/// Shared by Mac and iOS settings; the report never contains library content.
public struct SyncDetailsCopyButton: View {
    private let report: @MainActor () async -> String?
    @State private var isCopying = false
    @State private var didCopy = false

    public init(report: @escaping @MainActor () async -> String?) {
        self.report = report
    }

    public var body: some View {
        Button(didCopy ? "Copied" : "Copy Sync Details", systemImage: didCopy ? "checkmark" : "doc.on.clipboard") {
            isCopying = true
            Task { @MainActor in
                defer { isCopying = false }
                guard let text = await report() else { return }
                SyncIssueClipboard.copy(text)
                didCopy = true
            }
        }
        .disabled(isCopying)
        .accessibilityIdentifier("sync-copy-details")
    }
}

enum SyncIssueClipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

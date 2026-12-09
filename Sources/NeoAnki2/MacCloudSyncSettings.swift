import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

struct MacCloudSyncSettings: View {
    @Binding var isEnabled: Bool
    let syncModel: MacCloudSyncStatusModel
    let library: any LibraryRepository
    let isAvailable: Bool
    let onChange: @MainActor (Bool) async -> Void
    let synchronize: @MainActor () async -> Void
    @State private var showsConsent = false
    @State private var showsIssues = false
    @State private var missingMediaCheck: MissingMediaCheckModel?

    private var status: SyncStatus { syncModel.status }

    var body: some View {
        Form {
            Section("Private iCloud Library") {
                Toggle("Sync this Mac", isOn: Binding(
                    get: { isEnabled },
                    set: { value in
                        if value { showsConsent = true }
                        else { isEnabled = false; Task { await onChange(false) } }
                    }
                ))
                .disabled(!isAvailable)
                if isAvailable, SyncStatusView.hasDetail(status: status, media: syncModel.mediaProgress) {
                    SyncStatusView(status: status, media: syncModel.mediaProgress)
                } else {
                    LabeledContent("Status", value: isAvailable ? label : "Unavailable in this build")
                }
                if !syncModel.issues.isEmpty {
                    LabeledContent("Sync Issues") {
                        Button("Review \(syncModel.issues.count)…") { showsIssues = true }
                            .accessibilityIdentifier("mac-sync-issues-review")
                    }
                }
                Button("Sync Now") { Task { await synchronize() } }
                    .disabled(!isAvailable || !isEnabled)
            }
            Section("Troubleshooting") {
                LabeledContent("Missing Media") {
                    Button("Check Library…") {
                        missingMediaCheck = MissingMediaCheckModel(
                            library: library,
                            availability: { [syncModel] in await syncModel.mediaAvailability(hashes: $0) },
                            request: { [syncModel] in await syncModel.requestMedia(hashes: $0) }
                        )
                    }
                    .accessibilityIdentifier("mac-missing-media-open")
                }
                if isAvailable, isEnabled {
                    LabeledContent("Sync Details") {
                        SyncDetailsCopyButton { await syncModel.diagnosticsReport() }
                    }
                }
            }
            Text(helperText)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 480)
        .frame(minHeight: 380)
        .confirmationDialog("Enable iCloud Sync?", isPresented: $showsConsent) {
            Button("Create Backup & Enable") { isEnabled = true; Task { await onChange(true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your existing library is never uploaded without this confirmation. Local and iCloud libraries are merged, not replaced. Imported dictionaries upload automatically; other devices download them when you choose.")
        }
        .sheet(isPresented: $showsIssues) {
            MacSyncIssuesSheet(model: syncModel) { showsIssues = false }
        }
        .sheet(item: $missingMediaCheck) { check in
            NavigationStack {
                MissingMediaCheckView(model: check)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { missingMediaCheck = nil }
                        }
                    }
            }
            .frame(minWidth: 480, minHeight: 420)
            .task { await check.check() }
        }
    }

    private var label: String {
        switch status {
        case .offline: "Offline"
        case let .waitingForCloud(date): "iCloud busy · retries at \(date.formatted(date: .omitted, time: .shortened))"
        case .syncing: "Syncing"
        case .current, .reconcilingCardUpdates: "Current"
        case .accountUnavailable: "Account unavailable"
        case let .needsAttention(count): count == 1 ? "1 issue" : "\(count) issues"
        }
    }

    private var helperText: String {
        if !isAvailable {
            return "This app build isn't signed for iCloud. Install a CloudKit-capable release to enable private sync. Your local library remains available."
        }
        return "Each device opts in separately. Library sync creates a verified SQLite backup and merges local and private CloudKit content. Dictionaries upload automatically and download on demand in Vocabulary Packs."
    }
}

/// The shared Sync Issues list with this Mac's sync actions.
struct MacSyncIssuesSheet: View {
    let model: MacCloudSyncStatusModel
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            SyncIssuesView(issues: model.issues, actions: SyncIssueActions(
                retry: { await model.retryIssue(id: $0) },
                dismiss: { await model.dismissIssue(id: $0) },
                restore: { try await model.restoreConflict(id: $0) }
            ))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 420)
    }
}

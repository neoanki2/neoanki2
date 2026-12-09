import NeoAnkiApplication
import NeoAnkiSharedUI
import SwiftUI

struct MacCloudSyncSettings: View {
    @Binding var isEnabled: Bool
    let status: SyncStatus
    let isAvailable: Bool
    let onChange: @MainActor (Bool) async -> Void
    let synchronize: @MainActor () async -> Void
    @State private var showsConsent = false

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
                if isAvailable, case .reconcilingCardUpdates = status {
                    SyncStatusView(status: status)
                } else {
                    LabeledContent("Status", value: isAvailable ? label : "Unavailable in this build")
                }
                Button("Sync Now") { Task { await synchronize() } }
                    .disabled(!isAvailable || !isEnabled)
            }
            Text(helperText)
                .font(.footnote).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding()
        .frame(width: 480, height: 300)
        .confirmationDialog("Enable iCloud Sync?", isPresented: $showsConsent) {
            Button("Create Backup & Enable") { isEnabled = true; Task { await onChange(true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your existing library is never uploaded without this confirmation. Local and iCloud libraries are merged, not replaced. Imported dictionaries upload automatically; other devices download them when you choose.")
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

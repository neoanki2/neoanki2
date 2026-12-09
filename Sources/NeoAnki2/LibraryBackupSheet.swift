import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

/// File-menu identity for one presentation of the shared backup workflow.
struct LibraryBackupRequest: Identifiable, Equatable {
    let id = UUID()
    let action: LibraryBackupAction
}

enum MacLibraryBackup {
    /// Device-local sync state beside the Mac library. Restore retires these so
    /// the next iCloud enable performs a fresh first merge (ADR 0006).
    static let syncStateNames = [
        "Cloud Sync", "Learning Time Sync", "Statistics Sync", "Known Words Sync", "pre-cloud-merge.sqlite",
    ]
}

struct LibraryBackupSheet: View {
    @Bindable var model: LibraryBackupFeatureModel
    let initialAction: LibraryBackupAction?
    let testingDirectory: URL?
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LibraryBackupControls(model: model, testingDirectory: testingDirectory, initialAction: initialAction)
                } header: {
                    Text("Library Backup")
                        .accessibilityIdentifier("libraryBackupSheet")
                }
            }
            .formStyle(.grouped)
            .neoAnkiFormTypography()

            Divider()

            HStack {
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("closeLibraryBackup")
            }
            .padding(DesignSystem.Spacing.md)
        }
        .frame(minWidth: 460, idealWidth: 520, minHeight: 320)
        .interactiveDismissDisabled(model.isBusy)
    }
}

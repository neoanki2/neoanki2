import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    @Bindable var model: ImportModel
    let itemTypes: [ItemType]
    var decks: [DeckSummary] = []
    let scope: StudyScope
    let onCancel: () -> Void
    let onImported: (Int) -> Void
    @State private var choosingMediaDirectory = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("File", value: model.selectedFileName)
                    LabeledContent("Format", value: model.format?.rawValue ?? "")

                    Picker("Deck", selection: $model.destinationDeckID) {
                        Text("Unassigned").tag(UUID?.none)
                        ForEach(decks) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if model.needsItemTypeSelection {
                        Picker("Item Type", selection: $model.selectedItemTypeID) {
                            ForEach(model.availableItemTypes) { itemType in
                                Text(itemType.name).tag(Optional(itemType.id))
                            }
                        }
                        .accessibilityIdentifier("importItemTypePicker")
                    } else {
                        Text("JSON files choose the item type named in the file.")
                            .font(DesignSystem.Typography.uiSecondary)
                            .foregroundStyle(.secondary)
                    }

                    if model.requiresMediaDirectory {
                        LabeledContent(
                            "Media Folder",
                            value: model.selectedMediaDirectoryName.isEmpty
                                ? "Not selected"
                                : model.selectedMediaDirectoryName
                        )
                        Button("Choose Media Folder…") {
                            choosingMediaDirectory = true
                        }
                        .accessibilityIdentifier("chooseImportMediaDirectory")
                        Text("This file uses relative media paths. Choose the containing folder so NeoAnki2 can securely access those files during import.")
                            .font(DesignSystem.Typography.uiSecondary)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Import Items")
                        .accessibilityIdentifier("importSheet")
                }

                Section {
                    Toggle("Skip items that already exist", isOn: $model.skipsExistingItems)
                        .disabled(model.isImporting || model.skippedReport != nil)
                        .accessibilityIdentifier("importSkipExisting")
                    Text(model.skipsExistingItems
                         ? "Rows whose content matches an item of the same type are left out and listed after the import."
                         : "Every row is added as a new item. Importing the same file again creates duplicates.")
                        .font(DesignSystem.Typography.uiSecondary)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Duplicate Imports")
                }

                if let report = model.skippedReport {
                    Section {
                        ImportSkippedRowList(report: report)
                    } header: {
                        Text("Skipped Rows")
                    }
                }

                if let errorMessage = model.errorMessage {
                    Section {
                        ErrorBanner(message: errorMessage)
                            .accessibilityIdentifier("importError")
                        if let failure = model.rowFailure { ImportIssueList(failure: failure) }
                    }
                }
            }
            .formStyle(.grouped)
            .neoAnkiFormTypography()

            Divider()

            HStack(spacing: DesignSystem.Spacing.sm) {
                if model.isImporting {
                    ProgressView()
                        .controlSize(.small)
                    Text("Importing \(model.selectedFileName)…")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("importProgress")
                }

                Spacer()

                if model.skippedReport == nil {
                    Button("Cancel", role: .cancel) {
                        model.cancel()
                        onCancel()
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isImporting)
                    .accessibilityIdentifier("cancelImport")
                }

                if let report = model.skippedReport {
                    Button("Done") { onImported(report.importedCount) }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("finishImport")
                } else {
                    Button("Import") {
                        Task {
                            // Skipped rows keep the sheet open so they can be reviewed.
                            if await model.importSelected(scope: scope),
                               model.skippedReport == nil,
                               let importedCount = model.importedCount {
                                onImported(importedCount)
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canImport)
                    .accessibilityIdentifier("confirmImport")
                }
            }
            .padding(DesignSystem.Spacing.md)
        }
        .frame(minWidth: 460, idealWidth: 500, minHeight: 360)
        .interactiveDismissDisabled(model.isImporting)
        .fileImporter(
            isPresented: $choosingMediaDirectory,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let directory = urls.first {
                _ = model.selectMediaDirectory(directory)
            }
        }
        .task(id: model.destinationDeckID) { await model.configureTypes() }
    }
}

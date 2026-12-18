import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// The review shows the exact authorization used by Save. The shell can dismiss
/// this view without writing, or replace it with a fresh review after a conflict.
public struct ItemTypeStudioReviewView: View {
    private let preparation: ItemTypeStudioSavePreparation
    private let isSaving: Bool
    private let onBack: () -> Void
    private let onSave: () -> Void
    private let onIndependentCopy: (() -> Void)?

    public init(
        preparation: ItemTypeStudioSavePreparation,
        isSaving: Bool = false,
        onBack: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onIndependentCopy: (() -> Void)? = nil
    ) {
        self.preparation = preparation
        self.isSaving = isSaving
        self.onBack = onBack
        self.onSave = onSave
        self.onIndependentCopy = onIndependentCopy
    }

    private var impact: ItemTypeStudioSaveImpact { preparation.impact }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Review Changes").font(.title2.weight(.semibold))
                        Text(preparation.candidate.name).foregroundStyle(.secondary)
                    }
                    if let preview = impact.cardCreationPreview {
                        cardImpact(preview)
                    } else if preparation.createsItemType {
                        Text("The new item type will be available for adding items once saved.")
                    }
                    affectedContent
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack { backButton; Spacer(); saveControls }
                VStack(alignment: .leading, spacing: 10) { saveControls; backButton }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .disabled(isSaving)
        }
        .interactiveDismissDisabled(isSaving)
        #if os(macOS)
        .frame(minWidth: 430, idealWidth: 520, minHeight: 360, idealHeight: 470)
        #endif
    }

    private var backButton: some View {
        Button("Back to Editing", action: onBack)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("cancelItemTypeStudioSaveImpact")
    }

    private var saveControls: some View {
        HStack {
            if isSaving { ProgressView().controlSize(.small).accessibilityLabel("Saving") }
            Button(
                impact.isDestructive ? "Save and Apply Changes" : "Save Changes",
                role: impact.isDestructive ? .destructive : nil,
                action: onSave
            )
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("confirmItemTypeStudioSaveImpact")
        }
    }

    private func cardImpact(_ preview: CardCreationPreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                metric("Kept", preview.kept)
                metric("Added", preview.added)
                metric("Retired", preview.retired, warns: preview.retired > 0)
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            if preview.kept > 0, preview.added == 0, preview.retired == 0 {
                Text("All existing cards keep their schedules and review history.")
            }
            if preview.retired > 0 {
                Text("Retired cards lose their schedules. Recorded reviews are kept.")
                    .foregroundStyle(.secondary)
            }
            if preview.addedSuspended > 0 {
                Text("\(preview.addedSuspended) new cards start suspended.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(CardCreationExplanation.entries(for: preview).enumerated()), id: \.offset) { _, entry in
                Label(entry.text, systemImage: entry.kind == .retired ? "minus.circle" : "plus.circle")
                    .font(.callout)
            }
        }
        .accessibilityIdentifier("itemTypeStudioReviewCardImpact")
    }

    private func metric(_ label: String, _ amount: Int, warns: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(amount, format: .number)
                .font(.title2.monospacedDigit())
                .foregroundStyle(warns ? Color.red : Color.primary)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var affectedContent: some View {
        let schema = impact.schemaChange
        if !impact.removedFields.isEmpty {
            impactLine("Fields removed", values: impact.removedFields.map(\.name))
        }
        if !impact.removedSharedRows.isEmpty {
            impactLine("Shared rows removed", values: impact.removedSharedRows)
        }
        if !schema.typeChangedPopulatedFields.isEmpty {
            impactLine("Populated fields changing type", values: schema.typeChangedPopulatedFields)
        }
        if !schema.listsLosingItemValues.isEmpty {
            impactLine("Repeatable fields losing stored values", values: schema.listsLosingItemValues)
        }
        if schema.affectedItemCount > 0 {
            Text("Stored values are affected in \(schema.affectedItemCount) items.")
        }
        if !impact.removedCardSetups.isEmpty {
            impactLine("Card setups removed", values: impact.removedCardSetups.map(\.name))
        }
        if impact.persistentSpokenResponseCount > 0 {
            Label(
                "\(impact.persistentSpokenResponseCount) saved recordings will be permanently deleted.",
                systemImage: "exclamationmark.triangle"
            )
        }
        if !impact.linkedDeckPaths.isEmpty {
            impactLine("Decks using this type", values: impact.linkedDeckPaths)
            if let onIndependentCopy, impact.linkedDeckPaths.count > 1 {
                Button("Make an Independent Copy", action: onIndependentCopy)
                    .disabled(isSaving)
            }
        }
    }

    private func impactLine(_ title: String, values: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(values.joined(separator: ", ")).foregroundStyle(.secondary)
        }
    }
}

public struct ItemTypeStudioSamplePicker: View {
    @Bindable private var model: ItemTypesFeatureModel

    public init(model: ItemTypesFeatureModel) { self.model = model }

    public var body: some View {
        if model.studioSampleItems.count > 1 {
            Picker("Sample Item", selection: $model.selectedStudioSampleID) {
                Text("Most Recent").tag(UUID?.none)
                ForEach(model.studioSampleItems) { item in
                    let title = item.fields.lazy.map { ItemDisplay.plainText(from: $0.value) }.first { !$0.isEmpty }
                    Text(title.map { String($0.prefix(65)) } ?? "Untitled Item").tag(Optional(item.id))
                }
            }
            .accessibilityIdentifier("itemTypeStudioSampleItem")
        }
    }
}

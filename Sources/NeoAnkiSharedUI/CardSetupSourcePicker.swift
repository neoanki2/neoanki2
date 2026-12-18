import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

struct CardSetupSourceRequest: Identifiable {
    let id = UUID()
    let componentID: UUID?
    let hole: CardWireframeHole
    var insertAfter: UUID? = nil
}

struct CardSetupSourcePicker: View {
    @Environment(\.dismiss) private var dismiss
    let fields: [ItemTypeFieldDraft]
    let allowsFixedText: Bool
    var listNamesByFieldID: [UUID: String] = [:]
    var offersRowsFromLists = false
    var onShowGeneration: (() -> Void)? = nil
    let componentID: UUID?
    let hole: CardWireframeHole
    let onSelect: (CardSetupComponentSourceDraft) -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let itemFields = filteredFields.filter { listNamesByFieldID[$0.id] == nil }
                if !itemFields.isEmpty {
                    Section("Item fields") { sourceRows(itemFields) }
                }
                ForEach(columnGroups, id: \.self) { name in
                    Section(name) {
                        sourceRows(filteredFields.filter { listNamesByFieldID[$0.id] == name })
                    }
                }
                if allowsFixedText {
                    Section("Other") {
                        Button("Fixed text", systemImage: "text.quote") {
                            onSelect(.fixedText(""))
                            dismiss()
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.sourcePickerFixedText(
                            componentID: componentID,
                            hole: hole
                        ))
                    }
                }
                if offersRowsFromLists, let onShowGeneration {
                    Section {
                        Button("Use rows from a list…", systemImage: "list.bullet.rectangle") {
                            dismiss()
                            onShowGeneration()
                        }
                    } footer: {
                        Text("Choose the list in Generation before adding a column to the card.")
                    }
                }
            }
            .searchable(text: $query, prompt: "Search fields")
            .navigationTitle("Choose content")
            .toolbar {
                Button("Cancel") { dismiss() }
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.sourcePickerCancel(
                        componentID: componentID,
                        hole: hole
                    ))
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.sourcePicker(
            componentID: componentID,
            hole: hole
        ))
#if os(macOS)
        .frame(
            minWidth: CardSetupEditorLayoutMetrics.macSourcePickerMinimumDimension,
            minHeight: CardSetupEditorLayoutMetrics.macSourcePickerMinimumDimension
        )
#endif
        .presentationDetents([.medium, .large])
    }

    private var columnGroups: [String] {
        Array(Set(filteredFields.compactMap { listNamesByFieldID[$0.id] })).sorted()
    }

    private func sourceRows(_ fields: [ItemTypeFieldDraft]) -> some View {
        ForEach(fields) { field in
            Button {
                onSelect(.field(field.id))
                dismiss()
            } label: {
                LabeledContent(field.name, value: field.type.displayName)
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.sourcePickerField(
                componentID: componentID, hole: hole, fieldID: field.id
            ))
        }
    }

    private var filteredFields: [ItemTypeFieldDraft] {
        guard !query.isEmpty else { return fields }
        return fields.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

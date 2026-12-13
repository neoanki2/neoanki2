import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

struct CardSetupSourceRequest: Identifiable {
    let id = UUID()
    let componentID: UUID?
    let hole: CardWireframeHole
}

struct CardSetupSourcePicker: View {
    @Environment(\.dismiss) private var dismiss
    let fields: [ItemTypeFieldDraft]
    let allowsFixedText: Bool
    let componentID: UUID?
    let hole: CardWireframeHole
    let onSelect: (CardSetupComponentSourceDraft) -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Fields") {
                    ForEach(filteredFields) { field in
                        Button {
                            onSelect(.field(field.id))
                            dismiss()
                        } label: {
                            LabeledContent(field.name, value: field.type.displayName)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.sourcePickerField(
                            componentID: componentID,
                            hole: hole,
                            fieldID: field.id
                        ))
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

    private var filteredFields: [ItemTypeFieldDraft] {
        guard !query.isEmpty else { return fields }
        return fields.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}

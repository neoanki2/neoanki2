import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Shared Card setups section. Platform shells place it beside their shared
/// Fields editor in a `List` or `Form`; mutations stay on the same atomic draft.
public struct CardSetupCollectionView: View {
    @Binding private var draft: ItemTypeStudioDraft
    @Binding private var selection: UUID?

    public init(
        draft: Binding<ItemTypeStudioDraft>,
        selection: Binding<UUID?>
    ) {
        _draft = draft
        _selection = selection
    }

    public var body: some View {
        Section("Card setups") {
            ForEach(draft.cardSetups) { setup in
                HStack(spacing: 8) {
#if os(macOS)
                    setupSummary(setup)
#else
                    Button {
                        selection = setup.id
                    } label: {
                        setupSummary(setup)
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .accessibilityLabel(setupAccessibilityLabel(setup))
                    .accessibilityAddTraits(selection == setup.id ? .isSelected : [])
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetup(setup.id))
                    .contextMenu {
                        Button("Remove Card Setup", role: .destructive) {
                            remove(setup.id)
                        }
                        .disabled(!CardSetupCollectionPolicy.canRemove(from: draft))
                    }
#endif

                    Button("Remove Card Setup", systemImage: "trash", role: .destructive) {
                        remove(setup.id)
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel(CardSetupCollectionPolicy.removeLabel(for: setup))
                    .disabled(!CardSetupCollectionPolicy.canRemove(from: draft))
                    .frame(minWidth: 44, minHeight: 44)
                }
                .tag(setup.id)
#if os(macOS)
                .contextMenu {
                    Button("Remove Card Setup", role: .destructive) {
                        remove(setup.id)
                    }
                    .disabled(!CardSetupCollectionPolicy.canRemove(from: draft))
                }
#endif
            }

            HStack(spacing: 8) {
                Button("Add", systemImage: "plus") { add(.basic) }
                    .disabled(!CardSetupStarter.basic.isApplicable(to: draft.fields))
                    .accessibilityLabel("Add Card Setup")
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addBasicCardSetup)
                    .frame(minHeight: 44)

                Menu("More", systemImage: "chevron.down") {
                    ForEach(applicableAlternativeStarters, id: \.rawValue) { starter in
                        Button(starter.editorDisplayName) { add(starter) }
                    }
                }
                .accessibilityLabel("More Card setup recipes")
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addCardSetupMenu)
                .frame(minWidth: 44, minHeight: 44)
            }

            if CardSetupCollectionPolicy.showsUndoRemoval(in: draft) {
                Button("Undo Remove", systemImage: "arrow.uturn.backward") {
                    _ = draft.undoLastCardSetupRemoval()
                }
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.undoCardSetupRemoval)
                .frame(minHeight: 44)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupList)
        .onChange(of: draft.cardSetups.map(\.id)) { _, ids in
            if let selected = selection, !ids.contains(selected) { selection = nil }
        }
    }

    private var applicableAlternativeStarters: [CardSetupStarter] {
        CardSetupCollectionPolicy.alternativeStarters(for: draft.fields)
    }

    private func setupSummary(_ setup: CardSetupDraft) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(setup.name.isEmpty ? "Untitled Card setup" : setup.name)
#if os(macOS)
                    .accessibilityLabel(setupAccessibilityLabel(setup))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(selection == setup.id ? .isSelected : [])
                    .accessibilityAction { selection = setup.id }
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetup(setup.id))
#endif
                Spacer()
                if selection == setup.id {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
            }
            .font(.body.weight(.medium))
            Text("\(setup.layout.displayName) · \(setup.interaction.displayName)")
                .font(.caption)
                .foregroundStyle(.secondary)
#if os(macOS)
                .accessibilityHidden(true)
#endif
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func setupAccessibilityLabel(_ setup: CardSetupDraft) -> String {
        "\(setup.name.isEmpty ? "Untitled Card setup" : setup.name), "
            + "\(setup.layout.displayName) layout, "
            + setup.interaction.displayName
    }

    private func add(_ starter: CardSetupStarter) {
        guard let id = CardSetupCollectionPolicy.add(starter, to: &draft) else { return }
        selection = id
    }

    private func remove(_ id: UUID) {
        CardSetupCollectionPolicy.remove(id, from: &draft, selection: &selection)
    }
}

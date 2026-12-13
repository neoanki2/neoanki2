import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// A deterministic authoring projection. It feeds the production wireframe and
/// identifies mappings that must remain lossless under Additional content.
public struct CardSetupEditorProjection: Equatable, Sendable {
    public let descriptor: CardWireframeDescriptor
    public let resolvedComponents: [ResolvedTemplateComponent]
    public let canonicalComponentIDs: Set<UUID>
    public let additionalComponentIDs: Set<UUID>
    private let fieldTypesByComponentID: [UUID: FieldType]

    public init(setup: CardSetupDraft, fields: [ItemTypeFieldDraft]) {
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        self.descriptor = descriptor
        let fieldsByID = Dictionary(fields.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        resolvedComponents = setup.components.map { component in
            ResolvedTemplateComponent(
                id: component.id,
                region: component.region,
                purpose: component.purpose,
                value: .text(Self.previewLabel(for: component.source, fieldsByID: fieldsByID)),
                presentation: Presentation(
                    reveal: component.reveal,
                    media: component.mediaBehavior
                )
            )
        }
        fieldTypesByComponentID = Dictionary(
            uniqueKeysWithValues: setup.components.compactMap { component in
                guard case let .field(fieldID?) = component.source,
                      let fieldType = fieldsByID[fieldID]?.type
                else { return nil }
                return (component.id, fieldType)
            }
        )
        canonicalComponentIDs = Set(setup.components.compactMap { component in
            CardSetupEditorReducer.isCanonical(component, descriptor: descriptor) ? component.id : nil
        })
        additionalComponentIDs = Set(setup.components.map(\.id)).subtracting(canonicalComponentIDs)
    }

    public func isAdditional(_ componentID: UUID) -> Bool {
        additionalComponentIDs.contains(componentID)
    }

    public func previewRendering(
        for component: ResolvedTemplateComponent,
        isAnswerRevealed: Bool
    ) -> CardSetupEditorPreviewRendering {
        CardSetupEditorPreviewPolicy.rendering(
            purpose: component.purpose,
            revealMode: component.presentation.reveal,
            fieldType: fieldTypesByComponentID[component.id],
            isAnswerRevealed: isAnswerRevealed
        )
    }

    private static func previewLabel(
        for source: CardSetupComponentSourceDraft,
        fieldsByID: [UUID: ItemTypeFieldDraft]
    ) -> String {
        switch source {
        case let .field(id):
            return id.flatMap { fieldsByID[$0]?.name } ?? "Choose content"
        case let .fixedText(text):
            return text.isEmpty ? "Fixed text" : text
        }
    }
}

/// The visible authoring state for one component. It mirrors production
/// reveal semantics without resolving real item data or media assets.
public enum CardSetupEditorPreviewRendering: Equatable, Sendable {
    case content
    case blurred
    case concealed
}

public enum CardSetupEditorPreviewPolicy {
    public static func rendering(
        purpose: ComponentPurpose,
        revealMode: RevealMode,
        fieldType: FieldType?,
        isAnswerRevealed: Bool
    ) -> CardSetupEditorPreviewRendering {
        if !isAnswerRevealed, purpose == .expectedAnswer { return .concealed }
        if isAnswerRevealed || revealMode == .always { return .content }

        // Production preserves the sentence around cloze blanks rather than
        // concealing the whole value.
        if fieldType == .cloze || fieldType == .imageOcclusion { return .content }

        switch revealMode {
        case .always:
            return .content
        case .hiddenUntilAnswer:
            return .concealed
        case .blurred:
            return fieldType == .image || fieldType == .gif ? .blurred : .concealed
        }
    }
}

/// The reveal values the UI may offer for a component. Unsupported persisted
/// values are intentionally not rewritten; the editor instead exposes an
/// explicit repair action.
public enum CardSetupRevealControlPolicy {
    public static func allowedModes(
        purpose: ComponentPurpose,
        fieldType: FieldType?
    ) -> [RevealMode] {
        if purpose == .expectedAnswer {
            return [.hiddenUntilAnswer]
        }
        var modes: [RevealMode] = [.always, .hiddenUntilAnswer]
        if fieldType == .image || fieldType == .gif {
            modes.append(.blurred)
        }
        return modes
    }

    public static func isValid(
        _ mode: RevealMode,
        purpose: ComponentPurpose,
        fieldType: FieldType?
    ) -> Bool {
        allowedModes(purpose: purpose, fieldType: fieldType).contains(mode)
    }

    public static func repairMode(
        purpose: ComponentPurpose,
        fieldType: FieldType?
    ) -> RevealMode {
        purpose == .expectedAnswer ? .hiddenUntilAnswer : .always
    }
}

public enum CardSetupEditorLayoutMetrics {
    public static let minimumTouchTarget: CGFloat = 44
    public static let maximumAvailabilityIndentation: CGFloat = 16
    public static let macSourcePickerMinimumDimension: CGFloat = 420
    public static let workspaceInspectorThreshold: CGFloat = 960

    /// The cumulative leading indentation at a recursive Availability depth.
    public static func availabilityIndentation(depth: Int) -> CGFloat {
        min(CGFloat(max(depth, 0)) * 8, maximumAvailabilityIndentation)
    }

    /// The padding contributed by one recursive level. Summing these increments
    /// can never exceed `maximumAvailabilityIndentation`.
    public static func availabilityIndentationIncrement(parentDepth: Int) -> CGFloat {
        availabilityIndentation(depth: parentDepth + 1)
            - availabilityIndentation(depth: parentDepth)
    }

    public static func usesVerticalAvailabilityControls(
        isAccessibilitySize: Bool,
        availableWidth: CGFloat?
    ) -> Bool {
        isAccessibilitySize || (availableWidth.map { $0 < 420 } ?? false)
    }
}

public enum CardSetupEditorAdvancedPolicy {
    /// Advanced customization stays reachable for every recipe, but no starter
    /// requires opening it to produce a valid Card setup.
    public static let startsExpanded = false

    public static func accessibilityValue(isExpanded: Bool) -> String {
        isExpanded ? "Expanded" : "Collapsed"
    }

    /// The Learning route offers its recommendation only when one exists.
    public static func showsRecommendedRoute(for setup: CardSetupDraft) -> Bool {
        setup.recommendation != nil
    }
}

/// Answer method (Response) choices for a Card setup's prompt format.
public enum CardSetupAnswerMethodPolicy {
    public static func responseModes(for interaction: Interaction) -> [ResponseMode] {
        interaction.promptFormat == .standard ? ResponseMode.allCases : [.onYourOwn, .type]
    }

    public static func title(for mode: ResponseMode) -> String { mode.editorDisplayName }

    /// The interaction a Response choice selects for a standard prompt.
    public static func standardInteraction(for mode: ResponseMode) -> Interaction {
        mode.standardInteraction
    }

    /// Audio Submission keeps no expected answer, so choosing it asks first
    /// whenever the setup still has one to remove.
    public static func requiresAudioAnswerRemovalConfirmation(
        choosing interaction: Interaction,
        current setup: CardSetupDraft
    ) -> Bool {
        interaction == .audioSubmission && setup.requiresAudioAnswerRemovalConfirmation
    }
}

public enum CardSetupEditorFocusPolicy {
    public struct DisclosureState: Equatable, Sendable {
        public let showsAdvanced: Bool
        public let showsAdditionalContent: Bool

        public init(showsAdvanced: Bool, showsAdditionalContent: Bool) {
            self.showsAdvanced = showsAdvanced
            self.showsAdditionalContent = showsAdditionalContent
        }
    }

    public static func target(
        for requestedTarget: ItemTypeStudioValidationTarget?,
        cardSetupID: UUID
    ) -> ItemTypeStudioValidationTarget? {
        guard let requestedTarget else { return nil }
        switch requestedTarget {
        case .itemTypeName, .field:
            return nil
        case let .cardSetup(id),
             let .availability(cardSetupID: id),
             let .answerMethod(cardSetupID: id),
             let .layout(cardSetupID: id),
             let .recipe(cardSetupID: id, purpose: _):
            return id == cardSetupID ? requestedTarget : nil
        case let .component(cardSetupID: id, componentID: _):
            return id == cardSetupID ? requestedTarget : nil
        }
    }

    public static func disclosures(
        for requestedTarget: ItemTypeStudioValidationTarget?,
        cardSetupID: UUID,
        additionalComponentIDs: Set<UUID>
    ) -> DisclosureState {
        guard let target = target(for: requestedTarget, cardSetupID: cardSetupID) else {
            return DisclosureState(showsAdvanced: false, showsAdditionalContent: false)
        }
        switch target {
        case .availability:
            return DisclosureState(showsAdvanced: true, showsAdditionalContent: false)
        case let .component(_, componentID):
            return DisclosureState(
                showsAdvanced: false,
                showsAdditionalContent: additionalComponentIDs.contains(componentID)
            )
        case .cardSetup, .answerMethod, .layout, .recipe, .itemTypeName, .field:
            return DisclosureState(showsAdvanced: false, showsAdditionalContent: false)
        }
    }
}

/// Card setup list decisions shared by the platform shells.
public enum CardSetupCollectionPolicy {
    /// The final Card setup is protected; an item type always keeps one.
    public static func canRemove(from draft: ItemTypeStudioDraft) -> Bool {
        draft.cardSetups.count > 1
    }

    public static func removeLabel(for setup: CardSetupDraft) -> String {
        "Remove \(setup.name) Card setup"
    }

    /// Recipes listed in the More menu beside the direct Basic action.
    public static func alternativeStarters(for fields: [ItemTypeFieldDraft]) -> [CardSetupStarter] {
        CardSetupStarter.allCases.filter { $0 != .basic && $0.isApplicable(to: fields) }
    }

    public static func starterTitle(_ starter: CardSetupStarter) -> String {
        starter.editorDisplayName
    }

    /// Appends a setup made from the starter and returns it for selection.
    @discardableResult
    public static func add(
        _ starter: CardSetupStarter,
        to draft: inout ItemTypeStudioDraft
    ) -> UUID? {
        guard let setup = try? starter.makeCardSetup(fields: draft.fields) else { return nil }
        draft.cardSetups.append(setup)
        return setup.id
    }

    /// Removes a setup reversibly and clears its selection.
    @discardableResult
    public static func remove(
        _ id: UUID,
        from draft: inout ItemTypeStudioDraft,
        selection: inout UUID?
    ) -> Bool {
        guard draft.removeCardSetup(id: id) else { return false }
        if selection == id { selection = nil }
        return true
    }

    public static func showsUndoRemoval(in draft: ItemTypeStudioDraft) -> Bool {
        !draft.pendingRemovedCardSetupIDs.isEmpty
    }
}

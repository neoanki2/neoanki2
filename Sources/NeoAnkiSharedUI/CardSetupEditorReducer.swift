import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

public enum CardSetupEditorMoveDirection: Int, Equatable, Sendable {
    case earlier = -1
    case later = 1
}

/// Which of a component's move buttons the editor enables.
public struct CardSetupEditorMoveAvailability: Equatable, Sendable {
    public let canMoveEarlier: Bool
    public let canMoveLater: Bool

    public init(canMoveEarlier: Bool, canMoveLater: Bool) {
        self.canMoveEarlier = canMoveEarlier
        self.canMoveLater = canMoveLater
    }

    public static let unavailable = Self(canMoveEarlier: false, canMoveLater: false)
}

/// Headless-testable actions used by the shared macOS and iOS editor wiring.
public enum CardSetupEditorAction: Equatable, Sendable {
    case chooseLayout(CardLayoutID)
    case setFitStudyArea(Bool)
    case addComponent(source: CardSetupComponentSourceDraft, hole: CardWireframeHole)
    case changeSource(componentID: UUID, source: CardSetupComponentSourceDraft)
    case editFixedText(componentID: UUID, value: String)
    case duplicateComponent(UUID)
    case removeComponent(UUID)
    case moveComponent(UUID, CardSetupEditorMoveDirection)
    case moveAdditionalComponent(UUID, CardSetupEditorMoveDirection)
    case moveCanvasComponent(UUID, relativeTo: UUID, before: Bool)
    case moveCanvasRegion(UUID, ComponentRegion)
    case restoreCanvasPosition([UUID], componentID: UUID, region: ComponentRegion)
    case setReveal(componentID: UUID, RevealMode)
    case canonicalize(componentID: UUID, hole: CardWireframeHole)
    case setAvailability(CardSetupAvailabilityDraft?)
    case setInteraction(Interaction, confirmAudioAnswerRemoval: Bool)
    case useRecommendation
    case repairMediaBehavior(UUID)
}

public enum CardSetupEditorReducer {
    /// Returns false when the target no longer exists, a move is unavailable,
    /// or Audio Submission still needs destructive confirmation.
    @discardableResult
    public static func apply(
        _ action: CardSetupEditorAction,
        to draft: inout ItemTypeStudioDraft,
        cardSetupID: UUID
    ) -> Bool {
        guard let setupIndex = draft.cardSetups.firstIndex(where: { $0.id == cardSetupID }) else {
            return false
        }
        var setup = draft.cardSetups[setupIndex]
        let fields = draft.sourceFields(for: setup)
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)

        switch action {
        case let .chooseLayout(layout):
            setup.chooseLayout(layout)

        case let .setFitStudyArea(enabled):
            setup.fitStudyArea = enabled

        case let .addComponent(source, hole):
            let insertion = descriptor.canonicalInsertion(for: hole)
            setup.components.append(CardSetupComponentDraft(
                source: source,
                region: insertion.region,
                purpose: insertion.purpose,
                reveal: insertion.purpose == .expectedAnswer ? .hiddenUntilAnswer : .always
            ))
            setup.refreshRecommendation(fields: fields)

        case let .changeSource(componentID, source):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
                return false
            }
            setup.components[index].setSource(source)
            normalizeMediaBehavior(of: &setup.components[index], fields: fields)
            setup.refreshRecommendation(fields: fields)

        case let .editFixedText(componentID, value):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }),
                  case .fixedText = setup.components[index].source
            else { return false }
            setup.components[index].setFixedText(value)

        case let .duplicateComponent(componentID):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
                return false
            }
            let component = setup.components[index]
            setup.components.insert(
                CardSetupComponentDraft(
                    source: component.source,
                    region: component.region,
                    purpose: component.purpose,
                    reveal: component.reveal,
                    mediaBehavior: component.mediaBehavior,
                    showsLabel: component.showsLabel
                ),
                at: index + 1
            )
            setup.refreshRecommendation(fields: fields)

        case let .removeComponent(componentID):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
                return false
            }
            setup.components.remove(at: index)
            setup.refreshRecommendation(fields: fields)

        case let .moveComponent(componentID, direction):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }),
                  let destination = moveDestination(
                    of: index,
                    direction,
                    among: placementSiblingIndices(for: index, setup: setup)
                  )
            else { return false }
            setup.components.swapAt(index, destination)

        case let .moveAdditionalComponent(componentID, direction):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }),
                  let destination = moveDestination(
                    of: index,
                    direction,
                    among: additionalComponentIndices(setup: setup, descriptor: descriptor)
                  )
            else { return false }
            setup.components.swapAt(index, destination)

        case let .moveCanvasComponent(id, targetID, before):
            guard id != targetID,
                  let index = setup.components.firstIndex(where: { $0.id == id }),
                  let target = setup.components.first(where: { $0.id == targetID }),
                  canReorderOnCanvas(setup.components[index], relativeTo: target, layout: setup.layout)
            else { return false }
            let moved = setup.components.remove(at: index)
            guard let destination = setup.components.firstIndex(where: { $0.id == targetID })
            else { return false }
            setup.components.insert(moved, at: destination + (before ? 0 : 1))
            guard index != destination + (before ? 0 : 1) else { return false }

        case let .moveCanvasRegion(id, region):
            guard let index = setup.components.firstIndex(where: { $0.id == id }),
                  setup.components[index].region != region else { return false }
            if region == .media {
                guard let kind = mediaKind(for: setup.components[index].source, fields: fields),
                      kind != .audio else { return false }
            }
            setup.components[index].region = region

        case let .restoreCanvasPosition(ids, id, region):
            let existing = Dictionary(uniqueKeysWithValues: setup.components.map { ($0.id, $0) })
            guard Set(ids) == Set(existing.keys), let index = ids.firstIndex(of: id) else { return false }
            setup.components = ids.compactMap { existing[$0] }
            setup.components[index].region = region

        case let .setReveal(componentID, mode):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
                return false
            }
            let component = setup.components[index]
            guard CardSetupRevealControlPolicy.isValid(
                mode,
                purpose: component.purpose,
                fieldType: fieldType(for: component.source, fields: fields)
            ) else { return false }
            setup.components[index].reveal = mode

        case let .canonicalize(componentID, hole):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
                return false
            }
            let insertion = descriptor.canonicalInsertion(for: hole)
            setup.components[index].region = insertion.region
            setup.components[index].purpose = insertion.purpose
            if insertion.purpose == .expectedAnswer {
                setup.components[index].reveal = .hiddenUntilAnswer
            }
            setup.refreshRecommendation(fields: fields)

        case let .setAvailability(availability):
            setup.availability = availability

        case let .setInteraction(interaction, confirmAudioAnswerRemoval):
            guard setup.setInteraction(
                interaction,
                confirmAudioAnswerRemoval: confirmAudioAnswerRemoval
            ) else { return false }
            setup.refreshRecommendation(fields: fields)

        case .useRecommendation:
            setup.useRecommendation()

        case let .repairMediaBehavior(componentID):
            guard let index = setup.components.firstIndex(where: { $0.id == componentID }),
                  !setup.components[index].mediaBehavior.isSupported(
                    for: mediaKind(for: setup.components[index].source, fields: fields)
                  )
            else { return false }
            setup.components[index].mediaBehavior = .default
        }

        draft.cardSetups[setupIndex] = setup
        return true
    }

    /// A Focus card follows authored order. Spatial presets group by region.
    /// Study renders prompt, graded answer, and explanation separately, so a
    /// visual reorder never changes what gets revealed or graded.
    static func canReorderOnCanvas(
        _ component: CardSetupComponentDraft, relativeTo other: CardSetupComponentDraft, layout: CardLayoutID
    ) -> Bool {
        guard canvasLane(component) == canvasLane(other) else { return false }
        return layout == .focus || component.region == other.region
    }

    private static func canvasLane(_ component: CardSetupComponentDraft) -> Int {
        if component.purpose == .expectedAnswer { return 1 }
        if component.purpose == .supporting && component.reveal == .hiddenUntilAnswer { return 2 }
        return 0
    }

    private static func normalizeMediaBehavior(
        of component: inout CardSetupComponentDraft,
        fields: [ItemTypeFieldDraft]
    ) {
        guard !component.mediaBehavior.isSupported(for: mediaKind(for: component.source, fields: fields)) else {
            return
        }
        component.mediaBehavior = .default
    }

    /// Enables a move button exactly when the move action its row sends
    /// would succeed. A canonical component — one shown in a named hole —
    /// sends `.moveComponent`, which reorders it among the components sharing
    /// its region and purpose; for canonical content those are precisely the
    /// canonical siblings of its hole. Additional content sends
    /// `.moveAdditionalComponent`, which reorders it among all Additional
    /// content in setup order.
    ///
    /// `.moveComponent` also accepts Additional content (moving it among its
    /// own region-and-purpose siblings), but the editor never offers that
    /// move, so Additional content reports `.moveAdditionalComponent`'s rule.
    public static func moveAvailability(
        componentID: UUID,
        in setup: CardSetupDraft
    ) -> CardSetupEditorMoveAvailability {
        guard let index = setup.components.firstIndex(where: { $0.id == componentID }) else {
            return .unavailable
        }
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        let siblings = isCanonical(setup.components[index], descriptor: descriptor)
            ? placementSiblingIndices(for: index, setup: setup)
            : additionalComponentIndices(setup: setup, descriptor: descriptor)
        return CardSetupEditorMoveAvailability(
            canMoveEarlier: moveDestination(of: index, .earlier, among: siblings) != nil,
            canMoveLater: moveDestination(of: index, .later, among: siblings) != nil
        )
    }

    /// Canonical content sits exactly where an explicit insertion into its
    /// hole would put it; anything else is lossless Additional content.
    static func isCanonical(
        _ component: CardSetupComponentDraft,
        descriptor: CardWireframeDescriptor
    ) -> Bool {
        let insertion = descriptor.canonicalInsertion(for: descriptor.hole(for: component.region))
        return insertion.region == component.region && insertion.purpose == component.purpose
    }

    static func mediaKind(
        for source: CardSetupComponentSourceDraft,
        fields: [ItemTypeFieldDraft]
    ) -> MediaKind? {
        fieldType(for: source, fields: fields)?.mediaKind
    }

    static func fieldType(
        for source: CardSetupComponentSourceDraft,
        fields: [ItemTypeFieldDraft]
    ) -> FieldType? {
        guard let fieldID = source.fieldID else { return nil }
        return fields.first(where: { $0.id == fieldID })?.type
    }

    private static func moveDestination(
        of index: Int,
        _ direction: CardSetupEditorMoveDirection,
        among siblings: [Int]
    ) -> Int? {
        guard let localIndex = siblings.firstIndex(of: index) else { return nil }
        let destination = localIndex + direction.rawValue
        return siblings.indices.contains(destination) ? siblings[destination] : nil
    }

    private static func placementSiblingIndices(
        for index: Int,
        setup: CardSetupDraft
    ) -> [Int] {
        guard setup.components.indices.contains(index) else { return [] }
        let component = setup.components[index]
        return setup.components.indices.filter { candidateIndex in
            let candidate = setup.components[candidateIndex]
            return candidate.region == component.region && candidate.purpose == component.purpose
        }
    }

    private static func additionalComponentIndices(
        setup: CardSetupDraft,
        descriptor: CardWireframeDescriptor
    ) -> [Int] {
        setup.components.indices.filter { index in
            !isCanonical(setup.components[index], descriptor: descriptor)
        }
    }
}

/// ID-scoped bindings used by lazy SwiftUI controls. SwiftUI may invoke a
/// binding while its row is disappearing; every setter therefore resolves the
/// stable setup/component identity again and becomes a no-op when that target
/// has already been removed.
struct SendableWritableKeyPath<Root, Value>: @unchecked Sendable {
    let value: WritableKeyPath<Root, Value>
}

enum CardSetupEditorBindingFactory {
    static func setupValue<Value: Sendable>(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        keyPath: WritableKeyPath<CardSetupDraft, Value>,
        fallback: Value
    ) -> Binding<Value> {
        let keyPath = SendableWritableKeyPath(value: keyPath)
        return Binding(
            get: {
                draft.wrappedValue.cardSetups
                    .first(where: { $0.id == cardSetupID })?[keyPath: keyPath.value]
                    ?? fallback
            },
            set: { value in
                var current = draft.wrappedValue
                guard let setupIndex = current.cardSetups.firstIndex(where: {
                    $0.id == cardSetupID
                }) else { return }
                current.cardSetups[setupIndex][keyPath: keyPath.value] = value
                draft.wrappedValue = current
            }
        )
    }

    static func componentValue<Value: Sendable>(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        componentID: UUID,
        keyPath: WritableKeyPath<CardSetupComponentDraft, Value>,
        fallback: Value
    ) -> Binding<Value> {
        let keyPath = SendableWritableKeyPath(value: keyPath)
        return Binding(
            get: {
                guard let setup = draft.wrappedValue.cardSetups.first(where: {
                    $0.id == cardSetupID
                }) else { return fallback }
                return setup.components.first(where: { $0.id == componentID })?[keyPath: keyPath.value]
                    ?? fallback
            },
            set: { value in
                var current = draft.wrappedValue
                guard let setupIndex = current.cardSetups.firstIndex(where: {
                    $0.id == cardSetupID
                }),
                let componentIndex = current.cardSetups[setupIndex].components.firstIndex(where: {
                    $0.id == componentID
                }) else { return }
                current.cardSetups[setupIndex].components[componentIndex][keyPath: keyPath.value] = value
                draft.wrappedValue = current
            }
        )
    }

    static func fixedText(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        componentID: UUID,
        fallback: String
    ) -> Binding<String> {
        componentActionValue(
            draft: draft,
            cardSetupID: cardSetupID,
            componentID: componentID,
            fallback: fallback,
            value: { component in
                guard case let .fixedText(text) = component.source else { return nil }
                return text
            },
            action: { .editFixedText(componentID: componentID, value: $0) }
        )
    }

    static func reveal(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        componentID: UUID,
        fallback: RevealMode
    ) -> Binding<RevealMode> {
        componentActionValue(
            draft: draft,
            cardSetupID: cardSetupID,
            componentID: componentID,
            fallback: fallback,
            value: { $0.reveal },
            action: { .setReveal(componentID: componentID, $0) }
        )
    }

    static func availability(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        fallback: CardSetupAvailabilityDraft
    ) -> Binding<CardSetupAvailabilityDraft> {
        Binding(
            get: {
                draft.wrappedValue.cardSetups
                    .first(where: { $0.id == cardSetupID })?.availability
                    ?? fallback
            },
            set: { value in
                var current = draft.wrappedValue
                guard current.cardSetups.first(where: { $0.id == cardSetupID })?.availability != nil
                else { return }
                guard CardSetupEditorReducer.apply(
                    .setAvailability(value),
                    to: &current,
                    cardSetupID: cardSetupID
                ) else { return }
                draft.wrappedValue = current
            }
        )
    }

    private static func componentActionValue<Value: Sendable>(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        componentID: UUID,
        fallback: Value,
        value: @escaping @Sendable (CardSetupComponentDraft) -> Value?,
        action: @escaping @Sendable (Value) -> CardSetupEditorAction
    ) -> Binding<Value> {
        Binding(
            get: {
                guard let setup = draft.wrappedValue.cardSetups.first(where: {
                    $0.id == cardSetupID
                }),
                let component = setup.components.first(where: { $0.id == componentID })
                else { return fallback }
                return value(component) ?? fallback
            },
            set: { newValue in
                var current = draft.wrappedValue
                guard CardSetupEditorReducer.apply(
                    action(newValue),
                    to: &current,
                    cardSetupID: cardSetupID
                ) else { return }
                draft.wrappedValue = current
            }
        )
    }
}

/// Shared Item Type Studio mutations that have cross-setup consequences.
/// Platform shells call these only in response to an explicit user edit, so
/// loading an unusual legacy definition remains a lossless operation.
public enum ItemTypeStudioDraftReducer {
    @discardableResult
    public static func changeFieldType(
        fieldID: UUID,
        to type: FieldType,
        in draft: inout ItemTypeStudioDraft
    ) -> ItemTypeStudioChangeSet {
        let changes = draft.changeFieldType(id: fieldID, to: type)
        for setupIndex in draft.cardSetups.indices
        where changes.affectedCardSetupIDs.contains(draft.cardSetups[setupIndex].id) {
            draft.cardSetups[setupIndex].refreshRecommendation(fields: draft.fields)
        }
        return changes
    }
}

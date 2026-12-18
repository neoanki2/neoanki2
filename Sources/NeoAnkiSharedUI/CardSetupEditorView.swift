import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Platform shells choose a stacked form, a canvas workspace, or focused mobile pages.
public enum CardSetupEditorPresentation: Equatable, Sendable {
    case stacked
    case workspace
    case mobile
}

private enum StudioSetupSection: String, CaseIterable, Identifiable {
    case compose = "Compose", response = "Response", generation = "Generation"
    var id: Self { self }
}

private enum StudioComposeMode: String, CaseIterable, Identifiable {
    case edit = "Edit", order = "Order", preview = "Preview"
    var id: Self { self }
}

private struct StudioUndoMove {
    let id: UUID
    let order: [UUID]
    let region: ComponentRegion
}

private struct StudioOrderGroup: Identifiable {
    let name: String
    let components: [CardSetupComponentDraft]
    var id: String { name }
}

/// The shared fillable Card setup editor used by both platform shells.
public struct CardSetupEditorView: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    @Binding private var draft: ItemTypeStudioDraft
    private let cardSetupID: UUID
    @Binding private var validationFocus: ItemTypeStudioValidationTarget?
    @Binding private var validationMessage: String?
    private let auditSection: CardSetupEditorAuditSection?
    private let presentation: CardSetupEditorPresentation

    private let sampleItem: Item?
    private let mediaStore: MediaStore?
    private let onOpenField: ((UUID) -> Void)?
    private let onEditSample: (() -> Void)?
    private let onSelectionChange: ((UUID?) -> Void)?
    private let initialSelectedComponentID: UUID?

    @State private var studioSection: StudioSetupSection = .compose
    @State private var composeMode: StudioComposeMode = .edit
    @State private var proofCardID: UUID?
    @State private var showsSelectedEditor = false
    @State private var showsLearningRoute = false
    @State private var undoMove: StudioUndoMove?
    @State private var moveNotice: String?
    @State private var isAnswerRevealed = false
    @State private var showsAdvanced = CardSetupEditorAdvancedPolicy.startsExpanded
    @State private var showsAdditionalContent = false
    @State private var pendingAudioSubmission = false
    @State private var sourceRequest: CardSetupSourceRequest?
    @State private var selectedComponentID: UUID?
    @FocusState private var focusedTarget: ItemTypeStudioValidationTarget?

    public init(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        validationFocus: Binding<ItemTypeStudioValidationTarget?> = .constant(nil),
        validationMessage: Binding<String?> = .constant(nil),
        auditSection: CardSetupEditorAuditSection? = nil,
        presentation: CardSetupEditorPresentation = .stacked,
        sampleItem: Item? = nil,
        mediaStore: MediaStore? = nil,
        onOpenField: ((UUID) -> Void)? = nil,
        onEditSample: (() -> Void)? = nil,
        initialSelectedComponentID: UUID? = nil,
        onSelectionChange: ((UUID?) -> Void)? = nil
    ) {
        _draft = draft
        self.cardSetupID = cardSetupID
        _validationFocus = validationFocus
        _validationMessage = validationMessage
        self.auditSection = auditSection
        self.presentation = presentation
        self.sampleItem = sampleItem
        self.mediaStore = mediaStore
        self.onOpenField = onOpenField
        self.onEditSample = onEditSample
        self.initialSelectedComponentID = initialSelectedComponentID
        self.onSelectionChange = onSelectionChange
        _selectedComponentID = State(initialValue: initialSelectedComponentID)
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    public var body: some View {
        Group {
            if let setupIndex {
                Group {
                    if auditSection == nil && presentation != .stacked {
                        studioEditor(setupIndex)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 24) {
                                if let auditSection {
                                    auditEditorSection(auditSection, setupIndex: setupIndex)
                                } else {
                                    editorSections(setupIndex)
                                }
                            }
                            .frame(maxWidth: 860)
                            .frame(maxWidth: .infinity)
                            .padding(20)
                        }
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupEditor)
                    }
                }
                .tint(presentation == .mobile ? SharedDesignSystem.mobileTint(for: colorScheme) : colorSchemeContrast == .increased ? .primary : .accentColor)
                .sheet(item: $sourceRequest) { request in
                    CardSetupSourcePicker(
                        fields: sourceFields(for: request),
                        allowsFixedText: request.hole != .media,
                        listNamesByFieldID: listNamesByFieldID,
                        offersRowsFromLists: auditSection == nil && presentation != .stacked && hasUnusedLists,
                        onShowGeneration: { studioSection = .generation },
                        componentID: request.componentID,
                        hole: request.hole
                    ) { source in
                        apply(source: source, request: request, setupIndex: setupIndex)
                    }
                }
                .confirmationDialog(
                    "Remove the expected answer?",
                    isPresented: $pendingAudioSubmission,
                    titleVisibility: .visible
                ) {
                    Button("Remove Answer and Continue", role: .destructive) {
                        apply(.setInteraction(
                            .audioSubmission,
                            confirmAudioAnswerRemoval: true
                        ))
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Audio Submission keeps no expected answer. It will be restored if you switch back before saving.")
                }
            } else {
                ContentUnavailableView(
                    "Card setup unavailable",
                    systemImage: "rectangle.on.rectangle.slash",
                    description: Text("Select another Card setup.")
                )
            }
        }
        .onChange(of: validationFocus, initial: true) { _, target in
            if target != focusedTarget { applyValidationFocus(target) }
        }
        .onChange(of: focusedTarget) { _, target in validationFocus = target }
        .onChange(of: cardSetupID) { _, _ in
            selectedComponentID = initialSelectedComponentID
            isAnswerRevealed = false
            proofCardID = nil
            showsSelectedEditor = false
            undoMove = nil
            moveNotice = nil
        }
        .onChange(of: sampleItem?.id) { _, _ in proofCardID = nil }
        .onChange(of: selectedComponentID) { _, selection in onSelectionChange?(selection) }
        .onChange(of: selectedSetupComponentIDs, initial: true) { _, ids in
            if let selectedComponentID, !ids.contains(selectedComponentID) {
                self.selectedComponentID = nil
            }
            if let undoMove, Set(undoMove.order) != Set(ids) {
                self.undoMove = nil
                moveNotice = nil
            }
        }
    }

    private var selectedSetupComponentIDs: [UUID] {
        guard let setupIndex else { return [] }
        return draft.cardSetups[setupIndex].components.map(\.id)
    }

    private func studioEditor(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Card setup section", selection: $studioSection) {
                    ForEach(StudioSetupSection.allCases) { section in
                        Text(section.rawValue).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("cardSetupEditor.section")

                if presentation == .workspace {
                    Spacer(minLength: 0)
                    Text(setup.name.isEmpty ? "Untitled card setup" : setup.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch studioSection {
                    case .compose:
                        studioCompose(index)
                    case .response:
                        identitySection(index)
                        promptAndResponse(index)
                        responseSources(index)
                        layoutSection(index)
                        DisclosureGroup("Learning route", isExpanded: $showsLearningRoute) {
                            learningRouteEditor(index)
                                .padding(.top, 8)
                        }
                    case .generation:
                        Text("Generate cards").font(.title2.weight(.semibold))
                        Text("Choose when this setup makes cards and which rows contribute to each one.")
                            .foregroundStyle(.secondary)
                        cardCreationEditor(index)
                        Divider()
                        availabilityEditor(index)
                    }
                }
                .frame(maxWidth: studioSection == .compose ? 920 : 660)
                .frame(maxWidth: .infinity)
                .padding(18)
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupEditor)
    }

    @ViewBuilder
    private func responseSources(_ index: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { recipeContents(index) }
            VStack(alignment: .leading, spacing: 8) { recipeContents(index) }
        }
        validationMessages(for: .recipe(cardSetupID: cardSetupID, purpose: .question))
        validationMessages(for: .recipe(cardSetupID: cardSetupID, purpose: .expectedAnswer))
        validationMessages(for: .answerMethod(cardSetupID: cardSetupID))
    }

    private func studioCompose(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let proof = CardSetupEditorProof(draft: draft, setup: setup, sampleItem: sampleItem)
        let card = proof.card(proofCardID)
        return VStack(alignment: .leading, spacing: 12) {
            studioComposeHeader(setup, proof: proof)
            studioCard(proof, card: card, setup: setup)
            if composeMode == .order {
                studioOrder(setup, card: card)
            }
            if composeMode != .preview {
                studioSelectionStrip(index)
            }
            if let moveNotice, let undoMove {
                HStack {
                    Text(moveNotice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Undo") {
                        if apply(.restoreCanvasPosition(
                            undoMove.order, componentID: undoMove.id, region: undoMove.region
                        )) {
                            selectedComponentID = undoMove.id
                        }
                        self.undoMove = nil
                        self.moveNotice = nil
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func studioComposeHeader(_ setup: CardSetupDraft, proof: CardSetupEditorProof) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    studioModePicker
                    Spacer(minLength: 8)
                    studioRevealPicker(setup)
                }
                VStack(alignment: .leading, spacing: 8) {
                    studioModePicker
                    studioRevealPicker(setup)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    studioSampleLabel(proof)
                    Spacer(minLength: 8)
                    studioSampleCoordinate(proof)
                }
                VStack(alignment: .leading, spacing: 6) {
                    studioSampleLabel(proof)
                    studioSampleCoordinate(proof)
                }
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.canvas)
    }

    private var studioModePicker: some View {
        Picker("Canvas mode", selection: $composeMode) {
            ForEach(StudioComposeMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 280)
        .accessibilityIdentifier("cardSetupEditor.canvasMode")
    }

    @ViewBuilder
    private func studioRevealPicker(_ setup: CardSetupDraft) -> some View {
        if setup.interaction != .audioSubmission {
            HStack(spacing: 6) {
                Button("Front") { studioSetRevealed(false) }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(isAnswerRevealed ? [] : .isSelected)
                Button("Revealed") { studioSetRevealed(true) }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(isAnswerRevealed ? .isSelected : [])
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.showAnswer)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.35), in: Capsule())
        }
    }

    private func studioSetRevealed(_ revealed: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            isAnswerRevealed = revealed
        }
    }

    private func studioSampleLabel(_ proof: CardSetupEditorProof) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(proof.sampleLabel)
                .font(.subheadline)
                .lineLimit(1)
            if proof.isSavedSample {
                Text("Sample item")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func studioSampleCoordinate(_ proof: CardSetupEditorProof) -> some View {
        if proof.cards.count > 1 {
            Picker("Card variant", selection: Binding(
                get: { proof.card(proofCardID)?.id },
                set: { proofCardID = $0 }
            )) {
                ForEach(proof.cards) { card in
                    Text(proof.coordinate(card)).tag(Optional(card.id))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("cardSetupEditor.sampleVariant")
        }
        if proof.isLimited {
            Text("Sampled combinations")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func studioCard(
        _ proof: CardSetupEditorProof, card: DueCard?, setup: CardSetupDraft
    ) -> some View {
        VStack(spacing: 16) {
            if let card, !card.studyComponents.isEmpty {
                CardSetupEditorStudyCard(
                    card: card,
                    revealed: isAnswerRevealed && setup.interaction != .audioSubmission,
                    mediaStore: mediaStore,
                    mobileReading: presentation == .mobile,
                    allowsAutoplay: composeMode == .preview
                ) { component, content in
                    studioCardComponent(component, content: content, setup: setup)
                }

                if !isAnswerRevealed || setup.interaction == .audioSubmission {
                    studioSampleResponse(card.response)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.dashed")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text(card == nil ? "No generated card" : "No visible content").font(.headline)
                    Text(card == nil ? proof.emptyReason : "The fields used on this card are empty in the sample.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if let onEditSample { Button("Edit sample item", action: onEditSample) }
                    if setup.availability != nil || setup.cardCreation?.checkedFieldIDs?.isEmpty == false {
                        Button("Review generation rules") { studioSection = .generation }
                    }
                }
                .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 650)
        .padding(.horizontal, 18)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, minHeight: 230)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.quaternary, lineWidth: 1)
        }
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Study card")
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.auditPreview)
    }

    @ViewBuilder
    private func studioSampleResponse(_ response: ResponseMode) -> some View {
        let hint: (String, String)? = switch response {
        case .onYourOwn: nil
        case .type: ("Type an answer", "keyboard")
        case .choose: ("Choose an answer", "list.bullet")
        case .arrange: ("Arrange the answer", "arrow.up.arrow.down")
        case .record: ("Record or reveal", "waveform")
        case .audioSubmission: ("Record a private response", "waveform")
        }
        if let hint {
            Label(hint.0, systemImage: hint.1)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func studioCardComponent(
        _ component: ResolvedTemplateComponent, content: ContentValueView, setup: CardSetupDraft
    ) -> some View {
        let inset = content.padding(3)
        if composeMode == .preview || !setup.components.contains(where: { $0.id == component.id }) {
            inset
        } else {
            inset
                .overlay {
                    if selectedComponentID == component.id {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { studioSelect(component.id) }
                .focusable()
                .onKeyPress(.return) { studioSelect(component.id); return .handled }
                .onKeyPress(.space) { studioSelect(component.id); return .handled }
                .accessibilityAction(named: Text("Select content")) { studioSelect(component.id) }
                .accessibilityAddTraits(selectedComponentID == component.id ? .isSelected : [])
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.component(component.id))
                .modifier(StudioContentDragTarget(id: component.id, move: studioDrop))
        }
    }

    private func studioOrder(_ setup: CardSetupDraft, card: DueCard?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Content order").font(.headline)
            if setup.components.isEmpty {
                Text("Add content to begin.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(studioOrderGroups(setup)) { group in
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(group.components) { component in
                        studioOrderRow(component, card: card)
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    private func studioOrderGroups(_ setup: CardSetupDraft) -> [StudioOrderGroup] {
        let groups: [StudioOrderGroup]
        if setup.layout == .focus {
            let answers = setup.components.filter { $0.purpose == .expectedAnswer }
            let explanation = setup.components.filter { $0.purpose == .supporting && $0.reveal == .hiddenUntilAnswer }
            let revealedIDs = Set((answers + explanation).map(\.id))
            groups = [
                .init(name: "Front", components: setup.components.filter { !revealedIDs.contains($0.id) }),
                .init(name: "Answer", components: answers),
                .init(name: "After reveal", components: explanation),
            ]
        } else {
            groups = CardWireframeDescriptor.descriptor(for: setup.layout).accessibilityHoles.map { position in
                .init(name: position.hole.displayName, components: setup.components.filter { $0.region == position.region })
            }
        }
        return groups.filter { !$0.components.isEmpty }
    }

    private func studioOrderRow(_ component: CardSetupComponentDraft, card: DueCard?) -> some View {
        Button {
            studioSelect(component.id)
        } label: {
            HStack {
                Text(sourceLabel(component.source)).lineLimit(2)
                Spacer(minLength: 8)
                Text(studioVisibility(component, card: card))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(
                selectedComponentID == component.id ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedComponentID == component.id ? .isSelected : [])
        .accessibilityIdentifier("cardSetupEditor.order.\(component.id)")
        .modifier(StudioContentDragTarget(id: component.id, move: studioDrop))
    }

    private func studioVisibility(_ component: CardSetupComponentDraft, card: DueCard?) -> String {
        guard let source = component.source.slotSource else { return "Missing content" }
        if let card, SideContent.contentValue(for: source, from: card.studyItem)?.isEmpty != false {
            return "Empty in sample"
        }
        if component.purpose == .expectedAnswer { return "Expected answer" }
        if component.reveal == .hiddenUntilAnswer { return "After reveal" }
        if component.reveal == .blurred { return "Blurred on front" }
        return "Front"
    }

    private func studioSelectionStrip(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let componentIndex = setup.components.firstIndex { $0.id == selectedComponentID }
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { studioStripContents(setup, componentIndex: componentIndex) }
                VStack(alignment: .leading, spacing: 8) { studioStripContents(setup, componentIndex: componentIndex) }
            }
            if showsSelectedEditor, let componentIndex {
                Divider()
                studioSelectedDetails(componentIndex, index: index)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func studioStripContents(_ setup: CardSetupDraft, componentIndex: Int?) -> some View {
        if let componentIndex {
            let component = setup.components[componentIndex]
            if let fieldID = component.source.fieldID, let onOpenField {
                Button { onOpenField(fieldID) } label: {
                    Label(studioSourceLabel(component.source), systemImage: "arrow.up.right")
                        .lineLimit(2)
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Opens this source in Fields")
            } else {
                Text(studioSourceLabel(component.source))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            studioMoveMenu(component, setup: setup)
            Button(showsSelectedEditor ? "Done" : "Edit content") { showsSelectedEditor.toggle() }
                .buttonStyle(.borderless)
        } else {
            Text("Select content on the card.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }

        studioAddMenu(setup)
    }

    private func studioSourceLabel(_ source: CardSetupComponentSourceDraft) -> String {
        if case .fixedText = source { return "Fixed text" }
        if let id = source.fieldID,
           let list = draft.lists.first(where: { $0.columns.contains(where: { $0.id == id }) }),
           let column = list.columns.first(where: { $0.id == id }) {
            return "\(list.name) → \(column.name)"
        }
        return sourceLabel(source)
    }

    private func studioAddMenu(_ setup: CardSetupDraft) -> some View {
        Menu("Add content", systemImage: "plus") {
            ForEach(CardWireframeDescriptor.descriptor(for: setup.layout).accessibilityHoles) { hole in
                if hole.hole != .answer || setup.interaction != .audioSubmission {
                    Button(hole.hole.displayName) {
                        sourceRequest = .init(componentID: nil, hole: hole.hole, insertAfter: selectedComponentID)
                    }
                }
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addContent)
    }

    private func studioMoveMenu(_ component: CardSetupComponentDraft, setup: CardSetupDraft) -> some View {
        let siblings = setup.components.filter {
            CardSetupEditorReducer.canReorderOnCanvas(component, relativeTo: $0, layout: setup.layout)
        }
        let index = siblings.firstIndex(where: { $0.id == component.id }) ?? 0
        return Menu("Move", systemImage: "arrow.up.arrow.down") {
            if index > 0 {
                Button("Earlier", systemImage: "arrow.up") {
                    studioMove(component.id, relativeTo: siblings[index - 1].id, before: true)
                }
                if index > 1, let first = siblings.first {
                    Button("Move to top", systemImage: "arrow.up.to.line") {
                        studioMove(component.id, relativeTo: first.id, before: true)
                    }
                }
            }
            if index + 1 < siblings.count {
                Button("Later", systemImage: "arrow.down") {
                    studioMove(component.id, relativeTo: siblings[index + 1].id, before: false)
                }
                if index + 2 < siblings.count, let last = siblings.last {
                    Button("Move to bottom", systemImage: "arrow.down.to.line") {
                        studioMove(component.id, relativeTo: last.id, before: false)
                    }
                }
            }
            if setup.layout != .focus {
                Divider()
                ForEach(CardWireframeDescriptor.descriptor(for: setup.layout).accessibilityHoles) { destination in
                    if destination.region != component.region
                        && (destination.region != .media || studioIsVisual(component)) {
                        Button("Place in \(destination.hole.displayName)") {
                            studioApplyMove(component.id, .moveCanvasRegion(component.id, destination.region))
                        }
                    }
                }
            }
        }
        .disabled(setup.layout == .focus && siblings.count <= 1)
    }

    private func studioIsVisual(_ component: CardSetupComponentDraft) -> Bool {
        guard let kind = mediaKind(for: component.source) else { return false }
        return kind != .audio
    }

    private func studioSelectedDetails(_ componentIndex: Int, index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let component = setup.components[componentIndex]
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { studioContentActions(component, descriptor: descriptor, index: index) }
                VStack(alignment: .leading, spacing: 8) {
                    studioContentActions(component, descriptor: descriptor, index: index)
                }
            }
            componentContextControls(componentIndex, setupIndex: index)
            if component.source.fieldID != nil {
                Toggle("Show field name", isOn: componentBinding(componentIndex, index, \.showsLabel))
                    .neoAnkiTouchTarget()
            }
            let isCanonical = CardSetupEditorReducer.isCanonical(component, descriptor: descriptor)
            Menu(isCanonical ? "Change role" : "Change role and position") {
                ForEach(descriptor.accessibilityHoles) { destination in
                    if (!isCanonical || destination.region != component.region)
                        && (destination.hole != .answer || setup.interaction != .audioSubmission)
                        && (destination.region != .media || studioIsVisual(component)) {
                        Button(destination.hole.displayName) {
                            if apply(.canonicalize(componentID: component.id, hole: destination.hole)),
                               destination.hole == .answer { studioSetRevealed(true) }
                        }
                    }
                }
            }
            validationMessages(for: .component(cardSetupID: cardSetupID, componentID: component.id))
        }
    }

    @ViewBuilder
    private func studioContentActions(
        _ component: CardSetupComponentDraft, descriptor: CardWireframeDescriptor, index: Int
    ) -> some View {
        Button("Change source", systemImage: "arrow.left.arrow.right") {
            sourceRequest = .init(componentID: component.id, hole: descriptor.hole(for: component.region))
        }
        .focused($focusedTarget, equals: .component(cardSetupID: cardSetupID, componentID: component.id))
        Button("Duplicate", systemImage: "plus.square.on.square") {
            duplicateComponent(component.id, setupIndex: index)
        }
        Button("Remove", systemImage: "trash", role: .destructive) {
            apply(.removeComponent(component.id))
        }
    }

    private func studioSelect(_ id: UUID) {
        if selectedComponentID != id { showsSelectedEditor = false }
        selectedComponentID = id
    }

    private func studioDrop(_ id: UUID, at target: UUID, before: Bool) -> Bool {
        studioMove(id, relativeTo: target, before: before)
    }

    @discardableResult
    private func studioMove(_ id: UUID, relativeTo target: UUID, before: Bool) -> Bool {
        studioApplyMove(id, .moveCanvasComponent(id, relativeTo: target, before: before))
    }

    @discardableResult
    private func studioApplyMove(_ id: UUID, _ action: CardSetupEditorAction) -> Bool {
        guard let setupIndex,
              let component = draft.cardSetups[setupIndex].components.first(where: { $0.id == id }) else {
            return false
        }
        let order = draft.cardSetups[setupIndex].components.map(\.id)
        let moved = withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { apply(action) }
        guard moved else { return false }
        undoMove = .init(id: id, order: order, region: component.region)
        moveNotice = "\(studioSourceLabel(component.source)) moved."
        studioSelect(id)
        return true
    }

    private var setupIndex: Int? {
        draft.cardSetups.firstIndex { $0.id == cardSetupID }
    }

    private func applyValidationFocus(_ requestedTarget: ItemTypeStudioValidationTarget?) {
        let target = CardSetupEditorFocusPolicy.target(
            for: requestedTarget,
            cardSetupID: cardSetupID
        )
        guard let target, let setupIndex else {
            focusedTarget = nil
            return
        }

        let setup = draft.cardSetups[setupIndex]
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        let disclosures = CardSetupEditorFocusPolicy.disclosures(
            for: target,
            cardSetupID: cardSetupID,
            additionalComponentIDs: projection.additionalComponentIDs
        )
        if disclosures.showsAdvanced { showsAdvanced = true }
        if disclosures.showsAdditionalContent { showsAdditionalContent = true }

        if case let .component(_, componentID) = target {
            selectedComponentID = componentID
        }
        let usesStudio = auditSection == nil && presentation != .stacked
        if usesStudio {
            switch target {
            case .component:
                studioSection = .compose
                composeMode = .order
                showsSelectedEditor = true
            case .availability:
                studioSection = .generation
            case .layout, .cardSetup, .answerMethod, .recipe:
                studioSection = .response
            case .itemTypeName, .field:
                break
            }
        }

        guard usesStudio || disclosures.showsAdvanced || disclosures.showsAdditionalContent else {
            focusedTarget = target
            return
        }
        // Give the selected section a render pass before moving keyboard focus.
        Task { @MainActor in
            await Task.yield()
            guard validationFocus == requestedTarget else { return }
            focusedTarget = target
        }
    }

    @ViewBuilder
    private func auditEditorSection(
        _ section: CardSetupEditorAuditSection,
        setupIndex: Int
    ) -> some View {
        switch section {
        case .preview:
            auditSectionMarker(section)
            previewSection(setupIndex)
        case .additional:
            let setup = draft.cardSetups[setupIndex]
            let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
            let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
            if let componentIndex = setup.components.firstIndex(where: {
                projection.isAdditional($0.id)
            }) {
                auditSectionMarker(section)
                additionalContentRow(
                    componentIndex,
                    setupIndex: setupIndex,
                    descriptor: descriptor
                )
            }
        case .advanced:
            auditSectionMarker(section)
            advancedSection(setupIndex)
        case .availability:
            auditSectionMarker(section)
            availabilityEditor(setupIndex)
        case .learningRoute:
            auditSectionMarker(section)
            learningRouteEditor(setupIndex)
        }
    }

    private func auditSectionMarker(_ section: CardSetupEditorAuditSection) -> some View {
        Text("Accessibility audit: \(section.displayName)")
            .font(.caption)
            .foregroundStyle(.primary)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.auditSection(section))
    }

    @ViewBuilder
    private func editorSections(_ setupIndex: Int) -> some View {
        identitySection(setupIndex)
        recipeSection(setupIndex)
        layoutSection(setupIndex)
        previewSection(setupIndex)
        namedContentSection(setupIndex)
        advancedSection(setupIndex)
    }

    private func identitySection(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Card setup")
                .font(.headline)
            TextField("Name", text: setupBinding(index, \.name))
                .textFieldStyle(.roundedBorder)
                .focused($focusedTarget, equals: .cardSetup(cardSetupID))
                .accessibilityLabel("Card setup name")
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupName)
                .frame(minHeight: 44)
            validationMessages(for: .cardSetup(cardSetupID))
        }
    }

    private func recipeSection(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            promptAndResponse(index)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { recipeContents(index) }
                VStack(alignment: .leading, spacing: 12) { recipeContents(index) }
            }
            Text("Create cards from").font(.headline)
            cardCreationEditor(index)
            validationMessages(for: .recipe(cardSetupID: cardSetupID, purpose: .question))
            validationMessages(for: .answerMethod(cardSetupID: cardSetupID))
            validationMessages(for: .recipe(
                cardSetupID: cardSetupID,
                purpose: .expectedAnswer
            ))
        }
    }

    @ViewBuilder
    private func recipeContents(_ index: Int) -> some View {
        recipeSourceButton(title: "Prompt content", purpose: .question, setupIndex: index)
        if draft.cardSetups[index].interaction == .audioSubmission {
            VStack(alignment: .leading, spacing: 2) {
                Label("Spoken response", systemImage: "waveform")
                Text("Responses remain private on this device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        } else {
            recipeSourceButton(title: "Answer", purpose: .expectedAnswer, setupIndex: index)
        }
    }

    private func recipeSourceButton(
        title: String,
        purpose: ComponentPurpose,
        setupIndex: Int
    ) -> some View {
        let setup = draft.cardSetups[setupIndex]
        let component = setup.components.first { $0.purpose == purpose }
        return Button {
            let hole: CardWireframeHole = purpose == .question ? .question : .answer
            sourceRequest = .init(componentID: component?.id, hole: hole)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(component.map { sourceLabel($0.source) } ?? "Choose content")
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Choose a field or fixed text")
        .accessibilityIdentifier(
            purpose == .question
                ? ItemTypeStudioAccessibilityID.recipeQuestion
                : ItemTypeStudioAccessibilityID.recipeAnswer
        )
        .focused(
            $focusedTarget,
            equals: .recipe(cardSetupID: cardSetupID, purpose: purpose)
        )
    }

    private func layoutSection(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Layout").font(.headline)
                Spacer()
                if let recommendation = setup.recommendation {
                    Label(
                        "Recommended: \(recommendation.layout.displayName)",
                        systemImage: "sparkles"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                ForEach(CardLayoutID.allCases, id: \.self) { layout in
                    CardLayoutChoice(
                        layout: layout,
                        isSelected: setup.layout == layout,
                        isRecommended: setup.recommendation?.layout == layout
                    ) {
                        apply(.chooseLayout(layout))
                    }
                    .focused($focusedTarget, equals: .layout(cardSetupID: cardSetupID))
                }
            }
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.layoutPicker)
            Text(setup.layout.guidance)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Toggle("Fit study area", isOn: setupBinding(index, \.fitStudyArea))
                .accessibilityIdentifier("fitStudyAreaToggle")
            Text("Scales a text prompt to fill the study area. Revealed answers keep their normal size.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            validationMessages(for: .layout(cardSetupID: cardSetupID))
        }
    }

    private var answerVisibilityButton: some View {
        Button(
            isAnswerRevealed ? "Hide Answer" : "Show Answer",
            systemImage: isAnswerRevealed ? "eye.slash" : "eye"
        ) {
            studioSetRevealed(!isAnswerRevealed)
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.showAnswer)
        .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
    }

    private var previewUsesVerticalHeader: Bool {
#if os(iOS)
        dynamicTypeSize.isAccessibilitySize
#else
        false
#endif
    }

    private func previewSection(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        return VStack(alignment: .leading, spacing: 12) {
            if previewUsesVerticalHeader {
                VStack(alignment: .leading, spacing: 8) { Text(CardSetupEditorAccessibilityLabel.preview).font(.headline); answerVisibilityButton }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(CardSetupEditorAccessibilityLabel.preview).font(.headline); Spacer(); answerVisibilityButton }
                    VStack(alignment: .leading, spacing: 8) { Text(CardSetupEditorAccessibilityLabel.preview).font(.headline); answerVisibilityButton }
                }
            }

            CardWireframeView(
                layout: setup.layout,
                components: projection.resolvedComponents,
                isAnswerRevealed: isAnswerRevealed,
                emptyHoleView: presentation == .mobile ? nil : { hole in
                    AnyView(emptyHole(hole, setupIndex: index))
                },
                mobileReading: presentation == .mobile
            ) { component, hole in
                previewComponent(
                    component,
                    hole: hole,
                    setupIndex: index,
                    rendering: projection.previewRendering(
                        for: component,
                        isAnswerRevealed: isAnswerRevealed
                    )
                )
            }
            .frame(maxWidth: .infinity, minHeight: presentation == .mobile ? 240 : 360)
            .padding(16)
            .background(.quaternary.opacity(0.24), in: RoundedRectangle(cornerRadius: 20))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.auditPreview)
    }

    @ViewBuilder
    private func emptyHole(_ hole: CardWireframeHole, setupIndex: Int) -> some View {
        let usesIncreasedContrast = colorSchemeContrast == .increased
        let colors = SharedDesignSystem.emptyHoleColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        let foreground = colors.foreground
        let background = colors.fill
        let border: Color = usesIncreasedContrast
            ? foreground
            : Color.accentColor.opacity(0.5)

        Button {
            sourceRequest = .init(componentID: nil, hole: hole)
        } label: {
            Label("Add \(hole.displayName)", systemImage: "plus")
                .font(.callout)
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(background, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(border, lineWidth: usesIncreasedContrast ? 2 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
#if !os(macOS)
        .accessibilityElement(children: .ignore)
#endif
        .accessibilityLabel("Add \(hole.displayName)")
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.hole(hole))
    }

    private func previewComponent(
        _ component: ResolvedTemplateComponent,
        hole: CardWireframeHole,
        setupIndex: Int,
        rendering: CardSetupEditorPreviewRendering
    ) -> some View {
        let isSelected = presentation == .workspace && selectedComponentID == component.id
        return Button {
            sourceRequest = .init(componentID: component.id, hole: hole)
        } label: {
            ZStack(alignment: .topTrailing) {
                Label(
                    component.value.editorPreviewText,
                    systemImage: previewSymbol(for: component.id, setupIndex: setupIndex)
                )
                .lineLimit(3)
                .blur(radius: rendering == .blurred ? 8 : 0)
                .opacity(rendering == .concealed ? 0 : 1)

                if rendering != .content {
                    Label(
                        rendering == .blurred ? "Blurred until answer" : "Concealed until answer",
                        systemImage: "eye.slash"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
            .padding(.horizontal, 10)
            .background(.background.opacity(0.82), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isSelected ? Color.accentColor : Color.clear,
                        lineWidth: isSelected ? 2 : 0
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
#if !os(macOS)
        .accessibilityElement(children: .ignore)
#endif
        .accessibilityLabel(previewAccessibilityLabel(component, rendering: rendering))
        .accessibilityHint(
            presentation == .workspace
                ? "Selects this content for editing"
                : "Edit this content source"
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.component(component.id))
    }

    private func namedContentSection(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        return VStack(alignment: .leading, spacing: 16) {
            Text("Content").font(.headline)
            ForEach(descriptor.accessibilityHoles) { holeDescriptor in
                namedHoleContent(holeDescriptor.hole, index: index)
                    .padding(12)
                    .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
            }

            if !projection.additionalComponentIDs.isEmpty {
                DisclosureGroup("Additional content", isExpanded: $showsAdditionalContent) {
                    VStack(spacing: 8) {
                        ForEach(setup.components.indices.filter {
                            projection.isAdditional(setup.components[$0].id)
                        }, id: \.self) { componentIndex in
                            additionalContentRow(componentIndex, setupIndex: index, descriptor: descriptor)
                        }
                    }
                    .padding(.top, 8)
                }
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.additionalContent)
                .frame(
                    maxWidth: .infinity,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    alignment: .leading
                )
                Text("Legacy placement stays unchanged until you explicitly move it into a named hole.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func namedHoleContent(_ hole: CardWireframeHole, index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        let indices = setup.components.indices.filter {
            descriptor.hole(for: setup.components[$0].region) == hole && !projection.isAdditional(setup.components[$0].id)
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if presentation != .mobile { Text(hole.displayName).font(.subheadline.weight(.semibold)) }
                Spacer()
                Button { sourceRequest = .init(componentID: nil, hole: hole) } label: {
                    if presentation == .mobile {
                        Label("Add Content", systemImage: "plus").frame(minHeight: 44)
                    } else { Image(systemName: "plus") }
                }.accessibilityLabel("Add \(hole.displayName) content")
                    .frame(minWidth: 44, minHeight: 44)
            }
            if indices.isEmpty { Text("No content").font(.footnote).foregroundStyle(.secondary) }
            ForEach(indices, id: \.self) { componentEditorRow($0, setupIndex: index, descriptor: descriptor) }
        }
    }

    private func contentActionIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .frame(minWidth: presentation == .mobile ? 44 : nil, minHeight: presentation == .mobile ? 44 : nil)
            .contentShape(Rectangle())
    }

    private func componentEditorRow(
        _ componentIndex: Int,
        setupIndex: Int,
        descriptor: CardWireframeDescriptor
    ) -> some View {
        let component = draft.cardSetups[setupIndex].components[componentIndex]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    sourceRequest = .init(
                        componentID: component.id,
                        hole: descriptor.hole(for: component.region)
                    )
                } label: {
                    Text(sourceLabel(component.source))
                        .frame(maxWidth: presentation == .mobile ? .infinity : nil,
                               minHeight: presentation == .mobile ? 44 : nil, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .focused(
                    $focusedTarget,
                    equals: .component(cardSetupID: cardSetupID, componentID: component.id)
                )

                localMoveButtons(componentIndex, setupIndex: setupIndex)

                Button(role: .destructive) {
                    apply(.removeComponent(component.id))
                } label: { contentActionIcon("trash") }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Remove \(sourceLabel(component.source))")
                .frame(minWidth: 44, minHeight: 44)
            }
            componentContextControls(componentIndex, setupIndex: setupIndex)
            validationMessages(for: .component(
                cardSetupID: cardSetupID,
                componentID: component.id
            ))
        }
        .padding(8)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private func additionalContentRow(
        _ componentIndex: Int,
        setupIndex: Int,
        descriptor: CardWireframeDescriptor
    ) -> some View {
        let component = draft.cardSetups[setupIndex].components[componentIndex]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    sourceRequest = .init(
                        componentID: component.id,
                        hole: descriptor.hole(for: component.region)
                    )
                } label: {
                    Text(sourceLabel(component.source))
                        .frame(maxWidth: presentation == .mobile ? .infinity : nil,
                               minHeight: presentation == .mobile ? 44 : nil, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .lineLimit(2)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityLabel(CardSetupEditorAccessibilityLabel.editSource(component.source, fields: currentSourceFields))
                .accessibilityIdentifier(
                    ItemTypeStudioAccessibilityID.additionalSource(component.id)
                )

                placementMoveButtons(componentIndex, setupIndex: setupIndex)

                Button(role: .destructive) {
                    apply(.removeComponent(component.id))
                } label: { contentActionIcon("trash") }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Remove \(sourceLabel(component.source))")
                .frame(minWidth: 44, minHeight: 44)
            }
            Text("Stored as \(component.region.rawValue) / \(component.purpose.editorDisplayName)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Menu("Move into named hole", systemImage: "arrow.turn.down.right") {
                ForEach(descriptor.accessibilityHoles) { holeDescriptor in
                    Button(holeDescriptor.hole.displayName) {
                        apply(.canonicalize(componentID: component.id, hole: holeDescriptor.hole))
                    }
                }
            }
            .frame(
                minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
            )
            .focused(
                $focusedTarget,
                equals: .component(cardSetupID: cardSetupID, componentID: component.id)
            )
            componentContextControls(componentIndex, setupIndex: setupIndex)
        }
        .padding(10)
        .background(.quaternary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func componentContextControls(_ componentIndex: Int, setupIndex: Int) -> some View {
        let component = draft.cardSetups[setupIndex].components[componentIndex]
        if case .fixedText = component.source {
            TextField("Fixed text", text: fixedTextBinding(componentIndex, setupIndex: setupIndex), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.fixedText(component.id))
                .frame(minHeight: 44)
        }

        let selectedFieldType = fieldType(for: component.source)
        let allowedRevealModes = CardSetupRevealControlPolicy.allowedModes(
            purpose: component.purpose,
            fieldType: selectedFieldType
        )
        if allowedRevealModes.contains(component.reveal) {
            Picker("Reveal", selection: revealBinding(component.id, setupIndex: setupIndex)) {
                ForEach(allowedRevealModes, id: \.self) { mode in
                    Text(mode.editorDisplayName).tag(mode)
                }
            }
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.reveal(component.id))
            .frame(minHeight: 44)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    "Stored reveal “\(component.reveal.editorDisplayName)” is not valid for this content.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                let repair = CardSetupRevealControlPolicy.repairMode(
                    purpose: component.purpose,
                    fieldType: selectedFieldType
                )
                Button("Use \(repair.editorDisplayName)") {
                    apply(.setReveal(componentID: component.id, repair))
                }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier(
                    ItemTypeStudioAccessibilityID.revealRepair(component.id)
                )
            }
        }

        let supportedMedia = MediaBehavior.supported(for: mediaKind(for: component.source))
        if !component.mediaBehavior.isSupported(for: mediaKind(for: component.source)) {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    "Stored playback is not compatible with this content.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Button("Use Default Playback") {
                    apply(.repairMediaBehavior(component.id))
                }
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
            }
        } else if supportedMedia.count > 1 {
            Picker("Playback", selection: componentBinding(componentIndex, setupIndex, \.mediaBehavior)) {
                ForEach(supportedMedia, id: \.self) { behavior in
                    Text(behavior.editorDisplayName).tag(behavior)
                }
            }
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.playback(component.id))
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
        }
    }

    private func localMoveButtons(
        _ componentIndex: Int,
        setupIndex: Int
    ) -> some View {
        let setup = draft.cardSetups[setupIndex]
        let componentID = setup.components[componentIndex].id
        let availability = CardSetupEditorReducer.moveAvailability(componentID: componentID, in: setup)
        return HStack(spacing: 0) {
            Button {
                apply(.moveComponent(componentID, .earlier))
            } label: { contentActionIcon("chevron.up") }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Move content up")
            .disabled(!availability.canMoveEarlier)
            .frame(minWidth: 44, minHeight: 44)
            Button {
                apply(.moveComponent(componentID, .later))
            } label: { contentActionIcon("chevron.down") }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Move content down")
            .disabled(!availability.canMoveLater)
            .frame(minWidth: 44, minHeight: 44)
        }
    }

    private func placementMoveButtons(
        _ componentIndex: Int,
        setupIndex: Int
    ) -> some View {
        let setup = draft.cardSetups[setupIndex]
        let componentID = setup.components[componentIndex].id
        let availability = CardSetupEditorReducer.moveAvailability(componentID: componentID, in: setup)
        return HStack(spacing: 0) {
            Button {
                apply(.moveAdditionalComponent(componentID, .earlier))
            } label: { contentActionIcon("chevron.up") }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Move content up")
            .accessibilityIdentifier(
                ItemTypeStudioAccessibilityID.additionalMoveUp(componentID)
            )
            .disabled(!availability.canMoveEarlier)
            .frame(minWidth: 44, minHeight: 44)
            Button {
                apply(.moveAdditionalComponent(componentID, .later))
            } label: { contentActionIcon("chevron.down") }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Move content down")
            .accessibilityIdentifier(
                ItemTypeStudioAccessibilityID.additionalMoveDown(componentID)
            )
            .disabled(!availability.canMoveLater)
            .frame(minWidth: 44, minHeight: 44)
        }
    }

    private func advancedSection(_ index: Int) -> some View {
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                showsAdvanced.toggle()
            } label: {
                HStack {
                    Text(CardSetupEditorAccessibilityLabel.advanced).font(.headline)
                    Spacer()
                    Image(systemName: showsAdvanced ? "chevron.down" : "chevron.right")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Optional Availability and Learning route settings")
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.advanced)
            .accessibilityValue(CardSetupEditorAdvancedPolicy.accessibilityValue(isExpanded: showsAdvanced))
            .frame(
                maxWidth: .infinity,
                minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                alignment: .leading
            )

            if showsAdvanced {
                VStack(alignment: .leading, spacing: 20) {
                    availabilityEditor(index)
                    Divider()
                    learningRouteEditor(index)
                }
                .padding(.top, 12)
            }
        }
    }

    @ViewBuilder
    private func promptAndResponse(_ index: Int) -> some View {
        let interaction = interactionBinding(index)
        let override = setupBinding(index, \.responseOverride)
        Picker("Prompt", selection: Binding(
            get: { interaction.wrappedValue.promptFormat },
            set: { format in
                let mode = override.wrappedValue ?? interaction.wrappedValue.defaultResponse
                switch format {
                case .standard:
                    interaction.wrappedValue = mode.standardInteraction
                    override.wrappedValue = nil
                case .cloze, .imageOcclusion:
                    interaction.wrappedValue = format == .cloze ? .cloze : .imageOcclusion
                    override.wrappedValue = mode == .type ? .type : nil
                }
            }
        )) {
            Text("Standard").tag(PromptFormat.standard)
            Text("Cloze").tag(PromptFormat.cloze)
            Text("Image Occlusion").tag(PromptFormat.imageOcclusion)
        }
        Picker("Response", selection: Binding(
            get: { override.wrappedValue ?? interaction.wrappedValue.defaultResponse },
            set: { mode in
                if interaction.wrappedValue.promptFormat == .standard {
                    interaction.wrappedValue = mode.standardInteraction
                    override.wrappedValue = nil
                } else {
                    override.wrappedValue = mode == .onYourOwn ? nil : mode
                }
            }
        )) {
            let modes = CardSetupAnswerMethodPolicy.responseModes(for: interaction.wrappedValue)
            ForEach(modes, id: \.self) { mode in Text(mode.editorDisplayName).tag(mode) }
        }
        .focused($focusedTarget, equals: .answerMethod(cardSetupID: cardSetupID))
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.answerMethod)
    }

    private func cardCreationEditor(_ index: Int) -> some View {
        CardCreationSettingsEditor(draft: $draft, cardSetupID: cardSetupID, isForm: false, sampleItem: sampleItem)
    }

    private func availabilityEditor(_ index: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(CardSetupEditorAccessibilityLabel.availabilityRule, isOn: availabilityEnabledBinding(index))
                .neoAnkiTouchTarget()
                .focused($focusedTarget, equals: .availability(cardSetupID: cardSetupID))
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.availability)
            Text("Generate this Card setup only when its content is available.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if draft.cardSetups[index].availability != nil {
                AvailabilityRuleEditor(
                    rule: availabilityBinding(index),
                    fields: draft.sourceFields(for: draft.cardSetups[index]),
                    depth: 0
                )
                validationMessages(for: .availability(cardSetupID: cardSetupID))
            }
        }
    }

    private func learningRouteEditor(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(CardSetupEditorAccessibilityLabel.learningRoute).font(.subheadline.weight(.semibold))
                    Spacer()
                    recommendationButton(setup)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(CardSetupEditorAccessibilityLabel.learningRoute).font(.subheadline.weight(.semibold))
                    recommendationButton(setup)
                }
            }
            Picker("Input", selection: skillBinding(index, \.input)) {
                ForEach(Modality.allCases, id: \.self) { Text($0.editorDisplayName).tag($0) }
            }
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
            Picker("Output", selection: skillBinding(index, \.output)) {
                ForEach(Modality.allCases, id: \.self) { Text($0.editorDisplayName).tag($0) }
            }
            .disabled(setup.interaction == .audioSubmission)
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
            Picker("Operation", selection: skillBinding(index, \.operation)) {
                ForEach(NeoAnkiCore.Operation.allCases, id: \.self) {
                    Text($0.editorDisplayName).tag($0)
                }
            }
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
            Text("Using the recommendation changes only Input, Output, and Operation. Your selected Layout stays unchanged.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.learningRoute)
    }

    @ViewBuilder
    private func recommendationButton(_ setup: CardSetupDraft) -> some View {
        if CardSetupEditorAdvancedPolicy.showsRecommendedRoute(for: setup) {
            Button("Use recommended route") { apply(.useRecommendation) }
                .accessibilityHint("Updates the Learning route without changing Layout")
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
        }
    }

    @ViewBuilder
    private func validationMessages(for target: ItemTypeStudioValidationTarget) -> some View {
        ForEach(draft.validationIssues.filter { $0.target == target }) { issue in
            Label(issue.message, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.red)
                .accessibilityLabel("Error: \(issue.message)")
        }
    }

    private func interactionBinding(_ setupIndex: Int) -> Binding<Interaction> {
        let setup = draft.cardSetups[setupIndex]
        return Binding(
            get: {
                draft.cardSetups.first(where: { $0.id == setup.id })?.interaction
                    ?? setup.interaction
            },
            set: { interaction in
                guard let current = draft.cardSetups.first(where: { $0.id == setup.id }) else {
                    return
                }
                if CardSetupAnswerMethodPolicy.requiresAudioAnswerRemovalConfirmation(
                    choosing: interaction,
                    current: current
                ) {
                    pendingAudioSubmission = true
                    return
                }
                apply(.setInteraction(interaction, confirmAudioAnswerRemoval: false))
            }
        )
    }

    private func availabilityEnabledBinding(_ index: Int) -> Binding<Bool> {
        let setup = draft.cardSetups[index]
        return Binding(
            get: {
                draft.cardSetups.first(where: { $0.id == setup.id })?.availability != nil
            },
            set: { enabled in
                guard draft.cardSetups.contains(where: { $0.id == setup.id }) else { return }
                apply(.setAvailability(
                    enabled ? .fieldPresent(draft.fields.first?.id) : nil
                ))
            }
        )
    }

    private func availabilityBinding(_ index: Int) -> Binding<CardSetupAvailabilityDraft> {
        let setup = draft.cardSetups[index]
        return CardSetupEditorBindingFactory.availability(
            draft: $draft,
            cardSetupID: setup.id,
            fallback: setup.availability ?? .fieldPresent(nil)
        )
    }

    private func setupBinding<Value: Sendable>(
        _ index: Int,
        _ keyPath: WritableKeyPath<CardSetupDraft, Value>
    ) -> Binding<Value> {
        let setup = draft.cardSetups[index]
        return CardSetupEditorBindingFactory.setupValue(
            draft: $draft,
            cardSetupID: setup.id,
            keyPath: keyPath,
            fallback: setup[keyPath: keyPath]
        )
    }

    private func componentBinding<Value: Sendable>(
        _ componentIndex: Int,
        _ setupIndex: Int,
        _ keyPath: WritableKeyPath<CardSetupComponentDraft, Value>
    ) -> Binding<Value> {
        let component = draft.cardSetups[setupIndex].components[componentIndex]
        return CardSetupEditorBindingFactory.componentValue(
            draft: $draft,
            cardSetupID: cardSetupID,
            componentID: component.id,
            keyPath: keyPath,
            fallback: component[keyPath: keyPath]
        )
    }

    private func revealBinding(_ componentID: UUID, setupIndex: Int) -> Binding<RevealMode> {
        let fallback = draft.cardSetups[setupIndex].components
            .first(where: { $0.id == componentID })?.reveal ?? .hiddenUntilAnswer
        return CardSetupEditorBindingFactory.reveal(
            draft: $draft,
            cardSetupID: cardSetupID,
            componentID: componentID,
            fallback: fallback
        )
    }

    private func skillBinding<Value: Sendable>(
        _ setupIndex: Int,
        _ keyPath: WritableKeyPath<Skill, Value>
    ) -> Binding<Value> {
        let setup = draft.cardSetups[setupIndex]
        let fallback = setup.learningRoute[keyPath: keyPath]
        let keyPath = SendableWritableKeyPath(value: keyPath)
        return Binding(
            get: {
                draft.cardSetups.first(where: { $0.id == setup.id })?
                    .learningRoute[keyPath: keyPath.value] ?? fallback
            },
            set: { value in
                guard let index = draft.cardSetups.firstIndex(where: { $0.id == setup.id }) else {
                    return
                }
                draft.cardSetups[index].learningRoute[keyPath: keyPath.value] = value
            }
        )
    }

    private func fixedTextBinding(_ componentIndex: Int, setupIndex: Int) -> Binding<String> {
        let component = draft.cardSetups[setupIndex].components[componentIndex]
        let fallback: String
        if case let .fixedText(value) = component.source {
            fallback = value
        } else {
            fallback = ""
        }
        return CardSetupEditorBindingFactory.fixedText(
            draft: $draft,
            cardSetupID: cardSetupID,
            componentID: component.id,
            fallback: fallback
        )
    }

    private func apply(
        source: CardSetupComponentSourceDraft,
        request: CardSetupSourceRequest,
        setupIndex: Int
    ) {
        guard draft.cardSetups.indices.contains(setupIndex),
              draft.cardSetups[setupIndex].id == cardSetupID else { return }
        if let componentID = request.componentID,
           draft.cardSetups[setupIndex].components.contains(where: { $0.id == componentID }) {
            apply(.changeSource(componentID: componentID, source: source))
        } else {
            let existingIDs = Set(draft.cardSetups[setupIndex].components.map(\.id))
            if apply(.addComponent(source: source, hole: request.hole)),
               let added = draft.cardSetups[setupIndex].components.first(where: {
                   !existingIDs.contains($0.id)
               }) {
                if let anchor = request.insertAfter {
                    apply(.moveCanvasComponent(added.id, relativeTo: anchor, before: false))
                }
                selectedComponentID = added.id
                if request.hole == .answer { studioSetRevealed(true) }
                if case .fixedText = source { showsSelectedEditor = true }
            }
        }
    }

    private func duplicateComponent(_ componentID: UUID, setupIndex: Int) {
        guard draft.cardSetups.indices.contains(setupIndex) else { return }
        let existingIDs = Set(draft.cardSetups[setupIndex].components.map(\.id))
        guard apply(.duplicateComponent(componentID)),
              let duplicate = draft.cardSetups[setupIndex].components.first(where: {
                  !existingIDs.contains($0.id)
              })
        else { return }
        selectedComponentID = duplicate.id
    }

    @discardableResult
    private func apply(_ action: CardSetupEditorAction) -> Bool {
        CardSetupEditorReducer.apply(action, to: &draft, cardSetupID: cardSetupID)
    }

    private var currentSourceFields: [ItemTypeFieldDraft] {
        guard let setupIndex else { return draft.fields }
        return draft.sourceFields(for: draft.cardSetups[setupIndex])
    }

    private func sourceLabel(_ source: CardSetupComponentSourceDraft) -> String {
        CardSetupEditorAccessibilityLabel.sourceName(source, fields: currentSourceFields)
    }

    private var listNamesByFieldID: [UUID: String] {
        Dictionary(draft.lists.flatMap { list in
            list.columns.map { ($0.id, list.name) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private var hasUnusedLists: Bool {
        guard let setupIndex else { return false }
        let selected = Set(draft.cardSetups[setupIndex].cardCreation?.listIDs ?? [])
        return draft.lists.contains { !selected.contains($0.id) }
    }

    private func sourceFields(for request: CardSetupSourceRequest) -> [ItemTypeFieldDraft] {
        guard request.hole == .media else { return currentSourceFields }
        return currentSourceFields.filter { [.image, .imageOcclusion, .gif, .video].contains($0.type) }
    }

    private func mediaKind(for source: CardSetupComponentSourceDraft) -> MediaKind? {
        CardSetupEditorReducer.mediaKind(for: source, fields: currentSourceFields)
    }

    private func fieldType(for source: CardSetupComponentSourceDraft) -> FieldType? {
        CardSetupEditorReducer.fieldType(for: source, fields: currentSourceFields)
    }

    private func previewSymbol(for componentID: UUID, setupIndex: Int) -> String {
        guard let component = draft.cardSetups[setupIndex].components.first(where: { $0.id == componentID }) else {
            return "square.dashed"
        }
        if case .fixedText = component.source { return "text.quote" }
        switch mediaKind(for: component.source) {
        case .audio: return "waveform"
        case .image, .gif: return "photo"
        case .video: return "video"
        case nil: return "text.alignleft"
        }
    }

    private func previewAccessibilityLabel(
        _ component: ResolvedTemplateComponent,
        rendering: CardSetupEditorPreviewRendering
    ) -> String {
        let value = component.value.editorPreviewText
        switch rendering {
        case .content: return value
        case .blurred: return "\(value), blurred until answer"
        case .concealed: return "\(value), concealed until answer"
        }
    }
}

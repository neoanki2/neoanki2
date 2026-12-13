import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Platform shells choose a stacked form, a canvas workspace, or focused mobile pages.
public enum CardSetupEditorPresentation: Equatable, Sendable {
    case stacked
    case workspace
    case mobile
}

private enum MobileCardSetupValidationRoute: Hashable, Identifiable {
    case layout, recipe, content, availability, learningRoute, additional
    case hole(CardWireframeHole)
    var id: Self { self }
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

    private var mobilePage: MobileCardSetupValidationRoute?
    @State private var mobileValidationRoute: MobileCardSetupValidationRoute?
    @State private var isAnswerRevealed = false
    @State private var showsAdvanced = CardSetupEditorAdvancedPolicy.startsExpanded
    @State private var showsAdditionalContent = false
    @State private var pendingAudioSubmission = false
    @State private var sourceRequest: CardSetupSourceRequest?
    @State private var selectedComponentID: UUID?
    @State private var isInspectorPresented = false
    @State private var workspaceUsesInspectorSheet = false
    @FocusState private var focusedTarget: ItemTypeStudioValidationTarget?

    public init(
        draft: Binding<ItemTypeStudioDraft>,
        cardSetupID: UUID,
        validationFocus: Binding<ItemTypeStudioValidationTarget?> = .constant(nil),
        validationMessage: Binding<String?> = .constant(nil),
        auditSection: CardSetupEditorAuditSection? = nil,
        presentation: CardSetupEditorPresentation = .stacked
    ) {
        _draft = draft
        self.cardSetupID = cardSetupID
        _validationFocus = validationFocus
        _validationMessage = validationMessage
        self.auditSection = auditSection
        self.presentation = presentation
    }

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    public var body: some View {
        Group {
            if let setupIndex {
                Group {
                    if presentation == .workspace, auditSection == nil {
                        workspaceEditor(setupIndex)
                    } else if presentation == .mobile, auditSection == nil {
                        if let mobilePage { mobilePageContent(mobilePage, index: setupIndex) }
                        else { mobileEditor(setupIndex) }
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
                .sheet(item: canvasSourceRequest) { request in
                    CardSetupSourcePicker(
                        fields: sourceFields(for: request),
                        allowsFixedText: request.hole != .media,
                        componentID: request.componentID,
                        hole: request.hole
                    ) { source in
                        apply(source: source, request: request, setupIndex: setupIndex)
                    }
                }
                .sheet(isPresented: $isInspectorPresented) {
                    workspaceInspectorSheet(setupIndex)
                }
                .confirmationDialog(
                    "Remove the expected answer?",
                    isPresented: rootAudioSubmissionConfirmation,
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
            // Focus reported by a mounted mobile control is already local.
            // Only an external validation request should push a destination.
            if presentation != .mobile || target != focusedTarget { applyValidationFocus(target) }
        }
        .onChange(of: focusedTarget) { _, target in validationFocus = target }
        .onChange(of: cardSetupID) { _, _ in
            selectedComponentID = nil
            isAnswerRevealed = false
            isInspectorPresented = false
        }
        .onChange(of: selectedSetupComponentIDs) { _, ids in
            if let selectedComponentID, !ids.contains(selectedComponentID) {
                self.selectedComponentID = nil
            }
        }
    }

    private var selectedSetupComponentIDs: [UUID] {
        guard let setupIndex else { return [] }
        return draft.cardSetups[setupIndex].components.map(\.id)
    }

    private var canvasSourceRequest: Binding<CardSetupSourceRequest?> {
        Binding(
            get: { isInspectorPresented ? nil : sourceRequest },
            set: { sourceRequest = $0 }
        )
    }

    private var rootAudioSubmissionConfirmation: Binding<Bool> {
        Binding(
            get: { pendingAudioSubmission && !isInspectorPresented },
            set: { isPresented in
                if !isPresented { pendingAudioSubmission = false }
            }
        )
    }

    @ViewBuilder
    private func workspaceEditor(_ setupIndex: Int) -> some View {
        GeometryReader { geometry in
            let usesSheet = geometry.size.width
                < CardSetupEditorLayoutMetrics.workspaceInspectorThreshold

            HStack(spacing: 0) {
                workspaceCanvas(setupIndex, showsInspectorButton: usesSheet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !usesSheet {
                    Divider()
                    workspaceInspector(setupIndex)
                        .frame(width: 320)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onAppear { workspaceUsesInspectorSheet = usesSheet }
            .onChange(of: usesSheet) { _, newValue in
                workspaceUsesInspectorSheet = newValue
                if !newValue { isInspectorPresented = false }
            }
        }
    }

    private func workspaceCanvas(
        _ setupIndex: Int,
        showsInspectorButton: Bool
    ) -> some View {
        let setup = draft.cardSetups[setupIndex]
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(setup.name.isEmpty ? "Untitled Card setup" : setup.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Card canvas")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.canvas)
                }
                Spacer(minLength: 8)
                workspaceAddContentMenu(setup)
                workspaceLayoutMenu(setup)
                answerVisibilityButton
                if showsInspectorButton {
                    Button("Inspector", systemImage: "sidebar.right") {
                        isInspectorPresented = true
                    }
                    .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
                    .accessibilityHint("Opens setup and selected-content controls")
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.inspectorButton)
                }
            }

            CardWireframeView(
                layout: setup.layout,
                components: projection.resolvedComponents,
                isAnswerRevealed: isAnswerRevealed,
                emptyHoleView: { hole in
                    AnyView(emptyHole(hole, setupIndex: setupIndex))
                }
            ) { component, hole in
                previewComponent(
                    component,
                    hole: hole,
                    setupIndex: setupIndex,
                    rendering: projection.previewRendering(
                        for: component,
                        isAnswerRevealed: isAnswerRevealed
                    )
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)
            .background(.quaternary.opacity(0.24), in: RoundedRectangle(cornerRadius: 20))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Card canvas")
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.auditPreview)
        }
        .padding(16)
    }

    private func workspaceLayoutMenu(_ setup: CardSetupDraft) -> some View {
        Menu {
            ForEach(CardLayoutID.allCases, id: \.self) { layout in
                Button {
                    apply(.chooseLayout(layout))
                } label: {
                    Label(
                        layout.displayName,
                        systemImage: setup.layout == layout ? "checkmark" : "rectangle"
                    )
                }
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.layout(layout))
            }
        } label: {
            Label(setup.layout.displayName, systemImage: "rectangle.3.group")
                .accessibilityIdentifier(ItemTypeStudioAccessibilityID.layoutPicker)
        }
        .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
        .focused($focusedTarget, equals: .layout(cardSetupID: cardSetupID))
        .accessibilityLabel("Layout, \(setup.layout.displayName)")
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.layoutPicker)
    }

    private func workspaceAddContentMenu(_ setup: CardSetupDraft) -> some View {
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        return Menu("Add content", systemImage: "plus") {
            ForEach(descriptor.accessibilityHoles) { holeDescriptor in
                Button(holeDescriptor.hole.displayName) {
                    sourceRequest = .init(componentID: nil, hole: holeDescriptor.hole)
                }
            }
        }
        .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.addContent)
    }

    private var answerVisibilityButton: some View {
        Button(
            isAnswerRevealed ? "Hide Answer" : "Show Answer",
            systemImage: isAnswerRevealed ? "eye.slash" : "eye"
        ) {
            if reduceMotion {
                isAnswerRevealed.toggle()
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { isAnswerRevealed.toggle() }
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.showAnswer)
        .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
    }

    private func workspaceInspector(
        _ setupIndex: Int,
        showsTitle: Bool = true
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if showsTitle {
                    Text("Inspector")
                        .font(.headline)
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.inspector)
                }
                identitySection(setupIndex)
                recipeSection(setupIndex)
                selectedContentSection(setupIndex)
                advancedSection(setupIndex)
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Card setup inspector")
    }

    private func workspaceInspectorSheet(_ setupIndex: Int) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Inspector")
                    .font(.headline)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.inspector)
                Spacer()
                Button("Done") { isInspectorPresented = false }
                    .keyboardShortcut(.defaultAction)
                    .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.inspectorDone)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            if let validationMessage {
                Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.red.opacity(0.12))
                    .accessibilityLabel("Error, \(validationMessage)")
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.validationSummary)
                Divider()
            }
            workspaceInspector(setupIndex, showsTitle: false)
        }
        .frame(
            minWidth: CardSetupEditorLayoutMetrics.macSourcePickerMinimumDimension,
            minHeight: 520
        )
        .sheet(item: $sourceRequest) { request in
            CardSetupSourcePicker(
                fields: sourceFields(for: request),
                allowsFixedText: request.hole != .media,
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
    }

    @ViewBuilder
    private func selectedContentSection(_ setupIndex: Int) -> some View {
        let setup = draft.cardSetups[setupIndex]
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        if let selectedComponentID,
           let componentIndex = setup.components.firstIndex(where: {
               $0.id == selectedComponentID
           }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Selected content").font(.headline)
                    Spacer()
                    Button("Duplicate", systemImage: "plus.square.on.square") {
                        duplicateComponent(selectedComponentID, setupIndex: setupIndex)
                    }
                    .labelStyle(.iconOnly)
                    .frame(
                        minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                        minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                    )
                    .accessibilityLabel("Duplicate selected content")
                }
                if projection.isAdditional(selectedComponentID) {
                    additionalContentRow(
                        componentIndex,
                        setupIndex: setupIndex,
                        descriptor: descriptor
                    )
                    Text("Legacy placement stays unchanged until you move it into a named hole.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    componentEditorRow(
                        componentIndex,
                        setupIndex: setupIndex,
                        descriptor: descriptor
                    )
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Selected content").font(.headline)
                Label("Select content on the card to edit it here.", systemImage: "cursorarrow.click")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
        if presentation == .mobile, mobilePage == nil {
            switch target {
            case .layout: mobileValidationRoute = .layout
            case .recipe: mobileValidationRoute = .recipe
            case let .component(_, componentID):
                if projection.isAdditional(componentID) {
                    mobileValidationRoute = .additional
                } else if let component = setup.components.first(where: { $0.id == componentID }) {
                    mobileValidationRoute = .hole(CardWireframeDescriptor.descriptor(for: setup.layout).hole(for: component.region))
                }
            case .availability: mobileValidationRoute = .availability
            default: mobileValidationRoute = nil
            }
        }
        let needsMobileMount = presentation == .mobile && mobilePage == nil && mobileValidationRoute != nil
        let needsInspectorMount = presentation == .workspace
            && workspaceUsesInspectorSheet
            && targetUsesWorkspaceInspector(target)
        if needsInspectorMount { isInspectorPresented = true }

        guard disclosures.showsAdvanced
                || disclosures.showsAdditionalContent
                || needsInspectorMount
                || needsMobileMount
        else {
            focusedTarget = target
            return
        }
        // Give DisclosureGroup one render pass to mount the requested control;
        // focus then performs the ScrollView's normal reveal behavior.
        Task { @MainActor in
            await Task.yield()
            if needsInspectorMount || needsMobileMount { await Task.yield() }
            guard validationFocus == requestedTarget else { return }
            focusedTarget = target
        }
    }

    private func targetUsesWorkspaceInspector(
        _ target: ItemTypeStudioValidationTarget
    ) -> Bool {
        switch target {
        case .layout, .itemTypeName, .field:
            return false
        case .cardSetup, .availability, .answerMethod, .recipe, .component:
            return true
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

    private func mobileEditor(_ index: Int) -> some View {
        Form {
            Section { previewSection(index) }
            Section("Card Setup") {
                TextField("Name", text: setupBinding(index, \.name))
                    .focused($focusedTarget, equals: .cardSetup(cardSetupID))
                    .accessibilityLabel("Card setup name")
                    .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupName)
                NavigationLink {
                    focusedMobileEditor(.layout)
                } label: { LabeledContent("Layout", value: draft.cardSetups[index].layout.displayName) }
                promptAndResponse(index)
            }
            Section("Content") {
                NavigationLink("Question & Answer") {
                    focusedMobileEditor(.recipe)
                }
                NavigationLink("Edit Content") {
                    focusedMobileEditor(.content)
                }
            }
            Section("Create cards from") { cardCreationEditor(index) }
            Section("Rules") {
                NavigationLink("Availability") {
                    focusedMobileEditor(.availability)
                }
                NavigationLink("Learning Route") {
                    focusedMobileEditor(.learningRoute)
                }
            }
            if !draft.validationIssues.isEmpty {
                Section("Needs Attention") {
                    ForEach(draft.validationIssues) { issue in
                        Label(issue.message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
            }
        }
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.cardSetupEditor)
        .navigationDestination(item: $mobileValidationRoute) { route in
            focusedMobileEditor(route)
        }
    }

    private func focusedMobileEditor(_ page: MobileCardSetupValidationRoute) -> Self {
        var editor = Self(draft: $draft, cardSetupID: cardSetupID,
                          validationFocus: .constant(validationFocus),
                          validationMessage: $validationMessage, presentation: .mobile)
        editor.mobilePage = page
        return editor
    }

    @ViewBuilder
    private func mobilePageContent(_ page: MobileCardSetupValidationRoute, index: Int) -> some View {
        switch page {
        case .layout: ScrollView { layoutSection(index).padding(16) }.navigationTitle("Layout")
        case .recipe: ScrollView { recipeSection(index).padding(16) }.navigationTitle("Question & Answer")
        case .content: mobileContentOverview(index)
        case let .hole(hole):
            ScrollView { namedHoleContent(hole, index: index).padding(16) }
                .buttonStyle(.borderless)
                .navigationTitle(hole.displayName)
        case .additional:
            ScrollView {
                let setup = draft.cardSetups[index]
                let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
                let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
                VStack(alignment: .leading, spacing: 16) {
                    Text("Legacy placement stays unchanged until you explicitly move it into a named hole.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    ForEach(setup.components.indices.filter { projection.isAdditional(setup.components[$0].id) }, id: \.self) {
                        additionalContentRow($0, setupIndex: index, descriptor: descriptor)
                    }
                }.padding(16)
            }.buttonStyle(.borderless).navigationTitle("Additional Content")
        case .availability: Form { availabilityEditor(index).buttonStyle(.borderless) }.navigationTitle("Availability")
        case .learningRoute: Form { learningRouteEditor(index) }.navigationTitle("Learning Route")
        }
    }

    private func mobileContentOverview(_ index: Int) -> some View {
        let setup = draft.cardSetups[index]
        let descriptor = CardWireframeDescriptor.descriptor(for: setup.layout)
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        return List {
            Section("Named Content") {
                ForEach(descriptor.accessibilityHoles) { hole in
                    let sources = setup.components.filter {
                        descriptor.hole(for: $0.region) == hole.hole && !projection.isAdditional($0.id)
                    }.map { sourceLabel($0.source) }
                    NavigationLink {
                        focusedMobileEditor(.hole(hole.hole))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hole.hole.displayName)
                            Text(sources.isEmpty ? "No content" : sources.joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
            }
            if !projection.additionalComponentIDs.isEmpty {
                Section {
                    NavigationLink("Additional content") { focusedMobileEditor(.additional) }
                        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.additionalContent)
                }
            }
        }.navigationTitle("Content")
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
        let foreground: Color = usesIncreasedContrast
            ? (colorScheme == .dark ? .black : .white)
            : .primary
        let background: Color = usesIncreasedContrast
            ? (colorScheme == .dark ? .white : .black)
            : Color.accentColor.opacity(0.12)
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
            if presentation == .workspace {
                selectedComponentID = component.id
                if workspaceUsesInspectorSheet { isInspectorPresented = true }
            } else {
                sourceRequest = .init(componentID: component.id, hole: hole)
            }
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

    @ViewBuilder
    private func cardCreationEditor(_ index: Int) -> some View {
        let binding = setupBinding(index, \.cardCreation)
        let creation = binding.wrappedValue ?? CardCreation()
        let setup = draft.cardSetups[index]
        LabeledContent("Source", value: creation.listIDs.isEmpty ? "Item" : creation.listIDs.count == 1 ? "One card per row" : "One card per combination")
        Menu("Select Lists") {
            Button("Item") { var next = creation; next.listIDs = []; next.checkedFieldIDs = nil; binding.wrappedValue = next }
            ForEach(draft.lists) { list in
                Toggle(list.name, isOn: Binding(
                    get: { binding.wrappedValue?.listIDs.contains(list.id) == true },
                    set: { selected in
                        var next = binding.wrappedValue ?? CardCreation()
                        if selected { next.listIDs.append(list.id) }
                        else {
                            next.listIDs.removeAll { $0 == list.id }
                            next.checkedFieldIDs?.removeAll { id in list.columns.contains { $0.id == id } }
                        }
                        binding.wrappedValue = next
                    }
                ))
            }
        }
        .disabled(draft.lists.isEmpty)
        if !creation.listIDs.isEmpty {
            Text(draft.lists.filter { creation.listIDs.contains($0.id) }.map(\.name).joined(separator: ", "))
                .foregroundStyle(.secondary)
        }
        let checkboxes = draft.sourceFields(for: setup).filter { $0.type == .checkbox }
        if !checkboxes.isEmpty {
            Menu("Filters") {
                ForEach(checkboxes) { field in
                    Toggle(field.name, isOn: Binding(
                        get: { binding.wrappedValue?.checkedFieldIDs?.contains(field.id) == true },
                        set: { selected in
                            var next = binding.wrappedValue ?? CardCreation()
                            var ids = next.checkedFieldIDs ?? []
                            if selected { ids.append(field.id) } else { ids.removeAll { $0 == field.id } }
                            next.checkedFieldIDs = ids.isEmpty ? nil : ids
                            binding.wrappedValue = next
                        }
                    ))
                }
            }
        }
        Toggle("Start new cards suspended", isOn: Binding(
            get: { binding.wrappedValue?.startSuspended ?? false },
            set: { suspended in
                var next = binding.wrappedValue ?? CardCreation()
                next.startSuspended = suspended
                binding.wrappedValue = next
            }
        ))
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
                selectedComponentID = added.id
                if presentation == .workspace && workspaceUsesInspectorSheet {
                    Task { @MainActor in
                        await Task.yield()
                        isInspectorPresented = true
                    }
                }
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

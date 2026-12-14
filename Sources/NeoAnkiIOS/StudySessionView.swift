import AVFoundation
import AVKit
import ImageIO
import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import SwiftUI

#if os(iOS)
struct StudySessionView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride
    @AppStorage(StudyPreferences.usesPassFailGrades) private var usesPassFailGrades = false
    @Bindable var session: StudyFeatureModel
    @Bindable var model: MobileAppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var recordingActivityID = UUID()
    @State private var footerWidth: CGFloat = 0
    @State private var showsFullContent = false
    @State private var isEditing = false
    @State private var loadedItem: (item: Item, itemType: ItemType)?
    @State private var recorder = StudyRecordingController()
    @State private var confirmsDeleteDraft = false
    @AccessibilityFocusState private var answerFocused: Bool
    @FocusState private var typedAnswerFocused: Bool

    var body: some View {
        sessionContent
        .preparingStudyAudio(current: session.currentCard, next: session.nextQueuedCard,
                             store: session.mediaStore, enabled: scenePhase == .active && !isEditing && !showsFullContent)
        .environment(\.learningTimeActivity, LearningTimeMediaActivity { id, active in
            session.learningTime.setMediaActivity(sourceID: id, isActive: active)
        })
        .onAppear {
            session.learningTime.setActive(scenePhase == .active)
            session.learningTime.setVisible(true)
        }
        .onDisappear { session.learningTime.setVisible(false) }
        .onChange(of: isEditing) { _, value in session.learningTime.setEditing(value) }
        .task(id: isEditing ? nil : session.promptRefreshRevision) {
            if !isEditing { await session.observeCurrentPromptChanges() }
        }
        .onChange(of: recorder.isRecording || recorder.isPlaying) { _, value in
            session.learningTime.setMediaActivity(sourceID: recordingActivityID, isActive: value)
        }
        .onChange(of: session.currentCard?.id) { _, _ in recorder.reset() }
        .simultaneousGesture(TapGesture().onEnded { session.learningTime.interaction() })
        .simultaneousGesture(DragGesture(minimumDistance: 1).onChanged { _ in session.learningTime.interaction() })
    }

    private var sessionContent: some View {
        NavigationStack {
            Group {
                if session.didFailToLoad || session.dueCheckError != nil {
                    ContentUnavailableView {
                        Label(
                            session.didFailToLoad ? "Could Not Start Session" : "Could Not Check Due Cards",
                            systemImage: "exclamationmark.triangle"
                        )
                    } description: {
                        Text(session.dueCheckError?.message ?? session.error?.message ?? "Your library could not be loaded. Try again.")
                    } actions: {
                        Button("Try Again") { Task { await session.retryLoadingCards() } }
                    }
                } else if session.isLoading || (session.isExtraStudy && session.isPreparingQueue) {
                    ProgressView(session.isExtraStudy ? "Loading extra cards…" : "Preparing study session…")
                } else if session.isComplete {
                    completedSession
                } else if let lesson = session.currentLesson {
                    StudyLessonReader(load: { try await session.loadLesson(lesson.id) },
                        canContinue: !session.isCompletingLesson && !session.isPreparingQueue && !session.isGrading,
                        onContinue: { Task { await session.completeLesson(lesson.id) } }
                    ) { value in
                        MobileContentValueView(value: value, mediaStore: session.mediaStore, mediaBehavior: .playOnTap)
                            .font(.body)
                    }
                    .id(lesson.id)
                } else if let card = session.currentCard {
                    studyCard(card)
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if chrome.showsEndButton {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("End") {
                            recorder.reset()
                            dismiss()
                        }
                        .disabled(session.isGrading || session.isCompletingSubmission || session.isCompletingLesson || session.isPreparingQueue)
                        .accessibilityIdentifier("endStudySession")
                    }
                }
                if chrome.showsCardToolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Undo", systemImage: "arrow.uturn.backward") { Task { await session.undoLastGrade() } }.disabled(!session.canUndo)
                        Menu("More", systemImage: "ellipsis.circle") {
                            Button("Skip", systemImage: "forward") { skipCurrentCard() }
                                .disabled(!session.canSkip)
                                .accessibilityHint("Moves this card to the end without grading it")
                                .accessibilityIdentifier("skipStudyCard")
                            Button("Read Full Card", systemImage: "doc.text") { showsFullContent = true }
                            Button("Edit Current Item", systemImage: "pencil") { Task { await openEditor() } }
                            Menu("Grade Help", systemImage: "questionmark.circle") {
                                ForEach(gradingMode.choices, id: \.rating) { choice in
                                    Text("\(choice.title) — \(choice.guidance)")
                                }
                            }
                        }
                        .disabled(session.isGrading || session.isCompletingSubmission || session.isPreparingQueue)
                    }
                }
            }
            .alert("Could Not Save", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(session.error?.message ?? "Please try again.")
            }
        }

        .tint(SharedDesignSystem.mobileTint(for: colorScheme))
        .interactiveDismissDisabled(session.isGrading || session.isCompletingSubmission || session.isCompletingLesson)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.resumeReviewTiming()
            } else {
                session.pauseReviewTiming()
            }
        }
        .confirmationDialog("Delete this audio draft?", isPresented: $confirmsDeleteDraft) {
            Button("Delete Draft", role: .destructive) { recorder.reset() }
            Button("Keep Draft", role: .cancel) {}
        } message: {
            Text("This recording has not been saved and cannot be recovered.")
        }
        .sheet(isPresented: $showsFullContent) {
            NavigationStack {
                ScrollView {
                    if let card = session.currentCard {
                        if let exercise = card.standaloneStudyExercise {
                            StudyExerciseCard(card: card, exercise: exercise, model: session, showsControls: false)
                        } else {
                            MobileStudyCompositionView(template: card.template, item: card.studyItem,
                                mediaStore: session.mediaStore, isAnswerRevealed: session.isAnswerRevealed,
                                occlusionGroup: card.card.occlusionGroup, clozeGroup: card.card.clozeGroup,
                                response: session.reviewResponse, evaluation: session.answerEvaluation,
                                inlineAnswer: session.isAnswerRevealed ? card.inlineStudyAnswer : nil)
                                .id(card.id)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(24)
                        }
                    }
                }
                .navigationTitle("Full Card").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsFullContent = false } } }
            }
        }
        .sheet(isPresented: $isEditing) {
            if let loadedItem {
                if let context = GeneratedDeckEditorContext(item: loadedItem.item, itemType: loadedItem.itemType,
                    deckName: model.decks.first(where: { $0.id == loadedItem.item.deckID })?.name) {
                    GeneratedDeckEditorView(editing: model.features.generatedDeckEditing, context: context,
                        onSaved: {
                            isEditing = false
                            Task {
                                await model.refresh()
                                self.loadedItem = try? await model.item(id: loadedItem.item.id)
                                await session.reloadCurrentItem()
                            }
                        }, onCancel: { isEditing = false })
                } else {
                    ItemEditMobileView(model: model, loaded: loadedItem) { updated in
                        self.loadedItem = updated
                        Task { await session.reloadCurrentItem() }
                    }
                }
            }
        }
        .onDisappear { recorder.reset() }
    }

    private var chrome: StudySessionPresentation {
        StudySessionPresentation(
            session: session,
            recording: .init(recorder, cardID: session.currentCard?.id),
            gradingMode: gradingMode
        )
    }

    private var navigationTitle: String { chrome.navigationTitle }

    private var completedSession: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "checkmark.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(chrome.completionTitle)
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                LearningTimeSaveStatusView()

                VStack(alignment: .leading, spacing: 8) {
                    if chrome.offersExtraStudy {
                        ExtraStudyAction(
                            revision: model.libraryRevision,
                            availability: { try await session.extraStudyAvailability() },
                            prepare: { count in
                                let study = try await model.prepareExtraStudy(
                                    scope: session.sessionScope, title: session.title, limit: count
                                )
                                return { model.activeStudy = study }
                            }
                        )
                    }
                    Button {
                        model.showStatistics(scope: session.sessionScope, sessionID: session.learningTime.sessionID)
                        dismiss()
                    } label: {
                        Label("View Session Statistics", systemImage: "chart.bar.xaxis")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    if chrome.offersUndoLastGrade {
                        Button {
                            Task { await session.undoLastGrade() }
                        } label: {
                            Label("Undo Last Grade", systemImage: "arrow.uturn.backward")
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(!session.canUndo)
                        .accessibilityIdentifier("undoLastGrade")
                    }
                }
                .buttonStyle(.borderless)
            }
            .frame(maxWidth: 600, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(24)
        }
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: {
                Text("Done").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .neoAnkiMobilePrimaryActionTint()
            .frame(maxWidth: 600)
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(.bar)
        }
        .disabled(session.isGrading)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { session.error != nil },
            set: { if !$0 { session.dismissError() } }
        )
    }

    private func studyCard(_ card: DueCard) -> some View {
        AdaptiveStudyStage(
            layout: StudyStageGeometry.effectiveLayout(
                for: card.template,
                item: card.item
            ),
            showsFooter: chrome.showsFooter
        ) {
            Group {
                if let exercise = card.standaloneStudyExercise {
                    ScrollView {
                        StudyExerciseCard(card: card, exercise: exercise, model: session)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .accessibilityFocused($answerFocused)
                } else if chrome.fitsPrompt {
                    studyCardContents(card, fitPrompt: true)
                } else {
                    ScrollView {
                        studyCardContents(card, fitPrompt: false)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .playingAcademyCardAudio(
                card,
                answerRevealed: session.isAnswerRevealed,
                store: session.mediaStore,
                allowsAutoplay: scenePhase == .active && !isEditing && !showsFullContent
            )
            .id(card.id)
        } footer: {
            studyActions
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerWidth = $0 }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .animation(
            (reduceMotionOverride ?? systemReduceMotion) ? nil : .snappy(duration: 0.24),
            value: session.isAnswerRevealed
        )
        .onChange(of: session.isAnswerRevealed) { _, revealed in
            if revealed {
                typedAnswerFocused = false
                answerFocused = true
            } else {
                // A repair round can present the same card again.
                recorder.reset()
            }
        }
    }

    private func studyCardContents(_ card: DueCard, fitPrompt: Bool) -> some View {
        VStack(spacing: 24) {
            MobileStudyCompositionView(
                template: card.template, item: card.studyItem, mediaStore: session.mediaStore,
                isAnswerRevealed: session.isAnswerRevealed, occlusionGroup: card.card.occlusionGroup, clozeGroup: card.card.clozeGroup,
                response: session.reviewResponse, evaluation: session.answerEvaluation,
                inlineAnswer: session.isAnswerRevealed ? card.inlineStudyAnswer : nil
            )
            .fixedSize(horizontal: false, vertical: !fitPrompt)
            .frame(maxHeight: fitPrompt ? .infinity : nil)
            if !session.isAnswerRevealed {
                interaction(for: card)
            } else if session.answerEvaluation == .unavailable, let message = session.interactionMessage {
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
            if card.response == .record {
                practiceRecordingFeedback
            }
        }
        .frame(maxWidth: 600, maxHeight: fitPrompt ? .infinity : nil)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 24)
        .accessibilityFocused($answerFocused)
    }

    @ViewBuilder
    private var studyActions: some View {
        switch chrome.footer {
        case .audioSubmission(.saving):
            ProgressView("Saving response…")
                .frame(maxWidth: .infinity, minHeight: 44)
        case let .audioSubmission(step):
            // Recording controls live in the card; the footer saves the draft.
            if let card = session.currentCard {
                Button {
                    guard let draft = recorder.takeSubmissionDraft(cardID: card.id) else { return }
                    Task {
                        if await session.completeAudioSubmission(draft) { recorder.reset() }
                    }
                } label: {
                    Label("Save & Complete", systemImage: "checkmark.circle.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint()
                .controlSize(.large)
                .disabled(step != .save || session.isPreparingQueue)
                .accessibilityHint("Saves this recording locally and completes the card without grading it")
            }
        case .grades where chrome.isSavingReview:
            ProgressView("Saving review…")
                .frame(maxWidth: .infinity, minHeight: 44)
        case let .grades(choices):
            VStack(spacing: 8) {
                evaluationOverride
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: gradeColumnCount), spacing: 8) {
                    ForEach(choices, id: \.rating) { choice in
                        gradeButton(choice)
                    }
                }
            }
        case let .practiceRecording(step):
            recordingStudyActions(step)
                .disabled(session.isGrading || session.isCompletingSubmission)
        case let .primaryAction(title):
            Button {
                session.performPrimaryAction()
            } label: {
                Label(title, systemImage: "arrow.right.circle")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint()
            .controlSize(.large)
        case .exerciseOwnsControls, nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func recordingStudyActions(_ step: StudySessionPresentation.PracticeRecordingStep) -> some View {
        switch step {
        case .requestingPermission:
            ProgressView("Requesting microphone access…")
                .frame(maxWidth: .infinity, minHeight: 44)
        case .stop:
            recordingAction("Stop Recording", systemImage: "stop.circle") { recorder.stop() }
        case .compare:
            recordingAction("Compare Recording", systemImage: "arrow.right.circle") {
                session.performPrimaryAction()
            }
        case .start:
            VStack(spacing: 4) {
                recordingAction("Record Answer", systemImage: "mic") {
                    Task { await recorder.start() }
                }
                Button {
                    session.revealAnswer()
                } label: {
                    Text("Reveal & Self-Grade")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func recordingAction(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .neoAnkiMobilePrimaryActionTint()
        .controlSize(.large)
    }

    @ViewBuilder
    private var practiceRecordingFeedback: some View {
        if recorder.isReadyForComparison {
            Button {
                recorder.togglePlayback()
            } label: {
                AudioPlaybackLabel(isPlaying: recorder.isPlaying, activeAction: .stop, playTitle: "Play My Recording")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
        }
        if let message = recorder.failureMessage {
            Text(message).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func interaction(for card: DueCard) -> some View {
        switch card.response {
        case .onYourOwn, .record:
            EmptyView()
        case .type:
            TextField("Type your answer", text: Binding(get: { session.typedAnswer }, set: { session.updateTypedAnswer($0) }), axis: .vertical)
                .focused($typedAnswerFocused)
                .autocorrectionDisabled(VocabularySet.supportsTypedResponse(card))
                .textInputAutocapitalization(VocabularySet.supportsTypedResponse(card) ? .never : nil)
                .textFieldStyle(.roundedBorder).submitLabel(.done).onSubmit { session.performPrimaryAction() }
                .frame(maxWidth: 520).accessibilityLabel("Typed answer")
        case .choose:
            StudyChoiceLayout(options: session.choiceOptions) { index, option, compact in
                let selected = session.selectedChoice == option
                Button { session.selectChoice(option) } label: {
                    if compact {
                        CompactStudyChoiceLabel(option, isSelected: selected)
                    } else {
                        HStack {
                            Text(option).multilineTextAlignment(.leading)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .accessibilityHidden(true)
                            }
                        }
                            .frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 12)
                    }
                }
                .studyChoiceButtonStyle(compact: compact, selected: selected)
                .accessibilityLabel(option)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("choiceOption\(index)")
            }
            .frame(maxWidth: 520)
        case .arrange:
            VStack(spacing: 8) {
                ForEach(Array(session.arrangedItems.enumerated()), id: \.offset) { index, value in
                    HStack {
                        Button { session.selectArrangementItem(at: index) } label: {
                            Text(value).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        Button { session.selectArrangementItem(at: index); session.moveSelectedArrangementItem(by: -1) } label: {
                            Image(systemName: "chevron.up").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Up").disabled(index == 0)
                        Button { session.selectArrangementItem(at: index); session.moveSelectedArrangementItem(by: 1) } label: {
                            Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Down").disabled(index == session.arrangedItems.count - 1)
                    }
                }
            }.frame(maxWidth: 560)
        case .audioSubmission:
            VStack(spacing: 12) {
                Label("Saved response", systemImage: "lock.fill")
                    .font(.headline)
                Text("This recording stays in your local library and is not synced to the cloud.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(recorder.durationText)
                    .font(.system(.title2, design: .monospaced).monospacedDigit())
                    .accessibilityLabel("Recording duration \(recorder.durationText)")

                if recorder.isRecording {
                    Button { recorder.stop() } label: { Label("Stop Recording", systemImage: "stop.circle.fill").frame(minHeight: 44) }
                        .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint().controlSize(.large)
                        .frame(minHeight: 44)
                } else if recorder.hasRecording {
                    Button { recorder.togglePlayback() } label: {
                        AudioPlaybackLabel(isPlaying: recorder.isPlaying, activeAction: .stop, playTitle: "Play Recording")
                            .frame(minHeight: 44)
                    }
                    Button {
                        Task { await recorder.start(persistentSubmission: true) }
                    } label: { Label("Record Again", systemImage: "arrow.counterclockwise").frame(minHeight: 44) }
                    Button(role: .destructive) { confirmsDeleteDraft = true } label: { Label("Delete Draft", systemImage: "trash").frame(minHeight: 44) }
                } else {
                    Button {
                        Task { await recorder.start(persistentSubmission: true) }
                    } label: { Label("Start Recording", systemImage: "mic.fill").frame(minHeight: 44) }
                    .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint().controlSize(.large)
                    .frame(minHeight: 44)
                }
                if let message = recorder.failureMessage {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(.red)
                }
            }
        }
        if let message = session.interactionMessage { Text(message).font(.subheadline).foregroundStyle(.secondary) }
    }

    private func openEditor() async {
        guard let itemID = session.currentCard?.item.id else { return }
        loadedItem = try? await model.item(id: itemID)
        isEditing = loadedItem != nil
    }

    private func skipCurrentCard() {
        recorder.reset()
        Task { await session.skip() }
    }

    private func gradeButton(_ choice: StudyGradeChoice) -> some View {
        Button {
            Task { await session.grade(choice.rating) }
        } label: {
            Text(choice.title).fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).stroke(.primary.opacity(0.45), lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(!session.canGrade)
        .accessibilityHint(choice.guidance)
    }

    private var gradingMode: StudyGradingMode {
        StudyGradingMode(usesPassFailGrades: usesPassFailGrades)
    }

    private var gradeContentSizeCategory: UIContentSizeCategory {
        switch dynamicTypeSize {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }

    @ViewBuilder
    private var evaluationOverride: some View {
        if session.canOverrideEvaluation {
            Button {
                session.acceptResponseAsCorrect()
            } label: {
                Label("I Was Right", systemImage: "checkmark.circle")
                    .frame(minHeight: 44)
            }
            .accessibilityHint("Accepts this response for this attempt only. You still choose the grade.")
            .accessibilityIdentifier("acceptResponseAsCorrect")
        } else if session.isEvaluationOverridden {
            HStack {
                Text("Accepted by you").font(.subheadline).foregroundStyle(.secondary)
                Button("Use Automatic Check") { session.restoreAutomaticEvaluation() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("restoreAutomaticEvaluation")
            }
        }
    }

    private var gradeColumnCount: Int {
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: gradeContentSizeCategory))
        let textWidth = gradingMode.choices.map {
            ($0.title as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 44
        // Measure the actual labels rather than scaling a guess.
        return StudyGradeGrid.columnCount(choiceCount: gradingMode.choices.count, widestLabelWidth: textWidth,
                                          footerWidth: footerWidth, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
}

struct MobileSideView: View {
    let side: Side
    let item: Item
    let mediaStore: MediaStore?
    let isAnswerRevealed: Bool

    var body: some View {
        VStack(spacing: 12) {
            ForEach(Array(SideContent.resolvedSlots(for: side, from: item).enumerated()), id: \.offset) { _, slot in
                MobileContentValueView(
                    value: slot.value,
                    mediaStore: mediaStore,
                    mediaBehavior: slot.presentation.media,
                    revealMode: slot.presentation.reveal,
                    isAnswerRevealed: isAnswerRevealed
                )
            }
        }
    }
}

struct MobileContentValueView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let value: ContentValue
    var mediaStore: MediaStore? = nil
    var mediaBehavior: MediaBehavior = .default
    var revealMode: RevealMode = .always
    var isAnswerRevealed = true
    var isStudyContent = false
    var occlusionGroup: Int? = nil
    var clozeGroup: Int? = nil
    var textStyle: UIFont.TextStyle = .body
    var textAlignment: TextAlignment = .leading

    private var visibility: SharedStudyContentVisibility {
        SharedStudyContentVisibilityPolicy.decision(
            for: value,
            revealMode: revealMode,
            isAnswerRevealed: isAnswerRevealed
        )
    }

    var body: some View {
        switch visibility.rendering {
        case .placeholder:
            Label(
                visibility.accessibilityLabel ?? "Content concealed until answer",
                systemImage: "eye.slash"
            )
                .font(.body)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    visibility.accessibilityLabel ?? "Content concealed until answer"
                )
        case .blurredMedia:
            contentBody
                .blur(radius: 12)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(visibility.accessibilityLabel ?? "Blurred media")
        case .content:
            contentBody
        }
    }

    @ViewBuilder
    private var contentBody: some View {
        switch value {
        case let .text(text, language):
            Text(LanguageMetadata.attributedString(text, language: language))
        case let .rich(spans):
            if spans.contains(where: { $0.ruby != nil }) {
                // Resolve the same system text role as the surrounding SwiftUI card.
                let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
                RubyText(spans, attributed: RichSpanTextEditor.attributed(spans, textStyle: textStyle, traits: traits),
                         alignment: textAlignment)
            } else {
                Text(RichSpanText.attributed(spans))
            }
        case let .number(number):
            Text(number, format: .number)
        case let .imageOcclusion(content):
            ImageOcclusionStudyView(content: content, mediaStore: mediaStore, group: content.displayGroup(cardGroup: occlusionGroup, allowsPreview: !isStudyContent && isAnswerRevealed), revealed: isAnswerRevealed)
        case let .studyExercise(exercise):
            Text(exercise.stimulus)
        case let .cloze(text, blanks):
            Text(SharedStudyClozePresentation.displayText(
                from: text,
                blanks: blanks,
                isAnswerRevealed: isAnswerRevealed,
                group: clozeGroup
            ))
        case let .media(reference):
            MobileResolvedMediaView(
                reference: reference,
                store: mediaStore,
                behavior: mediaBehavior,
                isAnswerRevealed: isAnswerRevealed
            )
        case let .checkbox(checked):
            Text(checked ? "Checked" : "Unchecked")
        case .rows, .empty:
            Text("No content")
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }
}

private struct MobileResolvedMediaView: View {
    let reference: MediaRef
    let store: MediaStore?
    let behavior: MediaBehavior
    let isAnswerRevealed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    @State private var audioURL: URL?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var waitingForFile = false
    @State private var loopObserver: NSObjectProtocol?

    private var description: String {
        ReviewMediaAccessibility.description(for: reference, isAnswerRevealed: isAnswerRevealed)
    }
    private struct LoadConfiguration: Equatable {
        let reference: MediaRef
        let behavior: MediaBehavior
        let reduceMotion: Bool
    }

    var body: some View {
        Group {
            if let image {
                imageContent(image).accessibilityLabel(description)
            } else if let audioURL {
                AudioClipView(url: audioURL, behavior: behavior, description: description)
            } else if let player {
                VideoPlayer(player: player).frame(minHeight: 220).accessibilityLabel(description)
            } else if waitingForFile {
                MissingMediaPlaceholder(reference: reference)
            } else if failed {
                Label("Media can’t be shown", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else {
                ProgressView().accessibilityLabel("Loading media")
            }
        }
        .trackingLearningTimePlayback(player)
        .task(id: LoadConfiguration(reference: reference, behavior: behavior, reduceMotion: reduceMotion)) { await load() }
        .onDisappear { reset() }
    }

    @ViewBuilder
    private func imageContent(_ image: UIImage) -> some View {
        if reference.kind == .gif {
            MobileAnimatedImage(image: image).scaledToFit().frame(maxHeight: 420)
        } else {
            Image(uiImage: image)
                .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 420)
        }
    }

    private func reset() {
        if let loopObserver { NotificationCenter.default.removeObserver(loopObserver) }
        loopObserver = nil
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        image = nil; audioURL = nil; failed = false; waitingForFile = false
    }

    private func load() async {
        reset()
        guard let store else { failed = true; return }
        do {
            let resolved = try await store.resolveSynchronized(reference) { @MainActor in
                if !Task.isCancelled { waitingForFile = true }
            }
            try Task.checkCancellation()
            failed = false; waitingForFile = false
            switch reference.kind {
            case .image, .gif:
                let loaded = UIImage(data: try Data(contentsOf: resolved, options: [.mappedIfSafe]))
                try Task.checkCancellation()
                image = loaded; failed = loaded == nil
            case .audio:
                audioURL = resolved
            case .video:
                let next = AVPlayer(url: resolved)
                player = next
                if !reduceMotion, behavior == .autoplay || behavior == .loop {
                    next.play()
                }
                if behavior == .loop {
                    loopObserver = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime, object: next.currentItem, queue: .main
                    ) { _ in next.seek(to: .zero); next.play() }
                }
            }
        } catch { if !Task.isCancelled { failed = true } }
    }
}

private struct MobileAnimatedImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.startAnimating()
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) { view.image = image; view.startAnimating() }
}
#endif

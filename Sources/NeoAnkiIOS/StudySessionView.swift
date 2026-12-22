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
                             store: session.mediaStore, enabled: scenePhase == .active && !isEditing && !showsFullContent,
                             playsSequentially: session.playsSequentialRevealAudio)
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
                        ContentValueView(value: value, presentation: Presentation(media: .playOnTap), mediaStore: session.mediaStore)
                            .font(.body)
                    }
                    .id(lesson.id)
                } else if let card = session.currentCard {
                    VStack(spacing: 0) {
                        if let progress = StudySessionPresentation.infiniteStudyHeader(for: session) {
                            InfiniteStudyProgressHeader(state: progress)
                        }
                        studyCard(card)
                    }
                } else if let until = session.waitingUntil {
                    InfiniteStudyWaitingView(until: until, onLeave: { dismiss() })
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
                                ForEach(gradingMode.choices(for: session.currentCard?.template), id: \.rating) { choice in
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
                                inlineAnswer: session.isAnswerRevealed ? card.inlineStudyAnswer : nil, itemType: card.itemType)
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

    /// The typed field to focus (raising the keyboard) as the card appears;
    /// nil while the editor, Read Full Card, an alert, or a confirmation is
    /// presented over the card, so the keyboard never takes input from it.
    private var typedResponseFocus: StudySessionPresentation.TypedResponseFocus? {
        chrome.typedResponseFocus(isCovered: isEditing || showsFullContent || session.error != nil || confirmsDeleteDraft)
    }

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
                if let feedback = session.practiceFeedback {
                    Text(feedback.message)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("studyPracticeFeedback")
                }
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
                            .environment(\.studyTypedResponseFocus, typedResponseFocus)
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
            .playingSequentialRevealAudio(
                card,
                enabled: session.playsSequentialRevealAudio(card),
                answerRevealed: session.isAnswerRevealed,
                store: session.mediaStore,
                allowsAutoplay: scenePhase == .active && !isEditing && !showsFullContent
            )
            .id(card.id)
        } footer: {
            studyActions
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { footerWidth = $0 }
                .padding(.horizontal, 16)
                // Compact, like a toolbar: 12 points above and below inside
                // the safe area. The panel's material extends through the
                // home-indicator strip, so the controls move down by half of
                // it to sit centered; with a keyboard up the padding is even.
                .studyFooterVerticalPadding(12)
        }
        // Over the stage, so the card, typed answer, keyboard, and grade
        // buttons keep their places.
        .overlay(alignment: .top) {
            StudyPracticeFeedbackBanner(feedback: session.practiceFeedback) { id in
                session.dismissPracticeFeedback(id)
            }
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
                inlineAnswer: session.isAnswerRevealed ? card.inlineStudyAnswer : nil, itemType: card.itemType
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
        case let .choices(options, arrangement):
            StudyChoicePicker(options: options, arrangement: arrangement, showsShortcuts: false) { option in
                session.choose(option)
            } decline: {
                session.declineChoice()
            }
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
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder).submitLabel(.done).onSubmit { session.performPrimaryAction() }
                .task(id: typedResponseFocus) {
                    // Each new or returning card, and the card uncovered when
                    // a sheet over it closes, raises the keyboard in the field.
                    guard typedResponseFocus?.field == .answer else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    typedAnswerFocused = true
                }
                .frame(maxWidth: 520).accessibilityLabel("Typed answer")
        case .choose:
            // Choices answer from the footer; see `studyActions`.
            EmptyView()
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

#endif

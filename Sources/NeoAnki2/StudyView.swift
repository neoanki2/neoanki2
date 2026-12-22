import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import SwiftUI

struct StudyView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(StudyPreferences.usesPassFailGrades) private var usesPassFailGrades = false
    @Bindable var model: StudyModel
    @Bindable var itemsModel: ItemBrowserFeatureModel
    @Bindable var decksModel: DeckListFeatureModel
    let scope: StudyScope
    let mediaStore: MediaStore?
    @Binding var endSessionTrigger: Bool
    /// Owned by the host so the Study menu can open the editor, and so the
    /// unmodified grade shortcuts stay disabled while it is open.
    @Binding var isEditingCard: Bool
    let prepareExtraStudy: (Int) async throws -> (@MainActor () -> Void)
    var onSessionStatistics: () -> Void = {}
    let onEndSession: () -> Void

    @FocusState private var typedAnswerFocused: Bool
    @State private var showGradeGuide = false
    @State private var showDeleteDraftConfirm = false
    @State private var recording = StudyRecordingController()
    @AccessibilityFocusState private var answerAccessibilityFocused: Bool
    @AccessibilityFocusState private var recordingErrorAccessibilityFocused: Bool

    var body: some View {
        studyContent.modifier(StudyLearningTimeModifier(
            tracker: model.learningTime,
            isEditing: isEditingCard,
            recordingActive: recording.state == .recording || recording.state == .playing
        ))
    }

    private var studyContent: some View {
        Group {
            if model.isLoading || (model.session.isExtraStudy && model.isPreparingQueue) {
                loadingView
            } else if model.didFailToLoad || model.dueCheckError != nil {
                loadFailureView
            } else if model.isFinished {
                finishedView
            } else if let lesson = model.session.currentLesson {
                VStack(spacing: 0) {
                    studyHeader
                    Divider()
                    StudyLessonReader(load: { try await model.session.loadLesson(lesson.id) },
                        canContinue: !model.session.isCompletingLesson && !model.isPreparingQueue && !model.isGrading,
                        saveError: model.errorMessage,
                        onContinue: { Task { await model.session.completeLesson(lesson.id) } }
                    ) { value in
                        ContentValueView(value: value, presentation: Presentation(media: .playOnTap),
                                         mediaStore: mediaStore, alignment: .leading)
                            .font(DesignSystem.Typography.uiBody)
                    }
                    .id(lesson.id)
                }
                .onExitCommand { endSession() }
            } else if let card = model.currentCard {
                activeCardView(card)
            } else if let until = model.session.waitingUntil {
                InfiniteStudyWaitingView(until: until, onLeave: onEndSession)
            } else {
                emptyDueView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignSystem.detailBackground)
        .preparingStudyAudio(current: model.currentCard, next: model.session.nextQueuedCard,
                             store: mediaStore, enabled: !isEditingCard,
                             playsSequentially: model.session.playsSequentialRevealAudio)

        .task {
            if !model.session.isExtraStudy { await model.startSession(scope: scope) }
        }
        .task(id: isEditingCard ? nil : model.session.promptRefreshRevision) {
            if !isEditingCard { await model.session.observeCurrentPromptChanges() }
        }
        .onChange(of: endSessionTrigger) { _, triggered in
            guard triggered else { return }
            endSessionTrigger = false
            endSession()
        }
        .confirmationDialog(
            "Delete this audio draft?",
            isPresented: $showDeleteDraftConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Draft", role: .destructive) { recording.reset() }
            Button("Keep Draft", role: .cancel) {}
        } message: {
            Text("This recording has not been saved and cannot be recovered.")
        }
        .onChange(of: model.isAnswerRevealed) { _, revealed in
            if revealed { typedAnswerFocused = false }
            guard revealed, let cardID = model.currentCard?.id else { return }
            if AccessibilityNotifier.shared.post(.answerRevealed(cardID: cardID)) != nil {
                answerAccessibilityFocused = true
            }
        }
        .sheet(isPresented: $isEditingCard) {
            cardEditor
        }
        .focusedSceneValue(\.studyPrimaryActionHandler, primaryActionHandler)
        // A typed answer field takes focus as its card appears. While it is
        // still empty, the study keys keep their card actions; once it has
        // text (or an IME composition) they type and edit as usual.
        .editingShortcut(.space, modifiers: [], isEnabled: surface.spaceAction != nil,
                         textFocus: .actsWhenTextIsEmpty) {
            if canGrade { Task { await model.grade(.good) } }
            else { primaryActionHandler.invoke() }
        }
        .editingShortcut(.rightArrow, modifiers: [], isEnabled: canRevealWithoutChecking,
                         textFocus: .actsWhenTextIsEmpty) {
            revealWithoutChecking()
        }
        .editingShortcut(.escape, modifiers: [], isEnabled: surface.typedResponseFocus != nil,
                         textFocus: .actsWhenTextIsEmpty) {
            endSession()
        }
        .editingShortcut("e", modifiers: .command, isEnabled: surface.canEditCard,
                         textFocus: .actsWhenTextIsEmpty) {
            isEditingCard = true
        }
        .editingShortcut("p", modifiers: .command, isEnabled: recording.hasRecording && !isEditingCard) {
            recording.togglePlayback()
        }
        .editingShortcut("r", modifiers: .command, isEnabled: canUseRecordingShortcut) {
            if recording.state == .recording { recording.stop() }
            else {
                Task { await recording.start(persistentSubmission: model.currentCard?.response == .audioSubmission) }
            }
        }
        // Command-Z in the autofocused answer field, before anything is typed
        // there, still undoes the last grade.
        .editingUndoContext(EditingUndoContext(canUndo: surface.canUndoLastGrade, reachesUntouchedText: true) {
            Task { await model.undoLastGrade() }
        })
    }

    /// The library's item editor, opened on the card in front of you. Saving
    /// reconciles cards the way an edit from the library does, so a correction
    /// costs the session nothing beyond the cards the edit itself retires.
    @ViewBuilder
    private var cardEditor: some View {
        if let card = model.currentCard {
            if let deckID = card.item.deckID,
               let deckName = decksModel.summaries.first(where: { $0.id == deckID })?.name,
               let context = GeneratedDeckEditorContext(item: card.item, itemType: card.itemType, deckName: deckName) {
                GeneratedDeckEditorView(editing: itemsModel.generatedDeckEditing, context: context,
                    onSaved: {
                        isEditingCard = false
                        Task { await model.reloadCurrentItem() }
                    }, onCancel: { isEditingCard = false })
            } else {
                NavigationStack {
                    AddItemView(
                        model: itemsModel,
                        decksModel: decksModel,
                        editingItem: card.item,
                        editingItemType: card.itemType
                    ) {
                        isEditingCard = false
                        Task { await model.reloadCurrentItem() }
                    }
                }
            }
        }
    }

    /// Every control and shortcut decision for the current moment; see
    /// `StudySurfacePresentation`.
    private var surface: StudySurfacePresentation {
        StudySurfacePresentation(
            model: model,
            isEditingCard: isEditingCard,
            isPresentingOverlay: showGradeGuide || showDeleteDraftConfirm,
            recording: .init(recording, cardID: model.currentCard?.id),
            gradingMode: gradingMode
        )
    }

    private var primaryActionHandler: StudyPrimaryActionHandler {
        StudyPrimaryActionHandler(
            action: {
                StudyAnimation.revealAnswer(reduceMotion: reduceMotion) {
                    model.performPrimaryAction()
                }
            },
            isEnabled: surface.primaryActionEnabled
        )
    }

    // Menu contents mount lazily; recording shortcuts belong to the study
    // surface so they remain available while the actions menu is closed.
    private var canUseRecordingShortcut: Bool { surface.canUseRecordingShortcut }
    private var canGrade: Bool { model.canGrade }
    private var canRevealWithoutChecking: Bool { surface.canRevealWithoutChecking }
    private var canSkip: Bool { surface.canSkip }

    private var loadingView: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            ProgressView()
            Text(model.session.isExtraStudy ? "Loading extra cards…" : "Loading due cards…")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.session.isExtraStudy ? "Loading extra cards" : "Loading due cards")
        .accessibilityIdentifier("studyLoading")
    }

    /// Reached only when a session opens on an empty queue. The scope home is
    /// where "nothing is due" is answered properly, with the time the next card
    /// returns, so this state's job is to send you back there.
    private var emptyDueView: some View {
        ContentUnavailableView {
            Label("Nothing Due Right Now", systemImage: "calendar.badge.clock")
        } description: {
            Text("Leave the session to see when the next card in this scope comes back.")
        } actions: {
            Button("Back to Library") {
                onEndSession()
            }
            .accessibilityIdentifier("studyBackToLibrary")
        }
    }

    /// A queue that could not be read is not a finished session. Saying so, and
    /// offering the retry, keeps a single unreadable card from looking like the
    /// scope had nothing left to study.
    private var loadFailureView: some View {
        ContentUnavailableView {
            Label(model.session.isExtraStudy ? "Couldn't Load Extra Cards" : "Couldn't Load Due Cards",
                  systemImage: "exclamationmark.triangle")
        } description: {
            Text(model.dueCheckError ?? model.errorMessage ?? "The due cards for this scope could not be read.")
        } actions: {
            VStack(spacing: DesignSystem.Spacing.sm) {
                Button("Try Again") {
                    Task { await model.retryLoadingCards() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("studyRetryLoad")

                Button("Back to Library", action: onEndSession)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("studyBackToLibrary")
            }
        }
        .accessibilityIdentifier("studyLoadFailure")
    }

    private var finishedView: some View {
        ContentUnavailableView {
            Label(surface.session.completionTitle, systemImage: "checkmark.circle")
        } description: {
            VStack(spacing: DesignSystem.Spacing.sm) {
                if let feedback = model.session.practiceFeedback {
                    Text(feedback.message)
                        .accessibilityIdentifier("studyPracticeFeedback")
                }
                LearningTimeSaveStatusView()
            }
        } actions: {
            VStack(spacing: DesignSystem.Spacing.md) {
                Button("Done", action: onEndSession)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("studySessionDone")

                if surface.session.offersExtraStudy {
                    ExtraStudyAction(availability: { try await model.session.extraStudyAvailability() },
                                     prepare: prepareExtraStudy)
                        .buttonStyle(.bordered)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DesignSystem.Spacing.md) {
                        finishedSecondaryActions
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    VStack(spacing: DesignSystem.Spacing.xs) {
                        finishedSecondaryActions
                    }
                }
                .buttonStyle(.borderless)
            }
            .disabled(model.isGrading)
        }
    }

    @ViewBuilder
    private var finishedSecondaryActions: some View {
        ForEach(surface.finishedSecondaryActions, id: \.accessibilityIdentifier) { action in
            switch action {
            case .statistics:
                Button("View Session Statistics", systemImage: "chart.bar.xaxis", action: onSessionStatistics)
                    .accessibilityIdentifier(action.accessibilityIdentifier)
            case let .undoLastGrade(isEnabled):
                Button("Undo Last Grade") {
                    Task { await model.undoLastGrade() }
                }
                .disabled(!isEnabled)
                .accessibilityIdentifier(action.accessibilityIdentifier)
            }
        }
    }

    @ViewBuilder
    private func activeCardView(_ card: DueCard) -> some View {
        VStack(spacing: 0) {
            studyHeader

            Divider()

            if let progress = StudySessionPresentation.infiniteStudyHeader(for: model.session) {
                InfiniteStudyProgressHeader(state: progress)
            }

            AdaptiveStudyStage(
                layout: StudyStageGeometry.effectiveLayout(
                    for: card.template,
                    item: card.item
                ),
                showsFooter: surface.showsFooter
            ) {
                studyCardContent(card)
            } footer: {
                VStack(spacing: 0) {
                    if let errorMessage = model.errorMessage {
                        ErrorBanner(message: errorMessage)
                    }
                    studyFooter(for: card)
                }
            }
            // Over the stage, so the card, answer field, and grade bar keep their places.
            .overlay(alignment: .top) { practiceFeedbackBanner }
        }
        .onExitCommand {
            endSession()
        }
        .onChange(of: card.id) {
            recording.reset()
        }
        .onChange(of: recording.state) { _, state in
            guard case let .failed(message) = state else { return }
            if AccessibilityNotifier.shared.post(.recordingError(message)) != nil {
                recordingErrorAccessibilityFocused = true
            }
        }
        .onDisappear {
            recording.reset()
        }
    }

    private var studyHeader: some View {
        HStack(spacing: DesignSystem.Spacing.md) {
            Text(model.headerLabel)
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityLabel(model.session.isInfiniteStudy ? model.headerLabel : "Progress, \(model.headerLabel)")
                .accessibilityIdentifier("studyProgress")

            Spacer(minLength: DesignSystem.Spacing.md)

            if surface.showsUndoBanner, let undo = model.pendingGradeUndo {
                gradeUndoFeedback(for: undo)
            }

            if model.currentCard != nil {
                Button("Skip", systemImage: "forward") {
                    skipCurrentCard()
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help("Move this card to the end of the current session queue")
                .disabled(!canSkip)
                .accessibilityHint("Moves this card to the end without grading it")
                .accessibilityIdentifier("skipStudyCard")

                Menu {
                    ForEach(surface.actionsMenu, id: \.accessibilityIdentifier) { item in
                        switch item {
                        case let .revealAndSelfGrade(isEnabled):
                            Button("Reveal & Self-Grade", action: revealWithoutChecking)
                                .disabled(!isEnabled)
                                .help("Reveal without checking (Right Arrow)")
                                .accessibilityIdentifier(item.accessibilityIdentifier)

                            Divider()
                        case let .editCard(isEnabled):
                            Button("Edit Card", systemImage: "square.and.pencil") {
                                isEditingCard = true
                            }
                            .disabled(!isEnabled)
                            .accessibilityIdentifier(item.accessibilityIdentifier)
                        case .gradeHelp:
                            Button("Grade Help", systemImage: "questionmark.circle") {
                                showGradeGuide = true
                            }
                            .accessibilityIdentifier(item.accessibilityIdentifier)
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("More study actions")
                .accessibilityIdentifier("studyActionsMenu")
                .popover(isPresented: $showGradeGuide, arrowEdge: .top) {
                    GradeGuideView(gradingMode: gradingMode, template: model.currentCard?.template)
                }
            }

            Button("End Session", systemImage: "stop.fill") {
                endSession()
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .help("End this study session")
            .disabled(model.session.isCompletingLesson)
            .accessibilityIdentifier("endStudySession")
        }
        .padding(.horizontal, DesignSystem.Spacing.studyHorizontal)
        .padding(.vertical, DesignSystem.Spacing.sm)
    }

    @ViewBuilder
    private func studyCardContent(_ card: DueCard) -> some View {
        if let exercise = card.standaloneStudyExercise {
            GeometryReader { viewport in
                ScrollView {
                    StudyExerciseCard(card: card, exercise: exercise, model: model.session)
                        .environment(\.studyTypedResponseFocus, surface.typedResponseFocus)
                        .padding(.top, min(72, viewport.size.height * 0.12))
                        .frame(minHeight: viewport.size.height, alignment: .top)
                }
            }
            .id(card.id)
            .accessibilityIdentifier(model.isAnswerRevealed ? "studyAnswer" : "studyPrompt")
            .accessibilityFocused($answerAccessibilityFocused)
        } else {
            templateStudyCardContent(card)
        }
    }

    private func templateStudyCardContent(_ card: DueCard) -> some View {
        StudyStageContent(spacing: DesignSystem.Spacing.md) {
            StudyCompositionView(
                template: card.template,
                item: card.studyItem,
                isAnswerRevealed: model.isAnswerRevealed,
                mediaStore: mediaStore,
                occlusionGroup: card.card.occlusionGroup, clozeGroup: card.card.clozeGroup,
                response: model.reviewResponse, evaluation: model.answerEvaluation,
                inlineAnswer: model.isAnswerRevealed ? card.inlineStudyAnswer : nil,
                responseMode: card.response, itemType: card.itemType
            )
            .playingSequentialRevealAudio(
                card,
                enabled: model.session.playsSequentialRevealAudio(card),
                answerRevealed: model.isAnswerRevealed,
                store: mediaStore,
                allowsAutoplay: !isEditingCard
            )
            .id(card.id)
            .accessibilityIdentifier(model.isAnswerRevealed ? "studyAnswer" : "studyPrompt")
            .frame(maxWidth: .infinity)
            .frame(maxHeight: .infinity)
        } response: {
            studyResponseRegion(for: card)
        }
        .transition(.opacity)
        .accessibilityFocused($answerAccessibilityFocused)
    }

    /// The fixed card template has one flexible composition region and one
    /// intrinsic response region. Keeping every response state in this single
    /// slot prevents the composition from compressing controls or status text.
    @ViewBuilder
    private func studyResponseRegion(for card: DueCard) -> some View {
        VStack(spacing: DesignSystem.Spacing.md) {
            if !model.isAnswerRevealed {
                interactionResponse(for: card)
                    .frame(maxWidth: 640)
                    .padding(.horizontal, DesignSystem.Spacing.studyHorizontal)
                    // The region layout places this slot at its leading edge;
                    // the full-width frame centers the column under the card.
                    .frame(maxWidth: .infinity)
            }

            if let message = model.interactionMessage {
                Text(message)
                    .font(DesignSystem.Typography.uiSecondary)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("studyInteractionMessage")
            }

            if model.isAnswerRevealed, card.response == .record, recording.hasRecording {
                revealedRecordingPlayback
            }
        }
    }

    @ViewBuilder
    private func interactionResponse(for card: DueCard) -> some View {
        switch card.response {
        case .onYourOwn:
            EmptyView()
        case .type:
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text("Your answer")
                    .font(DesignSystem.Typography.uiCaption)
                    .foregroundStyle(.secondary)
                TextField(
                    "Type your answer",
                    text: Binding(
                        get: { model.typedAnswer },
                        set: { model.updateTypedAnswer($0) }
                    )
                )
                .typedAnswerFieldStyle(isFocused: typedAnswerFocused)
                .autocorrectionDisabled()
                .focused($typedAnswerFocused)
                .onSubmit { model.submitTypedAnswer(); typedAnswerFocused = false }
                .task(id: surface.typedResponseFocus) {
                    // Each new or returning card, and the card uncovered when
                    // the editor or Grade Help closes, lands in the field.
                    guard surface.typedResponseFocus?.field == .answer else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    typedAnswerFocused = true
                }
                .accessibilityIdentifier("typedAnswer")
                Text("Press Return to check. You’ll still choose your own grade.")
                    .font(DesignSystem.Typography.uiHint)
                    .foregroundStyle(.tertiary)
            }
            // Keeps the hint off the footer divider.
            .padding(.bottom, DesignSystem.Spacing.sm)
        case .choose:
            // Choices answer from the footer; see `studyFooter`.
            EmptyView()
        case .record:
            recordingResponse
        case .audioSubmission:
            audioSubmissionResponse
        case .arrange:
            arrangementResponse
        }
    }

    private var audioSubmissionResponse: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            Label("Private response", systemImage: "lock.fill")
                .font(DesignSystem.Typography.uiSecondary)
                .foregroundStyle(.secondary)
            Text("This recording stays in your local library and is not synced to the cloud.")
                .font(DesignSystem.Typography.uiHint)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(recordingDurationText)
                .font(.system(.title2, design: .monospaced).monospacedDigit())
                .accessibilityLabel("Recording duration \(recordingDurationText)")

            Label(audioSubmissionStatusText, systemImage: recordingStatusIcon)
                .font(DesignSystem.Typography.uiHint)
                .foregroundStyle(recordingHasError ? .red : .secondary)
                .multilineTextAlignment(.center)
                .accessibilityFocused($recordingErrorAccessibilityFocused)
                .accessibilityIdentifier("audioSubmissionStatus")
        }
        .frame(maxWidth: 620)
    }

    private var recordingResponse: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            Label(recordingStatusText, systemImage: recordingStatusIcon)
                .font(DesignSystem.Typography.uiSecondary)
                .foregroundStyle(recordingHasError ? .red : .secondary)
                .multilineTextAlignment(.center)
                .accessibilityFocused($recordingErrorAccessibilityFocused)

            if recording.hasRecording || recording.state == .recording {
                Text(recordingDurationText)
                    .font(.system(.title2, design: .monospaced).monospacedDigit())
                    .accessibilityLabel("Recording duration \(recordingDurationText)")
            }
        }
    }

    private var revealedRecordingPlayback: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            Label(revealedRecordingStatusText, systemImage: recordingStatusIcon)
                .font(DesignSystem.Typography.uiSecondary)
                .foregroundStyle(recordingHasError ? .red : .secondary)
                .multilineTextAlignment(.center)
                .accessibilityFocused($recordingErrorAccessibilityFocused)

            Button(recording.state == .playing ? "Stop My Recording" : "Play My Recording") {
                recording.togglePlayback()
            }
            .controlSize(.large)
            .accessibilityIdentifier("playRecording")
        }
    }

    private var arrangementResponse: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            Text("Select an item, then move it into the right order.")
                .font(DesignSystem.Typography.uiHint)
                .foregroundStyle(.secondary)

            ForEach(Array(model.arrangedItems.enumerated()), id: \.offset) { index, item in
                Button {
                    model.selectArrangementItem(at: index)
                } label: {
                    HStack {
                        Text("\(index + 1).")
                            .foregroundStyle(.secondary)
                        Text(item)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if model.selectedArrangementIndex == index {
                            Image(systemName: "selection.pin.in.out")
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .modifier(ArrangementSelectionShortcut(index: index, isEnabled: !isEditingCard) {
                    model.selectArrangementItem(at: index)
                })
                .accessibilityLabel("Position \(index + 1), \(item)")
                .accessibilityValue(model.selectedArrangementIndex == index ? "Selected" : "")
                .accessibilityIdentifier("arrangementItem\(index)")
            }

            HStack {
                Button("Move Up", systemImage: "arrow.up") {
                    model.moveSelectedArrangementItem(by: -1)
                }
                .editingShortcut(.upArrow, modifiers: .command, isEnabled: !isEditingCard && model.selectedArrangementIndex != nil && model.selectedArrangementIndex != 0) {
                    model.moveSelectedArrangementItem(by: -1)
                }
                .disabled(model.selectedArrangementIndex == nil || model.selectedArrangementIndex == 0)
                .accessibilityIdentifier("moveArrangementUp")

                Button("Move Down", systemImage: "arrow.down") {
                    model.moveSelectedArrangementItem(by: 1)
                }
                .editingShortcut(.downArrow, modifiers: .command, isEnabled: !isEditingCard && model.selectedArrangementIndex != nil && model.selectedArrangementIndex != model.arrangedItems.indices.last) {
                    model.moveSelectedArrangementItem(by: 1)
                }
                .disabled(
                    model.selectedArrangementIndex == nil
                        || model.selectedArrangementIndex == model.arrangedItems.indices.last
                )
                .accessibilityIdentifier("moveArrangementDown")
            }
        }
    }

    @ViewBuilder
    private func studyFooter(for card: DueCard) -> some View {
        HStack {
            switch surface.footer {
            case .grades:
                VStack(spacing: DesignSystem.Spacing.sm) {
                    evaluationOverride
                    gradeButtons
                }
            case let .primaryAction(title):
                Button(title) {
                    StudyAnimation.revealAnswer(reduceMotion: reduceMotion) {
                        model.performPrimaryAction()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("primaryStudyAction")
            case let .choices(options, arrangement):
                StudyChoicePicker(
                    options: options, arrangement: arrangement, showsShortcuts: true,
                    shortcutsEnabled: !isEditingCard && !model.isGrading && !model.isPreparingQueue
                ) { option in
                    StudyAnimation.revealAnswer(reduceMotion: reduceMotion) { model.choose(option) }
                } decline: {
                    StudyAnimation.revealAnswer(reduceMotion: reduceMotion) { model.declineChoice() }
                }
                .disabled(model.isGrading || model.isPreparingQueue)
            case .practiceRecording(.requestingPermission), .audioSubmission(.requestingPermission):
                ProgressView("Requesting microphone access…")
                    .frame(minHeight: 44)
            case let .practiceRecording(step):
                recordingStudyFooter(step)
            case let .audioSubmission(step):
                audioSubmissionFooter(step, for: card)
            case .exerciseOwnsControls, nil:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, DesignSystem.Spacing.studyHorizontal)
        .padding(.vertical, DesignSystem.Spacing.md)
    }

    @ViewBuilder
    private func audioSubmissionFooter(_ step: StudySessionPresentation.AudioSubmissionStep, for card: DueCard) -> some View {
        switch step {
        case .saving:
            ProgressView("Saving response…")
                .frame(minHeight: 44)
        case .stop:
            Button("Stop Recording", systemImage: "stop.circle.fill") {
                recording.stop()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityHint("Stops the current private-response recording")
            .accessibilityIdentifier("stopAudioSubmission")
        case .save:
            HStack(spacing: DesignSystem.Spacing.sm) {
                Button("Save & Complete", systemImage: "checkmark.circle.fill") {
                    saveAudioSubmission(for: card)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isPreparingQueue)
                .accessibilityHint("Saves this recording locally and completes the card without grading it")
                .accessibilityIdentifier("saveAudioSubmission")

                audioSubmissionActionsMenu
            }
        case .start, .requestingPermission:
            Button("Start Recording", systemImage: "mic.fill") {
                Task { await recording.start(persistentSubmission: true) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityHint("Starts a private audio response stored only in the local library")
            .accessibilityIdentifier("startAudioSubmission")
        }
    }

    private var audioSubmissionActionsMenu: some View {
        Menu {
            Button {
                recording.togglePlayback()
            } label: {
                AudioPlaybackLabel(isPlaying: recording.state == .playing, activeAction: .stop, playTitle: "Play Recording")
            }
            .accessibilityIdentifier("playAudioSubmission")

            Button("Record Again", systemImage: "arrow.counterclockwise") {
                Task { await recording.start(persistentSubmission: true) }
            }
            .accessibilityIdentifier("rerecordAudioSubmission")

            Divider()

            Button("Delete Draft", systemImage: "trash", role: .destructive) {
                showDeleteDraftConfirm = true
            }
            .accessibilityIdentifier("deleteAudioSubmissionDraft")
        } label: {
            Label("Recording", systemImage: "waveform")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback and recording actions")
        .accessibilityIdentifier("audioSubmissionActions")
    }

    private func recordingStudyFooter(_ step: StudySessionPresentation.PracticeRecordingStep) -> some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            switch step {
            case .stop:
                Button("Stop Recording", systemImage: "stop.circle.fill") {
                    recording.stop()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("stopRecording")
            case .compare:
                Button(StudySessionPresentation.primaryActionTitle(for: .record), systemImage: "arrow.right.circle.fill") {
                    StudyAnimation.revealAnswer(reduceMotion: reduceMotion) {
                        model.performPrimaryAction()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("primaryStudyAction")

                recordingActionsMenu
            case .start, .requestingPermission:
                Button("Start Recording", systemImage: "mic.fill") {
                    Task { await recording.start() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("startRecording")
            }
        }
    }

    private var recordingActionsMenu: some View {
        Menu {
            Button {
                recording.togglePlayback()
            } label: {
                AudioPlaybackLabel(isPlaying: recording.state == .playing, activeAction: .stop, playTitle: "Play My Recording")
            }
            .accessibilityIdentifier("playRecording")

            Button("Record Again", systemImage: "arrow.counterclockwise") {
                Task { await recording.start() }
            }
            .accessibilityIdentifier("startRecording")
        } label: {
            Label("Recording", systemImage: "waveform")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Playback and recording actions")
        .accessibilityIdentifier("recordingActions")
    }

    private func revealWithoutChecking() {
        guard canRevealWithoutChecking else { return }
        StudyAnimation.revealAnswer(reduceMotion: reduceMotion) {
            model.revealAnswer()
        }
    }

    private func saveAudioSubmission(for card: DueCard) {
        guard let draft = recording.takeSubmissionDraft(cardID: card.id) else { return }
        Task {
            if await model.completeAudioSubmission(draft) { recording.reset() }
        }
    }

    private var gradeButtons: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            ForEach(gradingMode.choices(for: model.currentCard?.template), id: \.rating) { choice in
                Button(choice.titleWithShortcut) {
                    Task { await model.grade(choice.rating) }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .editingShortcut(KeyEquivalent(Character(choice.shortcutLabel)), modifiers: [], isEnabled: surface.canUseGradeShortcuts) {
                    Task { await model.grade(choice.rating) }
                }
                .help(choice.guidance)
                .disabled(model.isGrading || model.isPreparingQueue)
                .accessibilityLabel(choice.accessibilityLabel)
                .accessibilityIdentifier(choice.rating.gradeAccessibilityIdentifier)
            }
        }
    }

    private func gradeUndoFeedback(for undo: StudyGradeUndo) -> some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            Label(
                "Graded as \(gradingMode.title(for: undo.rating)).",
                systemImage: "checkmark.circle"
            )
            .font(DesignSystem.Typography.uiSecondary)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Button("Undo") {
                Task { await model.undoLastGrade() }
            }
            .buttonStyle(.borderless)
            .disabled(!model.canUndoLastGrade || isEditingCard)
            .help(undoHelp)
            .accessibilityIdentifier("undoLastGrade")

            Menu("Change") {
                ForEach(gradingMode.choices.filter { $0.rating != undo.rating }, id: \.rating) { choice in
                    Button(choice.title) {
                        Task { await model.changeLastGrade(to: choice.rating) }
                    }
                    .accessibilityIdentifier("changeGrade-\(choice.rating.gradeAccessibilityIdentifier)")
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(!model.canUndoLastGrade || isEditingCard)
            .help("Replace the last grade with a different one")
            .accessibilityIdentifier("changeLastGrade")

            Button {
                model.dismissGradeUndo()
            } label: {
                Image(systemName: "xmark")
                    .font(DesignSystem.Typography.uiCaption)
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
            .accessibilityLabel("Dismiss undo")
            .accessibilityIdentifier("dismissGradeUndo")
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Graded as \(gradingMode.title(for: undo.rating)). Undo available")
    }

    private var practiceFeedbackBanner: some View {
        StudyPracticeFeedbackBanner(feedback: model.session.practiceFeedback) { id in
            model.session.dismissPracticeFeedback(id)
        }
    }

    private var undoHelp: String {
        let count = model.undoableGradeCount
        return count > 1
            ? "Undo the last grade (Command-Z). \(count) grades in this session can be undone in order."
            : "Undo the last grade (Command-Z)"
    }

    /// Lets the learner accept a response the automatic check marked wrong.
    @ViewBuilder
    private var evaluationOverride: some View {
        if model.canOverrideEvaluation {
            Button("I Was Right", systemImage: "checkmark.circle") {
                model.acceptResponseAsCorrect()
            }
            .buttonStyle(.borderless)
            .disabled(isEditingCard)
            .help("Accept this response for this attempt only. You still choose the grade.")
            .accessibilityIdentifier("acceptResponseAsCorrect")
        } else if model.isEvaluationOverridden {
            HStack(spacing: DesignSystem.Spacing.sm) {
                Label("Accepted by you", systemImage: "person.crop.circle.badge.checkmark")
                    .font(DesignSystem.Typography.uiSecondary)
                    .foregroundStyle(.secondary)
                Button("Use Automatic Check") {
                    model.restoreAutomaticEvaluation()
                }
                .buttonStyle(.borderless)
                .disabled(model.isGrading || isEditingCard)
                .accessibilityIdentifier("restoreAutomaticEvaluation")
            }
        }
    }

    private var gradingMode: StudyGradingMode {
        StudyGradingMode(usesPassFailGrades: usesPassFailGrades)
    }

    private func endSession() {
        guard !model.session.isCompletingLesson else { return }
        recording.reset()
        onEndSession()
    }

    private func skipCurrentCard() {
        recording.reset()
        Task { await model.skipCurrentCard() }
    }

    private var recordingDurationText: String { recording.durationText }

    private var recordingHasError: Bool {
        recording.failureMessage != nil
    }

    private var audioSubmissionStatusText: String {
        switch recording.state {
        case .idle: "Ready to record"
        case .requestingPermission: "Waiting for microphone permission…"
        case .recording: "Recording… press Command-R to stop."
        case .recorded: "Recording ready to save"
        case .playing: "Playing your recording…"
        case let .failed(message): message
        }
    }

    private var recordingStatusText: String {
        switch recording.state {
        case .idle: "Record yourself, then compare with the reference answer."
        case .requestingPermission: "Waiting for microphone permission…"
        case .recording: "Recording… press Command-R to stop."
        case .recorded: "Recording ready. Play it back before comparing."
        case .playing: "Playing your recording…"
        case let .failed(message): message
        }
    }

    private var recordingStatusIcon: String {
        switch recording.state {
        case .recording: "waveform"
        case .recorded, .playing: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        case .idle, .requestingPermission: "mic"
        }
    }

    private var revealedRecordingStatusText: String {
        switch recording.state {
        case .playing:
            "Playing your recording…"
        case let .failed(message):
            message
        case .idle, .requestingPermission, .recording, .recorded:
            "Your recording"
        }
    }
}

/// Binds Command-1 … Command-9 to the first nine arrangement items so the whole
/// arrange interaction (select then move with Command-Arrow) is keyboard-only.
/// Command avoids clashing with the plain 1–4 grade shortcuts, which are only
/// active once the answer is revealed.
private struct ArrangementSelectionShortcut: ViewModifier {
    let index: Int
    let isEnabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if index < 9 {
            content.editingShortcut(
                KeyEquivalent(Character("\(index + 1)")),
                modifiers: [.command], isEnabled: isEnabled, action: action
            )
        } else {
            content
        }
    }
}

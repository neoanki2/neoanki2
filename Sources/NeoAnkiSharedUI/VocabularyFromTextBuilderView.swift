import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTextEditing
import SwiftUI

/// The same source and review draft backs the Mac inspector and iPhone detail screen.
@MainActor
public struct VocabularyFromTextBuilderView: View {
    private typealias Candidate = VocabularyFromText.Candidate
    private typealias Example = VocabularyFromText.Example
    private typealias MeaningSelection = VocabularyFromText.MeaningSelection

    private struct SourceInput: Equatable {
        var title = ""
        var text = ""
        var learningLanguage = ""
        var meaningLanguage = VocabularyComposerRules.systemLanguage

        var pair: LanguagePair {
            LanguagePair(learningLanguage: learningLanguage, meaningLanguage: meaningLanguage)
        }

        var sourceTitle: String {
            String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ItemSource.maximumTitleLength))
        }

        var hasPassage: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private struct Review {
        let id = UUID()
        var source: SourceInput
        var candidates: [Candidate]
        let omittedCandidateCount: Int
        var selected: Set<String>
        var focused: String?
        var meanings: [String: MeaningSelection] = [:]
        var examples: [DictionaryExamplesID: Set<Int>] = [:]
        var addCloze = true
        var destinationDeckID: UUID?
    }

    private struct DictionaryExamplesID: Hashable {
        let word: String
        let meaning: String
    }

    private struct ReviewWordID: Hashable {
        let language: String
        let candidateID: String

        init(_ candidate: Candidate) {
            language = candidate.term.language
            candidateID = candidate.id
        }
    }

    private struct WordJudgmentChange {
        let word: ReviewWordID
        let term: VocabularyTerm
        let judgment: VocabularyJudgment
        let reviewID: UUID
        let batchID: UUID
        let undoID = UUID()
        let wasSelected: Bool
    }

    private struct JudgmentAttempt: Hashable {
        let word: ReviewWordID
        let judgment: VocabularyJudgment
    }

    private enum ReviewAction: Hashable {
        case mark(String, VocabularyJudgment)
        case undo
        case selection
        case source
    }

    private struct FocusRequest: Equatable {
        let id = UUID()
        let action: ReviewAction
    }

    private struct Submission {
        var words: [VocabularyBatchWord] = []
        var recognition = 0
        var cloze = 0
        var incomplete = 0
        var total: Int { recognition + cloze }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("vocabularyLearningLanguage") private var preferredLearningLanguage = ""
    @AppStorage("vocabularyMeaningLanguage") private var preferredMeaningLanguage = ""
    @State private var input = SourceInput()
    @State private var pairs: [LanguagePair] = []
    @State private var loadedLanguages = false
    @State private var languageLoadError: String?
    @State private var review: Review?
    @State private var showingReview = false
    @State private var showingWord = false
    @State private var textSession = PlainTextEditorSession()
    @State private var dismissal = DraftDismissal()
    @State private var analysisTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?
    @State private var analysisRunID: UUID?
    @State private var saveID = UUID()
    @State private var error: String?
    @State private var savedCardCount: Int?
    @State private var hiddenWords: Set<ReviewWordID> = []
    @State private var judgmentChanges: [WordJudgmentChange] = []
    @State private var markIDs: [JudgmentAttempt: UUID] = [:]
    @State private var pendingJudgmentAction: ReviewAction?
    @State private var judgmentNotice: String?
    @State private var pendingRestore: Set<ReviewWordID> = []
    @State private var focusRequest: FocusRequest?
    @FocusState private var focusedReviewAction: ReviewAction?
    @FocusState private var focusedMeaningField: String?
    #if os(iOS)
    @AccessibilityFocusState private var accessibilityReviewAction: ReviewAction?
    @AccessibilityFocusState private var errorFocused: Bool
    #endif

    private let decks: [DeckBuilderDeckOption]
    private let loadLanguages: @Sendable () async throws -> [LanguagePair]
    private let analyze: @Sendable (String, String, LanguagePair) async throws -> VocabularyFromText.Analysis
    private let markWord: @Sendable (VocabularyTerm, VocabularyJudgment, UUID) async throws -> Bool
    private let undoWordJudgment: @Sendable (VocabularyTerm, UUID, UUID) async throws -> Bool
    private let save: @MainActor (VocabularyFromTextSaveRequest) async throws -> Int
    private let onFinish: @MainActor () -> Void

    public init(
        decks: [DeckBuilderDeckOption],
        loadLanguages: @escaping @Sendable () async throws -> [LanguagePair],
        analyze: @escaping @Sendable (String, String, LanguagePair) async throws -> VocabularyFromText.Analysis,
        markWord: @escaping @Sendable (VocabularyTerm, VocabularyJudgment, UUID) async throws -> Bool,
        undoWordJudgment: @escaping @Sendable (VocabularyTerm, UUID, UUID) async throws -> Bool,
        save: @escaping @MainActor (VocabularyFromTextSaveRequest) async throws -> Int,
        onFinish: @escaping @MainActor () -> Void
    ) {
        self.decks = decks
        self.loadLanguages = loadLanguages
        self.analyze = analyze
        self.markWord = markWord
        self.undoWordJudgment = undoWordJudgment
        self.save = save
        self.onFinish = onFinish
    }

    public var body: some View {
        let submission = showingReview ? prepareSubmission() : Submission()
        VStack(spacing: 0) {
            if showingReview, let review {
                reviewContent(review)
                    .disabled(isSaving)
                    .accessibilityIdentifier("vocabulary-text-review")
            } else {
                sourceForm
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .font(.callout)
                    #if os(iOS)
                    .accessibilityFocused($errorFocused)
                    #endif
                    .accessibilityIdentifier("vocabulary-text-error")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom])
            }
            footer(submission)
        }
        #if os(iOS)
        .navigationTitle(showingReview ? "Review Words" : "Vocabulary from Text")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if showingReview {
                    Button("Source Text", systemImage: "chevron.left", action: returnToSource)
                        .labelStyle(.titleAndIcon)
                        .disabled(isWriting)
                        .focused($focusedReviewAction, equals: .source)
                        .accessibilityFocused($accessibilityReviewAction, equals: .source)
                } else {
                    Button("Cancel", role: .cancel, action: requestCancel).disabled(isWriting)
                }
            }
        }
        .navigationDestination(isPresented: $showingWord) {
            if let candidate = focusedCandidate {
                ScrollView {
                    AdaptiveReadingColumn {
                        detail(candidate).padding(.vertical)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(candidate.term.expression)
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(false)
                .accessibilityIdentifier("vocabulary-text-word-detail")
            }
        }
        #endif
        .protectDraft(isDirty: hasDraft, isBusy: isWriting, dismissal: dismissal)
        .alert("Vocabulary Saved", isPresented: Binding(
            get: { savedCardCount != nil },
            set: { if !$0 { savedCardCount = nil } }
        )) {
            Button("Done", action: onFinish)
        } message: {
            if let count = savedCardCount {
                if count == 0 { Text("The selected vocabulary was already in this deck.") }
                else if count == 1 { Text("1 card added.") }
                else { Text("\(count) cards added.") }
            }
        }
        .task {
            guard !loadedLanguages else { return }
            await loadLanguageOptions()
        }
        .onDisappear { analysisTask?.cancel() }
    }

    private var hasDraft: Bool { input.hasPassage || !input.title.isEmpty || review != nil }
    private var isAnalyzing: Bool { analysisRunID != nil }
    private var isSaving: Bool { saveTask != nil }
    private var isWriting: Bool { isSaving || pendingJudgmentAction != nil }
    private var focusedCandidate: Candidate? { review?.candidates.first { $0.id == review?.focused && !isHidden($0) } }

    private func isHidden(_ candidate: Candidate) -> Bool { hiddenWords.contains(ReviewWordID(candidate)) }

    @ViewBuilder
    private var sourceFields: some View {
        if let languageLoadError {
            Label(languageLoadError, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
            Button("Load Languages Again") { Task { await loadLanguageOptions() } }
        }
        if pairs.isEmpty {
            VocabularyLanguagePicker(title: "Learning language", selection: $input.learningLanguage)
                .accessibilityIdentifier("vocabulary-text-learning-language")
            VocabularyLanguagePicker(title: "Meaning language", selection: $input.meaningLanguage)
                .accessibilityIdentifier("vocabulary-text-meaning-language")
        } else {
            Picker("Languages", selection: $input.learningLanguage) {
                ForEach(pairs) { pair in
                    Text(pairLabel(pair)).tag(pair.learningLanguage)
                }
            }
            .accessibilityIdentifier("vocabulary-text-languages")
        }
        TextField("Source title (optional)", text: $input.title)
            .accessibilityIdentifier("vocabulary-text-title")
    }

    private var sourceEditor: some View {
        PlainTextEditor(text: $input.text, session: textSession,
                        label: "Passage or subtitles", identifier: "vocabulary-text-source")
            .frame(minHeight: 230)
    }

    private var sourceForm: some View {
        sourceLayout
            .disabled(isAnalyzing || !loadedLanguages)
            .onChange(of: input.learningLanguage) { _, language in
                if let meaning = LanguagePair.meaningLanguage(for: language, in: pairs) {
                    input.meaningLanguage = meaning
                }
            }
            .onChange(of: input) { _, _ in error = nil }
    }

    private var sourceLayout: some View {
        #if os(macOS)
        // Give the AppKit editor one layout owner in the Mac sheet.
        VStack(alignment: .leading, spacing: 12) {
            Text("Vocabulary from Text").font(.title2.weight(.semibold))
            sourceFields
            VStack(alignment: .leading, spacing: 6) {
                Text("Passage or Subtitles").font(.subheadline.weight(.semibold))
                sourceEditor
                Text("Paste a passage from a book or subtitles from a movie.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        #else
        Form {
            Section { sourceFields }
            Section {
                sourceEditor
            } header: {
                Text("Passage or Subtitles")
            } footer: {
                Text("Paste a passage from a book or subtitles from a movie.")
            }
        }
        .formStyle(.grouped)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    @ViewBuilder
    private func reviewContent(_ review: Review) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            reviewHeader(review)
            Divider()
            if review.candidates.isEmpty && judgmentChanges.isEmpty {
                emptyReview
            } else {
                HStack(spacing: 0) {
                    candidateScroll { candidateList(review).padding() }
                        .background(SharedDesignSystem.surface)
                        .frame(minWidth: 280, idealWidth: 320, maxWidth: 350, maxHeight: .infinity)
                    Divider()
                    ScrollView {
                        if let candidate = focusedCandidate { detail(candidate).padding(.horizontal, 20).padding(.vertical) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            settings(review)
                .padding(.horizontal)
                .padding(.vertical, 8)
        }
        #else
        candidateScroll {
            AdaptiveReadingColumn {
                VStack(alignment: .leading, spacing: 16) {
                    reviewHeader(review)
                    if review.candidates.isEmpty && judgmentChanges.isEmpty { emptyReview }
                    else { settings(review); candidateList(review) }
                }
                .padding(.vertical, 12)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        #endif
    }

    private func candidateScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let contents = content()
        return ScrollViewReader { proxy in
            ScrollView { contents }
                .onChange(of: focusRequest) { _, request in
                    guard let request else { return }
                    switch request.action {
                    case let .mark(id, _): proxy.scrollTo(id)
                    case .selection: proxy.scrollTo(ReviewAction.selection)
                    case .undo, .source: break
                    }
                    Task { @MainActor in
                        await Task.yield()
                        guard focusRequest == request else { return }
                        focusedReviewAction = request.action
                        #if os(iOS)
                        accessibilityReviewAction = request.action
                        #endif
                    }
                }
        }
    }

    private func reviewHeader(_ review: Review) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if !review.source.sourceTitle.isEmpty {
                    Text(review.source.sourceTitle).font(.headline)
                }
                Text(pairLabel(review.source.pair)).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        #if os(macOS)
        .padding()
        #endif
    }

    private var emptyReview: some View {
        ContentUnavailableView(
            "No New Vocabulary Found",
            systemImage: "text.magnifyingglass",
            description: Text("Try a different passage or check the learning language.")
        )
    }

    private func candidateList(_ review: Review) -> some View {
        let visible = review.candidates.filter { !isHidden($0) }
        let suggestions = visible.filter { !$0.hasExistingCards }
        let studying = visible.filter(\.hasExistingCards)
        return VStack(alignment: .leading, spacing: 12) {
            if !visible.isEmpty {
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    selectionSummary(review, count: visible.count)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    bulkSelection(review, visible: visible)
                }
            } else {
                Text("No words left to review in this passage.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if !suggestions.isEmpty { candidateRows(suggestions, review: review) }
            if !studying.isEmpty {
                Text("Already studying").font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                candidateRows(studying, review: review)
            }
            if !visible.isEmpty, visible.allSatisfy({ $0.dictionaryMeanings.isEmpty }) {
                Text("No dictionary meanings found. Install a vocabulary pack for these languages or enter meanings in the word details.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Known and ignored words hidden.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if review.omittedCandidateCount > 0 {
                Text("Showing \(visible.count) suggestions. Use shorter passages to review more words.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectionSummary(_ review: Review, count: Int) -> some View {
        Text("\(review.selected.count) of \(count) selected")
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
    }

    private func bulkSelection(_ review: Review, visible: [Candidate]) -> some View {
        let allSelected = review.selected.count == visible.count
        return Button(allSelected ? "Deselect All" : "Select All") {
            changeReview { $0.selected = allSelected ? [] : Set(visible.map(\.id)) }
        }
        .buttonStyle(.borderless)
        .disabled(isWriting)
        .id(ReviewAction.selection)
        .focused($focusedReviewAction, equals: .selection)
        #if os(iOS)
        .accessibilityFocused($accessibilityReviewAction, equals: .selection)
        #endif
        .accessibilityIdentifier("vocabulary-text-select-all")
    }

    private func candidateRows(_ candidates: [Candidate], review: Review) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(candidates) { candidate in
                if candidate.id != candidates.first?.id { Divider().padding(.leading, 40) }
                candidateRow(candidate, review: review)
                    .id(candidate.id)
            }
        }
        #if os(iOS)
        .background(SharedDesignSystem.surface, in: RoundedRectangle(cornerRadius: 10))
        #endif
    }

    private func candidateRow(_ candidate: Candidate, review: Review) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            HStack(spacing: 0) {
                selectionToggle(candidate)
                Button {
                    guard !isWriting else { return }
                    self.review?.focused = candidate.id
                    #if os(iOS)
                    showingWord = true
                    #endif
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.term.expression)
                            .font(.body.weight(.medium))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        let meaning = candidate.meaningText(for: meaning(for: candidate))
                        Text(meaning.isEmpty ? "Add a meaning" : meaning)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                    .frame(maxWidth: .infinity, minHeight: SharedDesignSystem.minimumTouchTarget, alignment: .leading)
                    .padding(.trailing, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isWriting)
                .accessibilityIdentifier("vocabulary-text-inspect-\(candidate.id)")
                #if os(macOS)
                .accessibilityAddTraits(review.focused == candidate.id ? .isSelected : [])
                #endif
            }
            HStack(spacing: 4) {
                judgmentButton("I Know This", action: .mark(candidate.id, .known)) {
                    mark(candidate, as: .known)
                }
                .accessibilityLabel("I Know This: \(candidate.term.expression)")
                .accessibilityIdentifier("vocabulary-text-mark-known-\(candidate.id)")

                judgmentButton("Ignore", action: .mark(candidate.id, .ignored), tint: .secondary) {
                    mark(candidate, as: .ignored)
                }
                .accessibilityLabel("Ignore \(candidate.term.expression)")
                .accessibilityIdentifier("vocabulary-text-mark-ignored-\(candidate.id)")
            }
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        }
        #if os(macOS)
        .background(review.focused == candidate.id ? Color.accentColor.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        #endif
    }

    private func judgmentFeedback(_ change: WordJudgmentChange) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            Text(judgmentMessage(for: change.term, judgment: change.judgment))
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            judgmentButton("Undo", action: .undo, perform: undoLastJudgment)
                .accessibilityLabel("Undo marking \(change.term.expression) as \(change.judgment.rawValue)")
                .accessibilityIdentifier("vocabulary-text-undo-known")
        }
        .padding(.leading, 10)
        .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityIdentifier("vocabulary-text-known-feedback")
    }

    private func judgmentButton(_ label: LocalizedStringKey, action: ReviewAction, tint: Color = .accentColor,
                                perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(label)
                .opacity(pendingJudgmentAction == action ? 0 : 1)
                .overlay {
                    if pendingJudgmentAction == action {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .frame(minWidth: SharedDesignSystem.minimumTouchTarget, minHeight: SharedDesignSystem.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isWriting)
        .focused($focusedReviewAction, equals: action)
        #if os(iOS)
        .accessibilityFocused($accessibilityReviewAction, equals: action)
        #endif
    }

    private func selectionToggle(_ candidate: Candidate) -> some View {
        Toggle(isOn: Binding(
            get: { review?.selected.contains(candidate.id) == true },
            set: { selected in
                changeReview {
                    if selected { $0.selected.insert(candidate.id) }
                    else { $0.selected.remove(candidate.id) }
                }
            }
        )) {
            Text("Include \(candidate.term.expression) in this deck")
        }
        #if os(iOS)
        .toggleStyle(VocabularyCandidateToggleStyle(label: Text("Include \(candidate.term.expression) in this deck")))
        #else
        .toggleStyle(.checkbox)
        .labelsHidden()
        .frame(width: 38, height: SharedDesignSystem.minimumTouchTarget)
        #endif
        .disabled(isWriting)
        .accessibilityIdentifier("vocabulary-text-include-\(candidate.id)")
    }

    private func settings(_ review: Review) -> some View {
        let deck = Binding<UUID?>(
            get: { self.review?.destinationDeckID },
            set: { id in changeReview { $0.destinationDeckID = id } }
        )
        let cloze = Binding(
            get: { self.review?.addCloze == true },
            set: { enabled in changeReview { $0.addCloze = enabled } }
        )
        return ViewThatFits(in: .horizontal) {
            #if os(macOS)
            HStack(spacing: 16) {
                deckPicker(deck, review: review)
                Spacer()
                clozeToggle(cloze)
            }
            #endif
            VStack(alignment: .leading, spacing: 8) {
                deckPicker(deck, review: review)
                clozeToggle(cloze)
            }
        }
        .disabled(isSaving)
    }

    private func deckPicker(_ deck: Binding<UUID?>, review: Review) -> some View {
        Picker("Deck", selection: deck) {
            Text("New · \(newDeckName(review))").tag(UUID?.none)
            ForEach(decks) { deck in Text(deck.name).tag(Optional(deck.id)) }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("vocabulary-text-deck")
    }

    private func clozeToggle(_ cloze: Binding<Bool>) -> some View {
        Toggle("Add Cloze cards", isOn: cloze)
            .toggleStyle(.switch)
            .accessibilityIdentifier("vocabulary-text-cloze")
    }

    private func detail(_ candidate: Candidate) -> some View {
        let meaning = meaning(for: candidate)
        let primary = try? candidate.primary(meaning: meaning, addCloze: review?.addCloze == true)
        let highlighted = primary ?? (try? candidate.primary(meaning: .custom("…"), addCloze: false))
        return VStack(alignment: .leading, spacing: 16) {
            #if os(macOS)
            Text(candidate.term.expression).font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            #endif
            VStack(alignment: .leading, spacing: 6) {
                sectionHeading(candidate.isSourceExcerpt ? "Source excerpt" : "Source sentence")
                Text(sourceDisplay(candidate, draft: highlighted))
                    .font(.title3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(SharedDesignSystem.surface, in: RoundedRectangle(cornerRadius: 8))
                    .textSelection(.enabled)
                if let title = review?.source.sourceTitle, !title.isEmpty {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                }
                if review?.addCloze == true, primary?.cloze == false {
                    Text(candidate.isSourceExcerpt ? "This excerpt can make a recognition card only."
                                                   : "This sentence can make a recognition card only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            meaningEditor(candidate, selection: meaning)
            if let choice = candidate.dictionaryMeaning(for: meaning), !choice.examples.isEmpty {
                Divider()
                sectionHeading("Dictionary examples")
                ForEach(choice.examples) { example in
                    dictionaryExample(example, candidate: candidate, meaningID: choice.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isSaving)
    }

    private func meaningEditor(_ candidate: Candidate, selection: MeaningSelection) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionHeading("Meaning in this context")
            if !candidate.dictionaryMeanings.isEmpty {
                meaningMenu(candidate, selection: selection)
            }
            if case .custom = selection {
                TextField("Enter a meaning", text: Binding(
                    get: { candidate.meaningText(for: meaning(for: candidate)) },
                    set: { value in changeReview { $0.meanings[candidate.id] = .custom(value) } }
                ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .focused($focusedMeaningField, equals: candidate.id)
                .accessibilityIdentifier("vocabulary-text-meaning")
            }
        }
    }

    private func meaningMenu(_ candidate: Candidate, selection: MeaningSelection) -> some View {
        let choice = candidate.dictionaryMeaning(for: selection)
        return Menu {
            ForEach(candidate.dictionaryMeanings) { option in
                let picked = MeaningSelection.dictionary(option.id)
                Button {
                    focusedMeaningField = nil
                    changeReview { $0.meanings[candidate.id] = picked }
                } label: {
                    let label = option.headword == candidate.term.expression ? option.text : "\(option.headword) — \(option.text)"
                    if selection == picked { Label(label, systemImage: "checkmark") }
                    else { Text(label) }
                }
            }
            Divider()
            Button {
                if let choice {
                    changeReview { $0.meanings[candidate.id] = .custom(choice.text) }
                }
                focusedMeaningField = candidate.id
            } label: {
                if choice == nil { Label("Custom Meaning", systemImage: "checkmark") }
                else { Text("Custom Meaning…") }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(choice?.text ?? "Custom Meaning")
                    .fontWeight(.medium)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: SharedDesignSystem.minimumTouchTarget)
            .padding(.vertical, 4)
            .background(SharedDesignSystem.surface, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden)
        .accessibilityLabel("Dictionary meaning")
        .accessibilityValue(choice?.text ?? "Custom Meaning")
        .accessibilityIdentifier("vocabulary-text-dictionary-meaning")
    }

    private func sectionHeading(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func dictionaryExample(_ example: Example, candidate: Candidate, meaningID: String) -> some View {
        let key = DictionaryExamplesID(word: candidate.id, meaning: meaningID)
        let added = review?.examples[key]?.contains(example.id) == true
        let draft = try? candidate.additional(exampleID: example.id, meaning: .dictionary(meaningID),
                                             addCloze: review?.addCloze == true)
        return VStack(alignment: .leading, spacing: 6) {
            Text(example.sentence).textSelection(.enabled)
            if let translation = example.translation {
                Text(translation).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let citation = example.citation, !citation.isEmpty {
                Text(citation).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(added ? "Remove Example" : "Add Example") {
                    changeReview {
                        if added { $0.examples[key]?.remove(example.id) }
                        else { $0.examples[key, default: []].insert(example.id) }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(!added && (review?.selected.contains(candidate.id) != true || draft == nil))
                .accessibilityIdentifier("vocabulary-text-example-\(example.id)")
                Spacer(minLength: 0)
                if let draft, !added, review?.selected.contains(candidate.id) == true {
                    Text(draft.cloze ? "+2 cards" : "+1 card")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func footer(_ submission: Submission) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            if showingReview && (judgmentNotice != nil || !judgmentChanges.isEmpty) {
                VStack(alignment: .leading, spacing: 4) {
                    if let judgmentNotice {
                        Text(judgmentNotice)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let change = judgmentChanges.last { judgmentFeedback(change) }
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
            footerControls(submission)
                .padding(.horizontal)
                .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func footerControls(_ submission: Submission) -> some View {
        #if os(macOS)
        HStack(spacing: 16) {
            Button("Cancel", role: .cancel, action: requestCancel)
                .keyboardShortcut(.cancelAction)
                .disabled(isWriting)
            if showingReview {
                Button("Source Text", action: returnToSource).disabled(isWriting)
                    .focused($focusedReviewAction, equals: .source)
            }
            Spacer(minLength: 0)
            if showingReview { totals(submission) }
            if isAnalyzing { cancelAnalysisButton }
            commitButton(submission)
        }
        #else
        VStack(alignment: .leading, spacing: 8) {
            if showingReview { totals(submission) }
            if isAnalyzing { cancelAnalysisButton }
            commitButton(submission)
        }
        #endif
    }

    private func totals(_ submission: Submission) -> some View {
        let count = submission.total == 1 ? "1 card" : "\(submission.total) cards"
        return VStack(alignment: .leading, spacing: 2) {
            Text(review?.destinationDeckID == nil ? count : "Up to \(count)")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            Text("\(submission.recognition) recognition · \(submission.cloze) Cloze")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if submission.incomplete > 0 {
                Text("Complete or deselect entries with missing or invalid meanings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("vocabulary-text-card-totals")
    }

    private var cancelAnalysisButton: some View {
        Button("Stop Finding Words") {
            analysisRunID = nil
            analysisTask?.cancel()
            analysisTask = nil
        }
        .accessibilityIdentifier("vocabulary-text-cancel-analysis")
    }

    private func commitButton(_ submission: Submission) -> some View {
        let busy = isAnalyzing || isWriting
        return Button {
            if showingReview { saveSelection(submission) } else { findWords() }
        } label: {
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) }
                Text(commitTitle)
            }
            #if os(iOS)
            .frame(maxWidth: .infinity, minHeight: 32)
            #endif
        }
        .buttonStyle(.borderedProminent)
        .neoAnkiMobilePrimaryActionTint()
        #if os(macOS)
        .keyboardShortcut(.defaultAction)
        #endif
        .accessibilityIdentifier(showingReview ? "vocabulary-text-save" : "vocabulary-text-find")
        .disabled(busy || (showingReview
            ? submission.total == 0 || submission.incomplete > 0
            : !loadedLanguages || !input.hasPassage || input.learningLanguage.isEmpty || input.meaningLanguage.isEmpty))
    }

    private var commitTitle: String {
        if !showingReview { return isAnalyzing ? "Finding Words…" : "Find Words" }
        if isSaving { return "Saving Cards…" }
        if pendingJudgmentAction != nil { return "Updating Known Words…" }
        return review?.destinationDeckID == nil ? "Create Deck" : "Add Cards"
    }

    private func pairLabel(_ pair: LanguagePair) -> String {
        "\(languageName(pair.learningLanguage)) → \(languageName(pair.meaningLanguage))"
    }

    private func newDeckName(_ review: Review) -> String {
        let title = review.source.sourceTitle
        return title.isEmpty ? "Vocabulary from Text" : title
    }

    private func requestCancel() {
        dismissal.request(isDirty: hasDraft, isBusy: isWriting) {
            analysisTask?.cancel()
            onFinish()
        }
    }

    private func changeReview(_ change: (inout Review) -> Void) {
        guard !isSaving, var current = review else { return }
        change(&current)
        review = current
        saveID = UUID()
        error = nil
    }

    private func returnToSource() {
        guard !isWriting else { return }
        showingReview = false
        error = nil
    }

    private func loadLanguageOptions() async {
        do {
            let loaded = try await loadLanguages()
            try Task.checkCancellation()
            pairs = loaded
            let language = VocabularyComposerRules.initialLearningLanguage(pairs: loaded, knownWordLanguages: [],
                                                                           lastUsed: preferredLearningLanguage)
            input.learningLanguage = language
            input.meaningLanguage = VocabularyComposerRules.initialMeaningLanguage(
                learningLanguage: language, pairs: loaded, lastUsed: preferredMeaningLanguage,
                systemLanguage: VocabularyComposerRules.systemLanguage
            )
            languageLoadError = nil
        } catch is CancellationError {
            return
        } catch {
            languageLoadError = UserFacingErrorMessages.message(from: error)
        }
        loadedLanguages = true
    }

    private func findWords() {
        guard !isAnalyzing, !isWriting else { return }
        error = nil
        let sameReview = review?.source.text.trimmingCharacters(in: .whitespacesAndNewlines)
            == input.text.trimmingCharacters(in: .whitespacesAndNewlines) && review?.source.pair == input.pair
        if sameReview, pendingRestore.isEmpty {
            if review?.source != input { changeReview { $0.source = input } }
            showingReview = true
            return
        }
        let source = input
        let run = UUID()
        analysisRunID = run
        analysisTask = Task {
            defer {
                if analysisRunID == run {
                    analysisRunID = nil
                    analysisTask = nil
                }
            }
            do {
                let result = try await analyze(source.text, source.title, source.pair)
                try Task.checkCancellation()
                guard analysisRunID == run else { return }
                if sameReview {
                    appendRestoredCandidates(from: result)
                    review?.source = source
                } else {
                    _ = reconcileHiddenWords(with: result)
                    let visible = result.candidates.filter { !isHidden($0) }
                    review = Review(source: source, candidates: result.candidates,
                                    omittedCandidateCount: result.omittedCandidateCount,
                                    selected: result.defaultSelectedIDs.intersection(visible.map(\.id)),
                                    focused: visible.first?.id)
                    pendingRestore.removeAll()
                }
                saveID = UUID()
                preferredLearningLanguage = source.learningLanguage
                preferredMeaningLanguage = source.meaningLanguage
                showingReview = true
            } catch is CancellationError {
                // A dismissed source draft should not be replaced by a late result.
            } catch {
                guard !Task.isCancelled else { return }
                self.error = UserFacingErrorMessages.message(from: error)
                presentError()
            }
        }
    }

    private func mark(_ candidate: Candidate, as judgment: VocabularyJudgment) {
        guard !isWriting, !showingWord, !isHidden(candidate), let reviewID = review?.id else { return }
        let word = ReviewWordID(candidate)
        let term = candidate.term.withoutSense
        let attempt = JudgmentAttempt(word: word, judgment: judgment)
        let batchID = markIDs[attempt] ?? UUID()
        markIDs[attempt] = batchID
        pendingJudgmentAction = .mark(candidate.id, judgment)
        error = nil
        judgmentNotice = nil
        Task {
            defer { pendingJudgmentAction = nil }
            do {
                let canUndo = try await markWord(term, judgment, batchID)
                markIDs = markIDs.filter { $0.key.word != word }
                let visible = review?.candidates.filter { !isHidden($0) } ?? []
                let rows = visible.filter { !$0.hasExistingCards } + visible.filter(\.hasExistingCards)
                let next: String? = rows.firstIndex(where: { $0.id == candidate.id }).flatMap { index in
                    if rows.indices.contains(index + 1) { return rows[index + 1].id }
                    return index > 0 ? rows[index - 1].id : nil
                }
                hiddenWords.insert(word)
                if canUndo {
                    let selected = review?.selected.contains(candidate.id) == true
                    judgmentChanges.append(WordJudgmentChange(word: word, term: term, judgment: judgment,
                        reviewID: reviewID, batchID: batchID, wasSelected: selected))
                }
                changeReview {
                    $0.selected.remove(candidate.id)
                    if $0.focused == candidate.id { $0.focused = next }
                }
                let message = judgmentMessage(for: term, judgment: judgment, alreadyMarked: !canUndo)
                if !canUndo { judgmentNotice = message }
                if let next { focusRequest = FocusRequest(action: .mark(next, judgment)) }
                else { focusAfterUndo() }
                announceJudgmentChange(message)
            } catch {
                self.error = UserFacingErrorMessages.message(from: error)
                presentError()
            }
        }
    }

    private func judgmentMessage(for term: VocabularyTerm, judgment: VocabularyJudgment, alreadyMarked: Bool = false) -> String {
        let status = judgment == .ignored ? "Ignored" : "Known"
        let marking = alreadyMarked ? "is already marked" : "marked"
        return "\(term.expression) \(marking) \(status)."
    }

    private func undoLastJudgment() {
        guard !isWriting, let change = judgmentChanges.last else { return }
        pendingJudgmentAction = .undo
        error = nil
        judgmentNotice = nil
        Task {
            defer { pendingJudgmentAction = nil }
            do {
                let eligible = try await undoWordJudgment(change.term, change.batchID, change.undoID)
                judgmentChanges.removeLast()
                if eligible {
                    hiddenWords.remove(change.word)
                    await restoreJudgedRow(change)
                } else {
                    let message = "\(change.term.expression) is still known or ignored."
                    judgmentNotice = message
                    focusAfterUndo()
                    announceJudgmentChange(message)
                }
            } catch {
                self.error = UserFacingErrorMessages.message(from: error)
                presentError()
            }
        }
    }

    private func restoreJudgedRow(_ change: WordJudgmentChange) async {
        let removed = "Undid the change to \(change.term.expression)."
        guard let source = review?.source, source.pair.learningLanguage == change.word.language else {
            judgmentNotice = removed
            focusAfterUndo()
            announceJudgmentChange(removed)
            return
        }
        if review?.candidates.contains(where: { ReviewWordID($0) == change.word }) != true {
            pendingRestore.insert(change.word)
            do {
                let result = try await analyze(source.text, source.title, source.pair)
                appendRestoredCandidates(from: result)
            } catch {
                judgmentNotice = removed
                self.error = "Could not refresh the word list. Return to Source Text and choose Find Words to try again."
                presentError()
                announceJudgmentChange(removed)
                return
            }
        }
        if review?.candidates.contains(where: { ReviewWordID($0) == change.word }) == true {
            changeReview {
                if $0.id == change.reviewID && change.wasSelected { $0.selected.insert(change.word.candidateID) }
                $0.focused = change.word.candidateID
            }
            focusRequest = FocusRequest(action: .mark(change.word.candidateID, change.judgment))
            announceJudgmentChange("\(change.term.expression) is available in the preview again.")
        } else {
            judgmentNotice = removed
            focusAfterUndo()
            announceJudgmentChange(removed)
        }
    }

    private func appendRestoredCandidates(from analysis: VocabularyFromText.Analysis) {
        let restoredWords = pendingRestore.union(reconcileHiddenWords(with: analysis))
        changeReview { current in
            let existing = Set(current.candidates.map(\.id))
            let restored = analysis.candidates.filter {
                restoredWords.contains(ReviewWordID($0)) && !existing.contains($0.id) && !isHidden($0)
            }
            current.candidates.append(contentsOf: restored)
            if current.focused == nil { current.focused = restored.first?.id }
        }
        pendingRestore.removeAll()
    }

    private func reconcileHiddenWords(with analysis: VocabularyFromText.Analysis) -> Set<ReviewWordID> {
        // A fresh analysis may include a word whose judgment has since changed elsewhere.
        let available = hiddenWords.intersection(analysis.candidates.map(ReviewWordID.init))
        hiddenWords.subtract(available)
        judgmentChanges.removeAll { available.contains($0.word) }
        return available
    }

    private func focusAfterUndo() {
        if !judgmentChanges.isEmpty { focusRequest = FocusRequest(action: .undo) }
        else if review?.candidates.contains(where: { !isHidden($0) }) == true {
            focusRequest = FocusRequest(action: .selection)
        } else { focusRequest = FocusRequest(action: .source) }
    }

    private func announceJudgmentChange(_ message: String) {
        let count = prepareSubmission().total
        let total = count == 1 ? "1 card in the preview." : "\(count) cards in the preview."
        AccessibilityNotification.Announcement("\(message) \(total)").post()
    }

    private func presentError() {
        #if os(iOS)
        errorFocused = true
        #else
        if let error { AccessibilityNotification.Announcement(error).post() }
        #endif
    }

    private func meaning(for candidate: Candidate) -> MeaningSelection {
        review?.meanings[candidate.id] ?? candidate.defaultMeaning
    }

    private func sourceDisplay(_ candidate: Candidate, draft: VocabularyFromText.CardDraft?) -> AttributedString {
        guard let draft, let preview = try? VocabularySet.preview(draft.draft, cloze: false) else {
            return AttributedString(candidate.sentence)
        }
        return VocabularyComposerView.attributed(preview.reading)
    }

    private func prepareSubmission() -> Submission {
        guard let review else { return Submission() }
        var result = Submission()
        for candidate in review.candidates where review.selected.contains(candidate.id) && !isHidden(candidate) {
            do {
                let meaning = meaning(for: candidate)
                let primary = try candidate.primary(meaning: meaning, addCloze: review.addCloze)
                var draft = primary.draft
                let title = review.source.sourceTitle
                var source = primary.itemSource
                source?.title = title.isEmpty ? nil : title
                draft.source = source?.title
                var examples = [VocabularyBatchExample(draft: draft, itemSource: source, cloze: primary.cloze)]
                if let choice = candidate.dictionaryMeaning(for: meaning) {
                    let key = DictionaryExamplesID(word: candidate.id, meaning: choice.id)
                    for example in choice.examples where review.examples[key]?.contains(example.id) == true {
                        let extra = try candidate.additional(exampleID: example.id, meaning: meaning, addCloze: review.addCloze)
                        examples.append(VocabularyBatchExample(draft: extra.draft, itemSource: extra.itemSource, cloze: extra.cloze))
                    }
                }
                result.words.append(VocabularyBatchWord(examples: examples))
                result.recognition += examples.count
                result.cloze += examples.filter(\.cloze).count
            } catch {
                result.incomplete += 1
            }
        }
        return result
    }

    private func saveSelection(_ submission: Submission) {
        guard !isWriting, let review, submission.incomplete == 0, !submission.words.isEmpty else { return }
        error = nil
        let destination = review.destinationDeckID.map(VocabularyBatchDestination.existingDeck)
            ?? .newDeck(name: newDeckName(review))
        let request = VocabularyFromTextSaveRequest(id: saveID, destination: destination, words: submission.words)
        saveTask = Task {
            defer { saveTask = nil }
            do {
                savedCardCount = try await save(request)
            } catch {
                if (error as? VocabularyBatchError) == .knownWordsChanged {
                    showingReview = false
                    self.review = nil
                }
                self.error = UserFacingErrorMessages.message(from: error)
                presentError()
            }
        }
    }
}

#if os(iOS)
private struct VocabularyCandidateToggleStyle: ToggleStyle {
    let label: Text

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
                .frame(width: SharedDesignSystem.minimumTouchTarget, height: SharedDesignSystem.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(configuration.isOn ? Text("Selected") : Text("Unselected"))
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
#endif

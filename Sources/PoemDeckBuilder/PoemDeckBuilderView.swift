import NeoAnkiCore
import NeoAnkiDeckBuilderKit
import NeoAnkiTextEditing
import SwiftUI

public enum PoemDeckBuilderFeature {
    public static let descriptor = DeckBuilderDescriptor(
        id: "poem",
        title: "Poem Deck",
        subtitle: "Practice each line from the preceding context.",
        systemImage: "text.quote"
    )

    @MainActor
    public static func makeFeature(
        workspaceProvider: any DeckBuildWorkspaceProviding = SystemDeckBuildWorkspaceProvider(),
        limits: AuthoredDeckLimits = .default
    ) -> AnyDeckBuilderFeature {
        AnyDeckBuilderFeature(descriptor: descriptor) { context, onGenerated, onCancel in
            PoemDeckBuilderView(
                rootDecks: context.rootDecks,
                workspaceProvider: workspaceProvider,
                limits: limits,
                onGenerated: onGenerated,
                onCancel: onCancel
            )
        }.withPreparedView { context, onPrepared, onCancel in
            PoemDeckBuilderView(rootDecks: context.rootDecks, limits: limits,
                onPrepared: onPrepared, onCancel: onCancel)
        }
    }
}

public struct PoemDeckBuilderView: View {
    private enum Field: Hashable { case destination, author, title }
    @FocusState private var focusedField: Field?
    @AccessibilityFocusState private var errorFocused: Bool
    @State private var input = PoemDeckInput()
    @State private var errorMessage: String?
    @State private var parsedPoem = ParsedPoem(stanzas: [])
    @State private var plannedCards: [PlannedPoemCard] = []
    @State private var pendingCreation: GeneratedDeckCreation?
    @State private var generationTask: Task<Void, Never>?
    @State private var isGenerating = false
    @State private var textSession = PlainTextEditorSession()
    @State private var dismissal = DraftDismissal()
    @State private var isPreviewing = false

    private let rootDecks: [DeckBuilderDeckOption]
    private let workspaceProvider: any DeckBuildWorkspaceProviding
    private let limits: AuthoredDeckLimits
    private let onGenerated: @MainActor (GeneratedDeckBundle) -> Void
    private var onPrepared: (@MainActor (GeneratedDeckCreation) -> Void)?
    private let onCancel: @MainActor () -> Void

    public init(
        rootDecks: [DeckBuilderDeckOption],
        workspaceProvider: any DeckBuildWorkspaceProviding = SystemDeckBuildWorkspaceProvider(),
        limits: AuthoredDeckLimits = .default,
        onGenerated: @escaping @MainActor (GeneratedDeckBundle) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.rootDecks = rootDecks
        self.workspaceProvider = workspaceProvider
        self.limits = limits
        self.onGenerated = onGenerated
        self.onCancel = onCancel
    }

    public init(rootDecks: [DeckBuilderDeckOption], limits: AuthoredDeckLimits = .default,
                onPrepared: @escaping @MainActor (GeneratedDeckCreation) -> Void,
                onCancel: @escaping @MainActor () -> Void) {
        self.init(rootDecks: rootDecks, limits: limits, onGenerated: { _ in }, onCancel: onCancel)
        self.onPrepared = onPrepared
    }

    public var body: some View {
        VStack(spacing: 0) {
            Form {
                if isPreviewing {
                    Section("Preview") {
                        Text(lineSummary).font(.subheadline).foregroundStyle(.secondary)
                        Text(openingSummary).font(.caption).foregroundStyle(.secondary)
                        LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(plannedCards.enumerated()), id: \.offset) { index, card in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(card.isOpening ? "Card \(index + 1) · Opening line" : "Card \(index + 1)")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text("\(input.title.trimmingCharacters(in: .whitespacesAndNewlines)) · \(input.author.trimmingCharacters(in: .whitespacesAndNewlines))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(card.prompt).foregroundStyle(.secondary)
                                Text(card.answer)
                            }
                        }
                        }
                    }
                } else {
                Section {
                    Picker("Root Deck", selection: $input.destinationDeckID) {
                        Text("Choose a deck").tag(UUID?.none)
                        ForEach(rootDecks) { deck in
                            Text(deck.name).tag(Optional(deck.id))
                        }
                    }
                    .focused($focusedField, equals: .destination)
                    .accessibilityIdentifier("poemBuilderRootDeck")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Author").font(.subheadline).foregroundStyle(.secondary)
                    TextField("Author", text: $input.author)
                        .focused($focusedField, equals: .author)
                        .accessibilityIdentifier("poemBuilderAuthor")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Title").font(.subheadline).foregroundStyle(.secondary)
                    TextField("Title", text: $input.title)
                        .focused($focusedField, equals: .title)
                        .accessibilityIdentifier("poemBuilderTitle")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Poem text").font(.subheadline).foregroundStyle(.secondary)
                    PlainTextEditor(text: $input.text, session: textSession, label: "Poem text", identifier: "poemBuilderText")
                        .font(.body)
                        .frame(minHeight: 220)
                        .accessibilityLabel("Poem text")
                        .accessibilityIdentifier("poemBuilderText")
                    }
                    Text(lineSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Poem")
                } footer: {
                    if rootDecks.isEmpty {
                        Text("Create a root deck before building a poem deck.")
                    } else {
                        Text("The poem becomes a child of the selected deck. An opening card is included when the title differs from the first line.")
                    }
                }

                }
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityFocused($errorFocused)
                            .accessibilityIdentifier("poemBuilderError")
                    }
                }
            }
            .formStyle(.grouped)

            #if os(macOS)
            Divider()

            HStack {
                Button("Cancel", role: .cancel) {
                    requestCancel()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if isPreviewing {
                    Button("Edit Text") { isPreviewing = false }
                    Button("Add to Library", action: generate)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isGenerating)
                        .accessibilityIdentifier("poemBuilderAdd")
                } else {
                    Button("Review Cards", action: preview)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("poemBuilderPreview")
                }
            }
            .padding()
            #endif
        }
        .navigationTitle(PoemDeckBuilderFeature.descriptor.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isPreviewing {
                    Button("Import", action: generate).disabled(isGenerating).accessibilityIdentifier("poemBuilderAdd")
                } else {
                    Button("Preview", action: preview).accessibilityIdentifier("poemBuilderPreview")
                }
            }
            if isPreviewing { ToolbarItem(placement: .topBarLeading) { Button("Edit Text") { isPreviewing = false } } }
        }
        #endif
        .onDisappear { generationTask?.cancel() }
        .protectDraft(isDirty: hasDraft, isBusy: isGenerating, dismissal: dismissal)
        .onChange(of: input) { _, _ in errorMessage = nil }
        .onChange(of: input.text, initial: true) { _, text in
            parsedPoem = PoemDeckGenerator.parse(text)
            refreshPlan()
        }
        .onChange(of: input.title) { _, _ in refreshPlan() }
    }

    private var lineSummary: String { Self.lineSummary(parsedPoem, cards: plannedCards) }

    static func lineSummary(_ poem: ParsedPoem, cards: [PlannedPoemCard]) -> String {
        let count = poem.lines.count
        let stanzaCount = poem.stanzas.count
        return "\(count) lines · \(stanzaCount) \(stanzaCount == 1 ? "stanza" : "stanzas") · \(cards.count) cards"
    }

    private func refreshPlan() {
        plannedCards = PoemCardPlanner.cards(for: parsedPoem, title: input.title)
    }

    private var openingSummary: String { Self.openingSummary(plannedCards) }

    static func openingSummary(_ cards: [PlannedPoemCard]) -> String {
        cards.first?.isOpening == true
            ? "Opening-line card included."
            : "Opening-line card omitted: the title already gives the first line."
    }

    private var hasDraft: Bool {
        !input.title.isEmpty || !input.author.isEmpty || !input.text.isEmpty
    }

    private func requestCancel() {
        dismissal.request(isDirty: hasDraft, isBusy: isGenerating, action: onCancel)
    }

    private func preview() {
        if let error = Self.previewError(for: input, poem: parsedPoem) {
            errorMessage = error.localizedDescription
            switch error {
            case .missingDestinationDeck: focusedField = .destination
            case .missingTitle: focusedField = .title
            case .missingAuthor: focusedField = .author
            default: textSession.focus()
            }
            errorFocused = true
            return
        }
        errorMessage = nil
        isPreviewing = true
    }

    /// The first problem Preview reports, in form order.
    static func previewError(for input: PoemDeckInput, poem: ParsedPoem) -> PoemDeckBuilderError? {
        if input.destinationDeckID == nil { return .missingDestinationDeck }
        if input.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingTitle }
        if input.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missingAuthor }
        if poem.lines.count < 2 { return .tooFewLines }
        return nil
    }

    private func generate() {
        guard !isGenerating else { return }
        isGenerating = true
        errorMessage = nil
        let input = input
        let limits = limits
        generationTask = Task {
            defer { isGenerating = false }
            do {
                let creation = try await GeneratedDeckCreation.preparing {
                    try PoemDeckGenerator.prepare(input: input, limits: limits)
                }
                guard input == self.input else { return }
                let stable: GeneratedDeckCreation
                if let pendingCreation, pendingCreation.prepared.contentHash == creation.prepared.contentHash,
                   pendingCreation.parentDeckID == creation.parentDeckID { stable = pendingCreation }
                else { pendingCreation = creation; stable = creation }
                if let onPrepared { onPrepared(stable) }
                else { onGenerated(try creation.materialize(using: workspaceProvider)) }
            } catch is CancellationError {
                // Dismissal cancels detached validation and discards its result.
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

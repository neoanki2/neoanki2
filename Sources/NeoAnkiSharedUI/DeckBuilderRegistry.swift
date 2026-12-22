import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import PoemDeckBuilder
import ProseDeckBuilder
import SwiftUI

/// A deck builder's metadata and form. The form reports a validated creation;
/// the host persists it natively.
@MainActor
public struct AnyDeckBuilderFeature: Identifiable {
    public let descriptor: DeckBuilderDescriptor
    fileprivate let savesInView: Bool
    private let makeViewOperation: (
        DeckBuilderHostContext,
        @escaping @MainActor (GeneratedDeckCreation) -> Void,
        @escaping @MainActor () -> Void
    ) -> AnyView

    public nonisolated var id: String { descriptor.id }

    public init<Content: View>(
        descriptor: DeckBuilderDescriptor,
        savesInView: Bool = false,
        @ViewBuilder makeView: @escaping (
            DeckBuilderHostContext,
            @escaping @MainActor (GeneratedDeckCreation) -> Void,
            @escaping @MainActor () -> Void
        ) -> Content
    ) {
        self.descriptor = descriptor
        self.savesInView = savesInView
        makeViewOperation = { context, onPrepared, onCancel in
            AnyView(makeView(context, onPrepared, onCancel))
        }
    }

    public func makeView(
        context: DeckBuilderHostContext,
        onPrepared: @escaping @MainActor (GeneratedDeckCreation) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView {
        makeViewOperation(context, onPrepared, onCancel)
    }
}

/// The deck builders a shell lists, in catalog order.
@MainActor
public struct DeckBuilderRegistry {
    public let features: [AnyDeckBuilderFeature]

    public init(_ features: [AnyDeckBuilderFeature]) {
        self.features = features
    }

    public func feature(id: String) -> AnyDeckBuilderFeature? {
        features.first { $0.id == id }
    }

    /// The builders shipped with NeoAnki2. Both the Mac and iPhone/iPad shells
    /// list exactly these.
    public static var bundled: DeckBuilderRegistry { bundled(limits: .default) }

    public static func bundled(limits: GeneratedDeckLimits) -> DeckBuilderRegistry {
        DeckBuilderRegistry([
            AnyDeckBuilderFeature(descriptor: PoemDeckBuilderFeature.descriptor) { context, onPrepared, onCancel in
                PoemDeckBuilderView(rootDecks: context.rootDecks, limits: limits,
                                    onPrepared: onPrepared, onCancel: onCancel)
            },
            AnyDeckBuilderFeature(descriptor: ProseDeckBuilderFeature.descriptor) { context, onPrepared, onCancel in
                ProseDeckBuilderView(rootDecks: context.rootDecks, limits: limits,
                                     onPrepared: onPrepared, onCancel: onCancel)
            },
        ])
    }

    /// Only native libraries with vocabulary analysis and atomic storage offer this builder.
    public func includingVocabularyFromText(
        _ workflow: VocabularyFromTextWorkflow?,
        decks: [DeckBuilderDeckOption],
        onSaved: @escaping @MainActor (UUID) async -> Void
    ) -> DeckBuilderRegistry {
        guard let workflow else { return self }
        let vocabulary = AnyDeckBuilderFeature(descriptor: .init(
            id: "vocabulary-from-text", title: "Vocabulary from Text",
            subtitle: "Find words to study in a book passage or subtitles.", systemImage: "text.magnifyingglass"
        ), savesInView: true) { _, _, onFinish in
            VocabularyFromTextBuilderView(
                decks: decks,
                loadLanguages: { try await workflow.loadLanguages() },
                analyze: { try await workflow.analyze(text: $0, title: $1, pair: $2) },
                markWord: { try await workflow.markWord($0, as: $1, id: $2) },
                undoWordJudgment: { try await workflow.undoWordJudgment($0, batchID: $1, undoID: $2) },
                save: { request in
                    let added = try await workflow.save(request)
                    await onSaved(request.deckID)
                    return added
                },
                onFinish: onFinish
            )
        }
        return DeckBuilderRegistry(features + [vocabulary])
    }
}

/// Hosts one builder's form as a pushed screen: persists its validated creation,
/// shows import progress, reports a failure, and finishes on success.
public struct DeckBuilderImportHost: View {
    private let feature: AnyDeckBuilderFeature
    private let context: DeckBuilderHostContext
    private let create: @MainActor (GeneratedDeckCreation) async throws -> Void
    private let message: @MainActor (any Error) -> String
    private let onFinish: @MainActor () -> Void
    @State private var errorMessage: String?
    @State private var isImporting = false

    public init(
        feature: AnyDeckBuilderFeature,
        context: DeckBuilderHostContext,
        create: @escaping @MainActor (GeneratedDeckCreation) async throws -> Void,
        message: @escaping @MainActor (any Error) -> String,
        onFinish: @escaping @MainActor () -> Void
    ) {
        self.feature = feature
        self.context = context
        self.create = create
        self.message = message
        self.onFinish = onFinish
    }

    public var body: some View {
        if feature.savesInView {
            feature.makeView(context: context, onPrepared: { _ in }, onCancel: onFinish)
        } else {
            generatedDeckBuilder
        }
    }

    private var generatedDeckBuilder: some View {
        feature.makeView(
            context: context,
            onPrepared: { creation in
                guard !isImporting else { return }
                isImporting = true
                Task {
                    defer { isImporting = false }
                    do {
                        try await create(creation)
                        onFinish()
                    } catch { errorMessage = message(error) }
                }
            },
            onCancel: onFinish
        )
        .disabled(isImporting)
        #if os(iOS)
        .navigationBarBackButtonHidden(isImporting)
        #endif
        .interactiveDismissDisabled(isImporting)
        .overlay {
            if isImporting {
                ProgressView("Importing deck…")
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("builderImportProgress")
            }
        }
        .alert("Could Not Add Deck", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }
}

import NeoAnkiApplication
import NeoAnkiCore
import PoemDeckBuilder
import ProseDeckBuilder
import SwiftUI

/// A deck builder's metadata and form. The form reports a validated creation;
/// the host persists it natively.
@MainActor
public struct AnyDeckBuilderFeature: Identifiable {
    public let descriptor: DeckBuilderDescriptor
    private let makeViewOperation: (
        DeckBuilderHostContext,
        @escaping @MainActor (GeneratedDeckCreation) -> Void,
        @escaping @MainActor () -> Void
    ) -> AnyView

    public nonisolated var id: String { descriptor.id }

    public init<Content: View>(
        descriptor: DeckBuilderDescriptor,
        @ViewBuilder makeView: @escaping (
            DeckBuilderHostContext,
            @escaping @MainActor (GeneratedDeckCreation) -> Void,
            @escaping @MainActor () -> Void
        ) -> Content
    ) {
        self.descriptor = descriptor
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

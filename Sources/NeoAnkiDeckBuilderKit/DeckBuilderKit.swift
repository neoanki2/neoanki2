@_exported import NeoAnkiDeckBuilderCore
import SwiftUI

@MainActor
public struct AnyDeckBuilderFeature: Identifiable {
    public let descriptor: DeckBuilderDescriptor
    private let makeViewOperation: (
        DeckBuilderHostContext,
        @escaping @MainActor (GeneratedDeckCreation) -> Void,
        @escaping @MainActor () -> Void
    ) -> AnyView

    public nonisolated var id: String { descriptor.id }

    /// The view reports a validated creation; the host persists it natively.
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

@MainActor
public struct DeckBuilderRegistry {
    public let features: [AnyDeckBuilderFeature]

    public init(_ features: [AnyDeckBuilderFeature]) {
        self.features = features
    }

    public func feature(id: String) -> AnyDeckBuilderFeature? {
        features.first { $0.id == id }
    }
}

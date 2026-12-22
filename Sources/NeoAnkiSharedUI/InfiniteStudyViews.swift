import Foundation
import SwiftUI

/// Scope-home entry point for Infinite Study on both platforms.
public struct InfiniteStudyButton: View {
    private let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "infinity")
                .foregroundStyle(.secondary)
#if os(iOS)
                .font(.body.weight(.medium))
                .padding(6)
                .frame(minWidth: 30, minHeight: 30)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
                .neoAnkiTouchTarget()
#endif
        }
#if os(iOS)
        .buttonStyle(.plain)
#else
        .buttonStyle(.bordered)
        .controlSize(.large)
        .help("Infinite Study")
#endif
        .accessibilityLabel("Infinite Study")
        .accessibilityIdentifier("infiniteStudy")
    }
}

/// Shown while Infinite Study has nothing to show before `until`. The next
/// card appears on its own; Leave returns to the scope home.
public struct InfiniteStudyWaitingView: View {
    private let until: Date
    private let onLeave: () -> Void

    public init(until: Date, onLeave: @escaping () -> Void) {
        self.until = until
        self.onLeave = onLeave
    }

    public var body: some View {
        ContentUnavailableView {
            Label("Waiting for the Next Card", systemImage: "hourglass")
        } description: {
            Text("The next card is ready at \(until.formatted(date: .omitted, time: .shortened)). It appears here on its own.")
        } actions: {
            Button("Leave", action: onLeave)
                .accessibilityIdentifier("infiniteStudyLeave")
        }
        .accessibilityIdentifier("infiniteStudyWaiting")
    }
}

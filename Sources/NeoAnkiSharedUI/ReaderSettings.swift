import Foundation
import NeoAnkiCore
import SwiftUI

/// Reader preferences shared by study cards, previews, and lessons on every
/// platform. Values live in `UserDefaults`, so every text view follows a
/// change immediately.
public enum ReaderSettings {
    /// Shows every on-demand reading without a tap. Off by default.
    public static let showAllReadingsKey = "reader.showAllReadings"
}

/// Which ruby readings in one run of text are visible. Readings marked
/// `.always` are always drawn; `.onDemand` readings appear when the reader
/// taps that word, or everywhere when "Show all readings" is on.
public struct RubyReadingVisibility: Equatable, Sendable {
    /// Indices into the rendered spans whose on-demand reading was revealed.
    public private(set) var revealed: Set<Int>

    public init(revealed: Set<Int> = []) {
        self.revealed = revealed
    }

    public func showsReading(of span: Span, at index: Int, showsAll: Bool) -> Bool {
        guard let ruby = span.ruby else { return false }
        switch ruby.visibility {
        case .always: return true
        case .onDemand: return showsAll || revealed.contains(index)
        }
    }

    /// True when the span's reading waits for a tap.
    public static func isOnDemand(_ span: Span) -> Bool {
        span.ruby?.visibility == .onDemand
    }

    /// Reveals or hides one word's on-demand reading. Returns false when the
    /// span has no on-demand reading, so the tap can fall through to a link.
    @discardableResult
    public mutating func toggle(_ index: Int, in spans: [Span]) -> Bool {
        guard spans.indices.contains(index), Self.isOnDemand(spans[index]) else { return false }
        if revealed.remove(index) == nil { revealed.insert(index) }
        return true
    }

    /// Reveals every on-demand reading, or hides them all when every one is
    /// already shown. Backs the accessibility action.
    public mutating func toggleAll(in spans: [Span]) {
        let onDemand = Set(spans.indices.filter { Self.isOnDemand(spans[$0]) })
        revealed = onDemand.isSubset(of: revealed) ? [] : onDemand
    }

    public func allRevealed(in spans: [Span]) -> Bool {
        spans.indices.filter { Self.isOnDemand(spans[$0]) }.allSatisfy(revealed.contains)
    }
}

/// The "Show all readings" switch. Hosts place it in their reader or study
/// settings; the stored value is shared with every rendered reading.
public struct ShowAllReadingsToggle: View {
    @AppStorage(ReaderSettings.showAllReadingsKey) private var showsAllReadings = false

    public init() {}

    public var body: some View {
        Toggle("Show all readings", isOn: $showsAllReadings)
            .accessibilityIdentifier("reader-show-all-readings")
            .accessibilityHint("Shows readings that otherwise appear when you tap a word.")
    }
}

/// A settings section with the shared reader preferences.
public struct ReaderSettingsSection: View {
    public init() {}

    public var body: some View {
        Section("Reading") {
            ShowAllReadingsToggle()
            Text("Some readings stay hidden until you tap or click the word. Turn this on to show them all.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

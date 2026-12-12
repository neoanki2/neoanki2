import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Where an item came from, with an optional removal action. The link opens
/// in the default browser; removal never changes the item's fields or cards.
public struct ItemSourceSection: View {
    private let presentation: ItemSourcePresentation
    private let onRemove: (() -> Void)?
    @State private var confirmsRemoval = false

    public init(source: ItemSource, onRemove: (() -> Void)? = nil) {
        presentation = ItemSourcePresentation(source)
        self.onRemove = onRemove
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let link = presentation.openLink {
                Link(destination: link) {
                    Label(presentation.heading, systemImage: "link")
                }
                .accessibilityIdentifier("itemSourceLink")
                .accessibilityHint(presentation.openTitle ?? "")
            } else {
                Label(presentation.heading, systemImage: "text.quote")
            }
            if let host = presentation.host {
                Text(host).font(.caption).foregroundStyle(.secondary)
            }
            if let excerpt = presentation.excerpt {
                Text("“\(excerpt)”")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            HStack {
                if let title = presentation.openTitle, let link = presentation.openLink {
                    Link(title, destination: link).accessibilityIdentifier("itemSourceMoment")
                } else if let position = presentation.position { Text(position) }
                Text("Saved \(presentation.capturedAt.formatted(date: .abbreviated, time: .omitted))")
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            if let onRemove {
                Button("Remove Source", role: .destructive) { confirmsRemoval = true }
                    .accessibilityIdentifier("removeItemSource")
                    .confirmationDialog("Remove this item's source?", isPresented: $confirmsRemoval) {
                        Button("Remove Source", role: .destructive, action: onRemove)
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The item's fields and cards stay the same.")
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("itemSource")
    }
}

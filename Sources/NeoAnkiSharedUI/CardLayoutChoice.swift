import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

struct CardLayoutChoice: View {
    let layout: CardLayoutID
    let isSelected: Bool
    let isRecommended: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                CardLayoutThumbnail(layout: layout)
                    .frame(height: 64)
                HStack(spacing: 4) {
                    Text(layout.displayName).font(.caption)
                    if isRecommended {
                        Image(systemName: "sparkles")
                            .accessibilityLabel("Recommended")
                    }
                }
                .lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 96)
            .padding(6)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(layout.displayName) layout")
        .accessibilityValue(isSelected ? "Selected" : (isRecommended ? "Recommended" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(ItemTypeStudioAccessibilityID.layout(layout))
    }
}

private struct CardLayoutThumbnail: View {
    let layout: CardLayoutID

    var body: some View {
        GeometryReader { proxy in
            let descriptor = CardWireframeDescriptor.descriptor(for: layout)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(.background)
                ForEach(descriptor.holes) { hole in
                    let frame = hole.thumbnailFrame
                    RoundedRectangle(cornerRadius: 2)
                        .fill(hole.hole == .answer ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.32))
                        .frame(
                            width: proxy.size.width * frame.width,
                            height: proxy.size.height * frame.height
                        )
                        .offset(
                            x: proxy.size.width * frame.x,
                            y: proxy.size.height * frame.y
                        )
                }
            }
        }
        .accessibilityHidden(true)
    }
}

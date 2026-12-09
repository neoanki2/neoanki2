import SwiftUI

/// Short labels fit beneath the question without pushing the prompt out of view.
public struct StudyChoiceLayout<Choice: View>: View {
    let options: [String]
    let choice: (Int, String, Bool) -> Choice

    public init(options: [String], @ViewBuilder choice: @escaping (Int, String, Bool) -> Choice) {
        self.options = options
        self.choice = choice
    }

    public var body: some View {
        if options.count > 4, options.allSatisfy({ $0.count <= 4 && !$0.contains(where: \.isWhitespace) }) {
            let split = (options.count + 1) / 2
            ViewThatFits(in: .horizontal) {
                row(options.indices)
                VStack(spacing: SharedDesignSystem.compactSpacing) {
                    row(0..<split)
                    row(split..<options.count)
                }
                fullWidthOptions
            }
        } else {
            fullWidthOptions
        }
    }

    private func row(_ indices: Range<Int>) -> some View {
        HStack(spacing: SharedDesignSystem.compactSpacing) {
            ForEach(indices, id: \.self) { index in
                choice(index, options[index], true)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var list: some View {
        VStack(spacing: SharedDesignSystem.compactSpacing) {
            ForEach(options.indices, id: \.self) { index in
                choice(index, options[index], false)
            }
        }
    }

    @ViewBuilder
    private var fullWidthOptions: some View {
        #if os(macOS)
        if options.count > 4 {
            ScrollView { list }
                .frame(maxHeight: 4 * (SharedDesignSystem.minimumTouchTarget + SharedDesignSystem.compactSpacing))
        } else {
            list
        }
        #else
        list
        #endif
    }
}

public struct CompactStudyChoiceLabel: View {
    let title: String
    let shortcut: Int?
    let isSelected: Bool

    public init(_ title: String, shortcut: Int? = nil, isSelected: Bool) {
        self.title = title
        self.shortcut = shortcut
        self.isSelected = isSelected
    }

    public var body: some View {
        VStack(spacing: 2) {
            if let shortcut {
                Text(shortcut.formatted())
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.body.weight(.semibold))
        }
        .padding(.horizontal, SharedDesignSystem.compactSpacing)
        .frame(minWidth: SharedDesignSystem.minimumTouchTarget,
               minHeight: SharedDesignSystem.minimumTouchTarget)
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.semibold))
                    .padding(3)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

public extension View {
    @ViewBuilder
    func studyChoiceButtonStyle(compact: Bool, selected: Bool) -> some View {
        if compact {
            buttonStyle(CompactStudyChoiceStyle(isSelected: selected))
        } else {
            buttonStyle(.bordered)
        }
    }
}

private struct CompactStudyChoiceStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .background(isSelected ? Color.accentColor.opacity(0.12) : SharedDesignSystem.surface, in: shape)
            .overlay {
                shape.strokeBorder(isSelected ? .accentColor : outline)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.5)
            .opacity(configuration.isPressed ? 0.72 : 1)
    }

    private var outline: Color {
        contrast == .increased ? .primary : SharedDesignSystem.separator
    }
}

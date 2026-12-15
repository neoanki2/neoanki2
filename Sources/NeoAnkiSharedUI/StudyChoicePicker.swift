import NeoAnkiFeatures
import NeoAnkiTextEditing
import SwiftUI

/// The one answer control for every multiple-choice card, on Mac and iOS.
/// It sits in the footer slot, where the grade buttons appear next. Choosing
/// an option checks it immediately; "I don't know" reveals the answer without
/// a response. The arrangement follows the labels (`StudyChoiceArrangement`)
/// and falls back toward a list when the footer is too narrow.
public struct StudyChoicePicker: View {
    let options: [String]
    let arrangement: StudyChoiceArrangement
    /// Mac: number keys 1–9 choose and 0 means "I don't know".
    let showsShortcuts: Bool
    let shortcutsEnabled: Bool
    let choose: (String) -> Void
    let decline: () -> Void

    /// A tile is at least a comfortable square target.
    static let tileSide: CGFloat = 48
    /// More options than this scroll instead of taking height from the card.
    static let visibleListRows = 4

    public init(
        options: [String],
        arrangement: StudyChoiceArrangement,
        showsShortcuts: Bool,
        shortcutsEnabled: Bool = true,
        choose: @escaping (String) -> Void,
        decline: @escaping () -> Void
    ) {
        self.options = options
        self.arrangement = arrangement
        self.showsShortcuts = showsShortcuts
        self.shortcutsEnabled = shortcutsEnabled
        self.choose = choose
        self.decline = decline
    }

    public var body: some View {
        VStack(spacing: SharedDesignSystem.compactSpacing) {
            switch arrangement {
            case .tiles:
                let split = (options.count + 1) / 2
                ViewThatFits(in: .horizontal) {
                    tileRow(options.indices)
                    // A phone fits seven note names at the minimum touch target.
                    tileRow(options.indices, side: SharedDesignSystem.minimumTouchTarget, spacing: 6)
                    VStack(spacing: SharedDesignSystem.compactSpacing) {
                        tileRow(0 ..< split)
                        tileRow(split ..< options.count)
                    }
                    list
                }
            case .grid:
                ViewThatFits(in: .horizontal) {
                    grid
                    list
                }
            case .list:
                list
            }
            declineButton
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("studyChoicePicker")
    }

    private func tileRow(_ indices: Range<Int>, side: CGFloat = Self.tileSide,
                         spacing: CGFloat = SharedDesignSystem.compactSpacing) -> some View {
        EqualWidthRow(spacing: spacing) {
            ForEach(indices, id: \.self) { index in
                option(index) {
                    VStack(spacing: 2) {
                        if showsShortcuts && index < 9 {
                            Text(shortcutLabel(index))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(options[index])
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, side < Self.tileSide ? 6 : 10)
                    .frame(minWidth: side, maxWidth: .infinity, minHeight: Self.tileSide)
                }
            }
        }
        .fixedSize()
    }

    private var grid: some View {
        Grid(horizontalSpacing: SharedDesignSystem.compactSpacing, verticalSpacing: SharedDesignSystem.compactSpacing) {
            ForEach(Array(stride(from: 0, to: options.count, by: 2)), id: \.self) { start in
                GridRow {
                    rowOption(start).lineLimit(1)
                    if start + 1 < options.count {
                        rowOption(start + 1).lineLimit(1)
                    } else {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
        .frame(maxWidth: Self.maximumWidth)
    }

    @ViewBuilder
    private var list: some View {
        let rows = VStack(spacing: SharedDesignSystem.compactSpacing) {
            ForEach(options.indices, id: \.self) { index in
                rowOption(index)
            }
        }
        if options.count > Self.visibleListRows {
            ScrollView { rows }
                .frame(maxHeight: CGFloat(Self.visibleListRows)
                    * (SharedDesignSystem.minimumTouchTarget + SharedDesignSystem.compactSpacing))
                .frame(maxWidth: Self.maximumWidth)
        } else {
            rows.frame(maxWidth: Self.maximumWidth)
        }
    }

    private func rowOption(_ index: Int) -> some View {
        option(index) {
            HStack(spacing: 10) {
                if showsShortcuts && index < 9 {
                    Text(shortcutLabel(index))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .overlay {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(SharedDesignSystem.separator)
                        }
                        .accessibilityHidden(true)
                }
                Text(options[index])
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: SharedDesignSystem.minimumTouchTarget)
        }
    }

    private func option<Label: View>(_ index: Int, @ViewBuilder label: () -> Label) -> some View {
        let value = options[index]
        return Button { choose(value) } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(StudyChoiceButtonStyle())
        .editingShortcut(index < 9 ? KeyEquivalent(Character(shortcutLabel(index))) : " ", modifiers: [],
                         isEnabled: shortcutsEnabled && index < 9) {
            choose(value)
        }
        .help(showsShortcuts && index < 9 ? "Choose \(value) (\(shortcutLabel(index)))" : "Choose \(value)")
        .accessibilityLabel("Option \(index + 1), \(value)")
        .accessibilityHint("Checks this answer")
        .accessibilityIdentifier("choiceOption\(index)")
    }

    private var declineButton: some View {
        Button(action: decline) {
            HStack(spacing: 6) {
                #if os(macOS)
                Image(systemName: "questionmark.circle")
                    .accessibilityHidden(true)
                #endif
                Text("I don’t know")
                if showsShortcuts {
                    Text("0")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4).strokeBorder(SharedDesignSystem.separator)
                        }
                        .accessibilityHidden(true)
                }
            }
            #if os(macOS)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(minHeight: 28)
            #else
            .foregroundStyle(.tint)
            .frame(minHeight: SharedDesignSystem.minimumTouchTarget)
            #endif
            .padding(.horizontal, SharedDesignSystem.compactSpacing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .editingShortcut("0", modifiers: [], isEnabled: shortcutsEnabled, action: decline)
        .help("Show the answer without choosing (0)")
        .accessibilityHint("Shows the answer and counts this card as missed")
        .accessibilityIdentifier("declineChoice")
    }

    private func shortcutLabel(_ index: Int) -> String { String(index + 1) }

    /// Rows and grids stay readable instead of stretching across wide windows.
    static let maximumWidth: CGFloat = 600
}

/// Tiles share the widest label's width so a row reads as one set.
private struct EqualWidthRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = sizes.map(\.width).max() ?? 0
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: width * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = (bounds.width - spacing * CGFloat(subviews.count - 1)) / CGFloat(subviews.count)
        var x = bounds.minX
        for subview in subviews {
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// A quiet surface that highlights under the pointer and dims while pressed.
private struct StudyChoiceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StudyChoiceButtonBody(configuration: configuration)
    }
}

private struct StudyChoiceButtonBody: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    let configuration: ButtonStyleConfiguration

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let highlighted = isHovered || configuration.isPressed
        configuration.label
            .background(highlighted ? Color.accentColor.opacity(0.14) : SharedDesignSystem.surface, in: shape)
            .overlay {
                shape.strokeBorder(highlighted ? Color.accentColor : outline)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.5)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onHover { isHovered = $0 && isEnabled }
    }

    private var outline: Color {
        contrast == .increased ? .primary : SharedDesignSystem.separator
    }
}

import NeoAnkiApplication
import SwiftUI

private struct NeoAnkiAccessibilityReduceMotionOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

public extension EnvironmentValues {
    /// Isolated UI tests can exercise motion-sensitive paths without relying
    /// on undocumented SwiftUI keys. Production leaves this nil and follows
    /// the user's system Reduce Motion preference.
    var neoAnkiAccessibilityReduceMotionOverride: Bool? {
        get { self[NeoAnkiAccessibilityReduceMotionOverrideKey.self] }
        set { self[NeoAnkiAccessibilityReduceMotionOverrideKey.self] = newValue }
    }
}

/// Cross-platform semantic tokens. It intentionally uses system colors and
/// text styles so Dynamic Type, contrast, and platform appearance remain native.
public enum SharedDesignSystem {
    public static let readingColumnMax: CGFloat = 600
    public static let minimumTouchTarget: CGFloat = 44
    public static let compactSpacing: CGFloat = 8
    public static let standardSpacing: CGFloat = 16
    public static let sectionSpacing: CGFloat = 24

    public static var accent: Color { .accentColor }

    /// One blue hue with enough contrast for action text in both appearances.
    public static func mobileTint(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.40, green: 0.65, blue: 1)
            : mobilePrimaryActionFill
    }

    /// The fill behind white labels on filled mobile actions, in either appearance.
    public static let mobilePrimaryActionFill = Color(red: 0.12, green: 0.38, blue: 0.72)

    /// A label color over the fill it is drawn on. `SharedDesignSystemContrastTests`
    /// checks every pair the shared views draw against WCAG AA.
    public struct TextOnFill: Sendable {
        public let foreground: Color
        public let fill: Color
    }

    /// The Card setup editor's empty-hole button. Increased contrast inverts
    /// it to solid black and white.
    public static func emptyHoleColors(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> TextOnFill {
        contrast == .increased
            ? TextOnFill(foreground: colorScheme == .dark ? .black : .white,
                         fill: colorScheme == .dark ? .white : .black)
            : TextOnFill(foreground: .primary, fill: Color.accentColor.opacity(0.12))
    }

    /// Word Capture's Add action. The native prominent style dims a disabled
    /// label below contrast requirements in Dark Mode, so both states are explicit.
    public static func captureActionColors(isEnabled: Bool) -> TextOnFill {
        isEnabled
            ? TextOnFill(foreground: .white, fill: mobileTint(for: .light))
            : TextOnFill(foreground: .primary, fill: Color.primary.opacity(0.08))
    }
    public static var surface: Color { Color.primary.opacity(0.045) }
    public static var separator: Color { Color.primary.opacity(0.12) }
}

public struct AdaptiveReadingColumn<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .frame(maxWidth: SharedDesignSystem.readingColumnMax)
            .padding(.horizontal, horizontalSizeClass == .compact ? 16 : 24)
            .frame(maxWidth: .infinity)
    }
}

public extension View {
    /// Filled mobile actions keep white labels legible in either appearance.
    @ViewBuilder
    func neoAnkiMobilePrimaryActionTint() -> some View {
        #if os(iOS)
        tint(SharedDesignSystem.mobilePrimaryActionFill)
        #else
        self
        #endif
    }

    func neoAnkiTouchTarget() -> some View {
        frame(
            minWidth: SharedDesignSystem.minimumTouchTarget,
            minHeight: SharedDesignSystem.minimumTouchTarget
        )
        .contentShape(Rectangle())
    }
}

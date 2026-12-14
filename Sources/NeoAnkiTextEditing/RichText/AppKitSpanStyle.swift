#if os(macOS)
import AppKit
import NeoAnkiCore
import SwiftUI

/// Mac fonts and colors for rich-text spans at a base point size.
public struct AppKitSpanStyle: SpanVisualStyle {
    /// The editor's body size, which follows the system text-size setting.
    public static var defaultPointSize: CGFloat {
        NSFont.preferredFont(forTextStyle: .body).pointSize
    }

    public var pointSize: CGFloat

    public init(pointSize: CGFloat = AppKitSpanStyle.defaultPointSize) {
        self.pointSize = pointSize
    }

    public func font(for span: Span) -> NSFont {
        let size = pointSize * Self.sizeMultiplier(for: span.textSize)
        let weight: NSFont.Weight = span.styles.contains(.bold) ? .bold : .regular
        var font = span.styles.contains(.code)
            ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        if span.styles.contains(.italic) {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        return font
    }

    public func foregroundColor(for color: Span.TextColor?) -> NSColor {
        color.flatMap { Self.adaptiveTextColors[$0] } ?? .textColor
    }

    public var linkColor: NSColor { .linkColor }
    public var highlightBackground: NSColor { .findHighlightColor }
    public var codeBackground: NSColor { .controlBackgroundColor }

    public func verticalPositionAttributes(for style: Span.Style) -> [NSAttributedString.Key: Any] {
        [.superscript: style == .superscript ? 1 : -1]
    }

    public static func sizeMultiplier(for size: Span.TextSize?) -> CGFloat {
        switch size {
        case .small: 0.85
        case .large: 1.25
        case nil: 1
        }
    }

    private static let adaptiveTextColors: [Span.TextColor: NSColor] = Dictionary(
        uniqueKeysWithValues: Span.TextColor.allCases.map { color in
            (color, contrastSafeTextColor(from: SpanAttributes.systemColor(for: color)))
        }
    )

    /// Resolves per appearance, darkening or lightening a system color until it
    /// meets 4.5:1 contrast against the text background.
    private static func contrastSafeTextColor(from systemColor: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var base = systemColor
            var background = NSColor.textBackgroundColor
            appearance.performAsCurrentDrawingAppearance {
                base = systemColor.usingColorSpace(.sRGB) ?? systemColor
                background = NSColor.textBackgroundColor.usingColorSpace(.sRGB)
                    ?? .textBackgroundColor
            }
            guard contrastRatio(base, background) < 4.5 else { return base }

            let black = NSColor.black
            let white = NSColor.white
            let target = contrastRatio(black, background) >= contrastRatio(white, background)
                ? black
                : white
            for step in 1...20 {
                let fraction = CGFloat(step) / 20
                if let candidate = base.blended(withFraction: fraction, of: target),
                   contrastRatio(candidate, background) >= 4.5 {
                    return candidate
                }
            }
            return target
        }
    }

    private static func contrastRatio(_ first: NSColor, _ second: NSColor) -> CGFloat {
        let lighter = max(relativeLuminance(first), relativeLuminance(second))
        let darker = min(relativeLuminance(first), relativeLuminance(second))
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045
                ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
}

/// The Mac shell's entry points for span rendering and editing.
public enum SpanFormatting {
    public static var defaultTypingAttributes: [NSAttributedString.Key: Any] {
        SpanAttributes.attributes(for: Span(""), style: AppKitSpanStyle())
    }

    public static func attributedString(
        from spans: [Span],
        pointSize: CGFloat = AppKitSpanStyle.defaultPointSize
    ) -> NSAttributedString {
        SpanAttributes.attributedString(from: spans, style: AppKitSpanStyle(pointSize: pointSize))
    }

    public static func swiftUIAttributedString(
        from spans: [Span],
        pointSize: CGFloat = AppKitSpanStyle.defaultPointSize
    ) -> AttributedString {
        spans.reduce(into: AttributedString()) { value, span in
            var part = AttributedString(attributedString(from: [span], pointSize: pointSize))
            part.languageIdentifier = SpanAttributes.accessibilityLanguageTag(from: span.language)
            value.append(part)
        }
    }

    public static func spans(from attributedString: NSAttributedString) -> [Span] {
        SpanAttributes.spans(from: attributedString)
    }

    public static func plainText(from spans: [Span]) -> String {
        SpanAttributes.plainText(from: spans)
    }

    public static func mergeAdjacent(_ spans: [Span]) -> [Span] {
        SpanAttributes.mergeAdjacent(spans)
    }

    public static func testingDescription(from spans: [Span]) -> String {
        SpanAttributes.testingDescription(from: spans)
    }

    public static func nsColor(for color: Span.TextColor) -> NSColor {
        AppKitSpanStyle().foregroundColor(for: color)
    }
}
#endif

#if os(iOS)
import NeoAnkiCore
import UIKit

/// iPhone/iPad fonts and colors for rich-text spans. Sizes follow Dynamic Type
/// through text styles rather than fixed point sizes.
public struct UIKitSpanStyle: SpanVisualStyle {
    public var textStyle: UIFont.TextStyle
    public var traits: UITraitCollection?

    public init(textStyle: UIFont.TextStyle = .body, traits: UITraitCollection? = nil) {
        self.textStyle = textStyle
        self.traits = traits
    }

    public func font(for span: Span) -> UIFont {
        var symbolicTraits: UIFontDescriptor.SymbolicTraits = []
        if span.styles.contains(.bold) { symbolicTraits.insert(.traitBold) }
        if span.styles.contains(.italic) { symbolicTraits.insert(.traitItalic) }
        let style: UIFont.TextStyle = switch span.textSize {
        case .large: .title3
        case .small: .footnote
        case nil: textStyle
        }
        let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        let descriptor = span.styles.contains(.code)
            ? base.fontDescriptor.withDesign(.monospaced) ?? base.fontDescriptor
            : base.fontDescriptor
        return descriptor.withSymbolicTraits(symbolicTraits).map { UIFont(descriptor: $0, size: 0) } ?? base
    }

    public func foregroundColor(for color: Span.TextColor?) -> UIColor {
        color.map(SpanAttributes.systemColor(for:)) ?? .label
    }

    public var linkColor: UIColor { .link }
    public var highlightBackground: UIColor { UIColor.systemYellow.withAlphaComponent(0.3) }
    public var codeBackground: UIColor { .tertiarySystemFill }

    public func verticalPositionAttributes(for style: Span.Style) -> [NSAttributedString.Key: Any] {
        [.baselineOffset: style == .superscript
            ? SpanAttributes.superscriptBaselineOffset
            : SpanAttributes.subscriptBaselineOffset]
    }
}
#endif

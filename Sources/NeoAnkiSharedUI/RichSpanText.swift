import Foundation
import NeoAnkiCore
import NeoAnkiTextEditing
import SwiftUI

/// BCP 47 language tags for VoiceOver pronunciation of field text.
public enum LanguageMetadata {
    public static func attributedString(_ text: String, language: String?) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.languageIdentifier = accessibilityTag(from: language)
        return attributed
    }

    public static func accessibilityTag(from language: String?) -> String? {
        SpanAttributes.accessibilityLanguageTag(from: language)
    }
}

/// SwiftUI `Text` content for persisted rich spans. Links pass the editors'
/// `SpanAttributes.validatedURL` check, so a stored `javascript:` or `file:`
/// link renders as plain text, never as a tappable URL.
public enum RichSpanText {
    public static func attributed(_ spans: [Span]) -> AttributedString {
        spans.reduce(into: AttributedString()) { result, span in
            var value = AttributedString(span.text)
            var intent: InlinePresentationIntent = []
            if span.styles.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if span.styles.contains(.italic) { intent.insert(.emphasized) }
            if !intent.isEmpty { value.inlinePresentationIntent = intent }
            if span.styles.contains(.underline) { value.underlineStyle = .single }
            if span.styles.contains(.strikethrough) { value.strikethroughStyle = .single }
            if span.styles.contains(.highlight) { value.backgroundColor = .yellow.opacity(0.35) }
            if span.styles.contains(.code) { value.font = .system(.body, design: .monospaced) }
            if span.styles.contains(.superscript) { value.baselineOffset = SpanAttributes.superscriptBaselineOffset }
            if span.styles.contains(.subscriptText) { value.baselineOffset = SpanAttributes.subscriptBaselineOffset }
            if let color = span.textColor { value.foregroundColor = semanticColor(color) }
            if let size = span.textSize { value.font = size == .large ? .title3 : .caption }
            if let url = SpanAttributes.validatedURL(span.link) { value.link = url }
            value.languageIdentifier = LanguageMetadata.accessibilityTag(from: span.language)
            result.append(value)
        }
    }

    private static func semanticColor(_ color: Span.TextColor) -> Color {
        switch color {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .mint: .mint
        case .teal: .teal
        case .cyan: .cyan
        case .blue: .blue
        case .indigo: .indigo
        case .purple: .purple
        case .pink: .pink
        case .brown: .brown
        case .gray: .gray
        }
    }
}

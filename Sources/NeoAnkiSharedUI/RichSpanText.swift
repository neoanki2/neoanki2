import Foundation
import NeoAnkiCore
import SwiftUI

/// BCP 47 language tags for VoiceOver pronunciation of field text.
public enum LanguageMetadata {
    public static func attributedString(_ text: String, language: String?) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.languageIdentifier = accessibilityTag(from: language)
        return attributed
    }

    public static func accessibilityTag(from language: String?) -> String? {
        guard let language else { return nil }
        let tag = language
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        guard !tag.isEmpty, tag.count <= 35 else { return nil }

        let parts = tag.split(separator: "-", omittingEmptySubsequences: false)
        guard let primary = parts.first,
              (2 ... 8).contains(primary.count),
              primary.allSatisfy(\.isLetter),
              parts.dropFirst().allSatisfy({
                  (1 ... 8).contains($0.count) && $0.allSatisfy { $0.isLetter || $0.isNumber }
              }) else {
            return nil
        }
        return tag
    }
}

/// SwiftUI `Text` content for persisted rich spans. Links pass the same
/// `RichTextValidation.isValidLink` check as the editors, so a stored
/// `javascript:` or `file:` link renders as plain text, never as a tappable URL.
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
            if span.styles.contains(.superscript) { value.baselineOffset = 5 }
            if span.styles.contains(.subscriptText) { value.baselineOffset = -3 }
            if let color = span.textColor { value.foregroundColor = semanticColor(color) }
            if let size = span.textSize { value.font = size == .large ? .title3 : .caption }
            if let link = span.link, RichTextValidation.isValidLink(link), let url = URL(string: link) {
                value.link = url
            }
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

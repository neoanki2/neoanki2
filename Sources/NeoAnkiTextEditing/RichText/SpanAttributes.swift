import Foundation
import NeoAnkiCore
#if os(macOS)
import AppKit
public typealias SpanPlatformFont = NSFont
public typealias SpanPlatformColor = NSColor
#else
import UIKit
public typealias SpanPlatformFont = UIFont
public typealias SpanPlatformColor = UIColor
#endif

/// A platform's fonts and colors for rich-text spans. It answers only *how a
/// style looks*; which attribute carries which semantic style, and how a
/// native string is read back into spans, is decided once in `SpanAttributes`.
public protocol SpanVisualStyle {
    /// The run's font, including bold/italic traits, monospacing for `.code`,
    /// and the relative `Span.TextSize`.
    func font(for span: Span) -> SpanPlatformFont
    /// The text color for a semantic color, or the default text color for `nil`.
    func foregroundColor(for color: Span.TextColor?) -> SpanPlatformColor
    var linkColor: SpanPlatformColor { get }
    var highlightBackground: SpanPlatformColor { get }
    var codeBackground: SpanPlatformColor { get }
    /// Native baseline attributes for `.superscript` or `.subscriptText`.
    func verticalPositionAttributes(for style: Span.Style) -> [NSAttributedString.Key: Any]
}

/// The rich-text span rules shared by the AppKit and UIKit editors.
///
/// Every semantic property that a platform draws ambiguously (a color, a
/// scaled point size, a background, a baseline shift) is also stored as an
/// explicit run attribute, so reading a native string back never guesses from
/// RGB values or point sizes. Native text systems carry custom run attributes
/// through typing, so edited runs keep their semantics. Bold, italic,
/// underline, strikethrough and links are read from their native attributes.
public enum SpanAttributes {
    public static let textColorKey = NSAttributedString.Key("NeoAnki.span.textColor")
    public static let textSizeKey = NSAttributedString.Key("NeoAnki.span.textSize")
    public static let codeKey = NSAttributedString.Key("NeoAnki.span.code")
    public static let highlightKey = NSAttributedString.Key("NeoAnki.span.highlight")
    /// `Span.Style.superscript` or `.subscriptText` raw value.
    public static let verticalPositionKey = NSAttributedString.Key("NeoAnki.span.verticalPosition")

    /// Baseline shifts for platforms (and SwiftUI text) that draw sub- and
    /// superscripts with an offset rather than a native script attribute.
    public static let superscriptBaselineOffset: CGFloat = 5
    public static let subscriptBaselineOffset: CGFloat = -3

    // MARK: Spans → native

    public static func attributedString(from spans: [Span], style: some SpanVisualStyle) -> NSAttributedString {
        spans.reduce(into: NSMutableAttributedString()) { result, span in
            result.append(NSAttributedString(string: span.text, attributes: attributes(for: span, style: style)))
        }
    }

    public static func attributes(for span: Span, style: some SpanVisualStyle) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.font(for: span),
            .foregroundColor: style.foregroundColor(for: span.textColor),
        ]
        if let color = span.textColor { attributes[textColorKey] = color.rawValue }
        if let size = span.textSize { attributes[textSizeKey] = size.rawValue }
        if let ruby = span.ruby { attributes[RubyEditorRun.key] = RubyEditorRun(base: span.text, annotation: ruby) }
        if let language = span.language { attributes[RubyEditorRun.languageKey] = language }
        if span.styles.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if span.styles.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        // `Span` normalizes highlight over code, so at most one background applies.
        if span.styles.contains(.highlight) {
            attributes[highlightKey] = true
            attributes[.backgroundColor] = style.highlightBackground
        } else if span.styles.contains(.code) {
            attributes[codeKey] = true
            attributes[.backgroundColor] = style.codeBackground
        }
        // `Span` likewise normalizes superscript over subscript.
        for position in [Span.Style.superscript, .subscriptText] where span.styles.contains(position) {
            attributes[verticalPositionKey] = position.rawValue
            attributes.merge(style.verticalPositionAttributes(for: position)) { _, new in new }
            break
        }
        if let url = validatedURL(span.link) {
            attributes[.link] = url
            if span.textColor == nil { attributes[.foregroundColor] = style.linkColor }
        }
        return attributes
    }

    // MARK: Native → spans

    /// Reads a native string back into merged spans. Inline attachments are
    /// outside NeoAnki's portable rich-text model and are dropped, as are
    /// links that fail `RichTextValidation.isValidLink`.
    public static func spans(from value: NSAttributedString) -> [Span] {
        guard value.length > 0 else { return [] }
        var spans: [Span] = []
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, range, _ in
            guard attributes[.attachment] == nil else { return }
            let text = (value.string as NSString).substring(with: range)
            guard !text.isEmpty else { return }
            spans.append(span(text, attributes: attributes))
        }
        return mergeAdjacent(spans)
    }

    /// The span one run of `attributes` describes.
    public static func span(_ text: String, attributes: [NSAttributedString.Key: Any]) -> Span {
        var styles: Set<Span.Style> = []
        let traits = fontTraits(attributes[.font])
        if traits.bold { styles.insert(.bold) }
        if traits.italic { styles.insert(.italic) }
        if isSet(attributes[.underlineStyle]) { styles.insert(.underline) }
        if isSet(attributes[.strikethroughStyle]) { styles.insert(.strikethrough) }
        if isSet(attributes[highlightKey]) { styles.insert(.highlight) }
        if isSet(attributes[codeKey]) { styles.insert(.code) }
        if let position = (attributes[verticalPositionKey] as? String).flatMap(Span.Style.init(rawValue:)),
           position == .superscript || position == .subscriptText {
            styles.insert(position)
        }
        let link = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
        return Span(
            text,
            styles: styles,
            textColor: (attributes[textColorKey] as? String).flatMap(Span.TextColor.init(rawValue:)),
            textSize: (attributes[textSizeKey] as? String).flatMap(Span.TextSize.init(rawValue:)),
            link: validatedURL(link) == nil ? nil : link,
            ruby: (attributes[RubyEditorRun.key] as? RubyEditorRun)?.reading(for: text),
            language: attributes[RubyEditorRun.languageKey] as? String
        )
    }

    // MARK: Shared span rules

    public static func mergeAdjacent(_ spans: [Span]) -> [Span] {
        spans.reduce(into: [Span]()) { result, span in
            guard !span.text.isEmpty else { return }
            if let last = result.last, last.canMerge(with: span) {
                result[result.count - 1].text += span.text
            } else {
                result.append(span)
            }
        }
    }

    public static func plainText(from spans: [Span]) -> String {
        spans.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The URL a span's link renders as, or `nil` when the link is missing or
    /// unsafe (`javascript:`, `file:`, …). Editors and renderers all use this.
    public static func validatedURL(_ link: String?) -> URL? {
        guard let link, RichTextValidation.isValidLink(link) else { return nil }
        return URL(string: link)
    }

    /// The adaptive system color for a semantic text color. Platforms may
    /// adjust it further (the Mac raises contrast against its text background).
    public static func systemColor(for color: Span.TextColor) -> SpanPlatformColor {
        switch color {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .mint: .systemMint
        case .teal: .systemTeal
        case .cyan: .systemCyan
        case .blue: .systemBlue
        case .indigo: .systemIndigo
        case .purple: .systemPurple
        case .pink: .systemPink
        case .brown: .systemBrown
        case .gray: .systemGray
        }
    }

    /// A BCP 47 tag VoiceOver can use to pronounce a span, or `nil` when the
    /// stored language is missing or malformed.
    public static func accessibilityLanguageTag(from language: String?) -> String? {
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

    /// Compact span summary exposed on text views during UI testing.
    public static func testingDescription(from spans: [Span]) -> String {
        mergeAdjacent(spans).map { span in
            if !span.hasFormatting {
                return "plain:\(span.text)"
            }
            var formatting = span.styles.map(\.rawValue).sorted()
            if let textColor = span.textColor {
                formatting.append("color-\(textColor.rawValue)")
            }
            if let textSize = span.textSize {
                formatting.append("size-\(textSize.rawValue)")
            }
            if span.link != nil {
                formatting.append("link")
            }
            if let reading = span.ruby?.reading { formatting.append("ruby-\(reading)") }
            return "\(formatting.joined(separator: "+")):\(span.text)"
        }.joined(separator: "|")
    }

    private static func isSet(_ value: Any?) -> Bool {
        (value as? NSNumber).map { $0.intValue != 0 } ?? false
    }

    private static func fontTraits(_ value: Any?) -> (bold: Bool, italic: Bool) {
        #if os(macOS)
        guard let traits = (value as? NSFont)?.fontDescriptor.symbolicTraits else { return (false, false) }
        return (traits.contains(.bold), traits.contains(.italic))
        #else
        guard let traits = (value as? UIFont)?.fontDescriptor.symbolicTraits else { return (false, false) }
        return (traits.contains(.traitBold), traits.contains(.traitItalic))
        #endif
    }
}

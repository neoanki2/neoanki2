import AppKit
import NeoAnkiCore
import SwiftUI
import Testing

@testable import NeoAnkiTextEditing

@Test func spanFormattingRoundTripsPlainText() {
    let spans = [Span("Hello"), Span(" world")]
    let roundTripped = SpanFormatting.spans(from: SpanFormatting.attributedString(from: spans))

    #expect(roundTripped == [Span("Hello world")])
}

@Test func spanFormattingRoundTripsStyledRuns() {
    let spans = [
        Span("Bold", styles: [.bold]),
        Span(" and ", styles: []),
        Span("italic", styles: [.italic]),
    ]
    let roundTripped = SpanFormatting.spans(from: SpanFormatting.attributedString(from: spans))

    #expect(roundTripped == spans)
}

@Test func spanFormattingPlainTextTrimsWhitespace() {
    let spans = [Span("  France  ")]
    #expect(SpanFormatting.plainText(from: spans) == "France")
}

@Test func spanFormattingRoundTripsEachStyle() {
    for style in [
        Span.Style.bold,
        .italic,
        .underline,
        .strikethrough,
        .highlight,
        .code,
        .superscript,
        .subscriptText,
    ] {
        let spans = [Span("styled", styles: [style])]
        let roundTripped = SpanFormatting.spans(from: SpanFormatting.attributedString(from: spans))
        #expect(roundTripped == spans)
    }
}

@Test func spanFormattingRoundTripsNativeInlineFormatting() {
    let spans = [
        Span(
            "NeoAnki",
            styles: [.bold, .underline],
            textColor: .purple,
            textSize: .large,
            link: "https://neoanki.app"
        ),
        Span(" note", textColor: .green, textSize: .small),
    ]

    let roundTripped = SpanFormatting.spans(
        from: SpanFormatting.attributedString(from: spans)
    )

    #expect(roundTripped == spans)
}

@Test func semanticTextColorsMeetContrastInLightAndDarkAppearances() throws {
    func luminance(_ color: NSColor) throws -> CGFloat {
        let rgb = try #require(color.usingColorSpace(.sRGB))
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045
                ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }

    for name in [NSAppearance.Name.aqua, .darkAqua] {
        let appearance = try #require(NSAppearance(named: name))
        var background = NSColor.textBackgroundColor
        appearance.performAsCurrentDrawingAppearance {
            background = NSColor.textBackgroundColor.usingColorSpace(.sRGB)
                ?? .textBackgroundColor
        }
        for color in Span.TextColor.allCases {
            var foreground = SpanFormatting.nsColor(for: color)
            appearance.performAsCurrentDrawingAppearance {
                foreground = SpanFormatting.nsColor(for: color).usingColorSpace(.sRGB)
                    ?? SpanFormatting.nsColor(for: color)
            }
            let lighter = max(try luminance(foreground), try luminance(background))
            let darker = min(try luminance(foreground), try luminance(background))
            #expect((lighter + 0.05) / (darker + 0.05) >= 4.5)
        }
    }
}

@Test func spanFormattingSwiftUIAttributedStringPreservesText() {
    let spans = [
        Span("Bold", styles: [.bold]),
        Span(" plain", styles: []),
    ]
    let attributed = SpanFormatting.swiftUIAttributedString(from: spans)

    #expect(String(attributed.characters) == "Bold plain")
}

@Test func spanFormattingTestingDescriptionSummarizesStyledRuns() {
    let description = SpanFormatting.testingDescription(from: [
        Span("Bold", styles: [.bold]),
        Span(" plain", styles: []),
    ])

    #expect(description == "bold:Bold|plain: plain")
}

@Test func richTextFieldContentValueAlwaysStoresRich() {
    let field = FieldDef(name: "Notes", type: .richText, isRequired: false)
    let value = field.contentValue(from: [Span("Plain")])

    #expect(value == .rich([Span("Plain")]))
}

@Test func textFieldContentValueKeepsPlainTextWithoutStyles() {
    let field = FieldDef(name: "Front", type: .text, isRequired: true)
    #expect(field.contentValue(from: [Span("Paris")]) == .text("Paris"))
}

@Test func textFieldContentValueStoresRichTextWhenStyled() {
    let field = FieldDef(name: "Front", type: .text, isRequired: true)
    let value = field.contentValue(from: [Span("Paris", styles: [.bold])])

    #expect(value == .rich([Span("Paris", styles: [.bold])]))
}

@Test func textFieldContentValueStoresRichTextWhenOnlyColorIsApplied() {
    let field = FieldDef(name: "Front", type: .text, isRequired: true)
    let value = field.contentValue(from: [Span("Paris", textColor: .blue)])

    #expect(value == .rich([Span("Paris", textColor: .blue)]))
}

// MARK: - Explicit span attributes shared by the AppKit and UIKit editors

private let everyStyle: [Span.Style] = [
    .bold, .italic, .underline, .strikethrough, .highlight, .code, .superscript, .subscriptText,
]

/// Draws every span identically except for bold/italic traits, so a round trip
/// can only succeed if colors, sizes, code, highlight and baseline are read from
/// explicit attributes rather than inferred from how the platform draws them.
private struct UniformVisualStyle: SpanVisualStyle {
    func font(for span: Span) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if span.styles.contains(.bold) { traits.insert(.bold) }
        if span.styles.contains(.italic) { traits.insert(.italic) }
        let base = NSFont.systemFont(ofSize: 13)
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(traits), size: 13) ?? base
    }
    func foregroundColor(for color: Span.TextColor?) -> NSColor { .black }
    var linkColor: NSColor { .black }
    var highlightBackground: NSColor { .white }
    var codeBackground: NSColor { .white }
    func verticalPositionAttributes(for style: Span.Style) -> [NSAttributedString.Key: Any] { [:] }
}

private func fullyFormattedSpans() -> [Span] {
    var spans: [Span] = everyStyle.map { Span("\($0.rawValue) ", styles: [$0]) }
    spans += Span.TextColor.allCases.map { Span("\($0.rawValue) ", textColor: $0) }
    spans += Span.TextSize.allCases.map { Span("\($0.rawValue) ", textSize: $0) }
    spans += [
        Span("all", styles: [.bold, .italic, .underline, .strikethrough, .code, .subscriptText],
             textColor: .teal, textSize: .large, link: "https://neoanki.app/a?b=c", language: "ja-JP"),
        Span(" marked", styles: [.highlight, .superscript, .italic], textColor: .pink, textSize: .small,
             link: "mailto:study@example.com"),
        Span(" 日本", language: "ja"),
        Span("田中", ruby: RubyAnnotation(reading: "たなか"), language: "ja"),
        Span(" Grüße", styles: [.bold], language: "de-DE"),
    ]
    return spans
}

@Test func macSpanFormattingRoundTripsEveryStyleColorSizeLinkRubyAndLanguage() {
    let spans = fullyFormattedSpans()
    // Display strings use other base sizes; text size must not be read from points.
    for pointSize in [AppKitSpanStyle.defaultPointSize, 9, 26, 44] {
        let native = SpanFormatting.attributedString(from: spans, pointSize: pointSize)
        #expect(SpanFormatting.spans(from: native) == spans, "point size \(pointSize)")
    }
}

@Test func spanAttributesReadSemanticsWithoutInferringThemFromVisuals() {
    let spans = fullyFormattedSpans()
    let native = SpanAttributes.attributedString(from: spans, style: UniformVisualStyle())
    #expect(SpanAttributes.spans(from: native) == spans)
}

@Test func spanAttributesKeepEachStyleOnAnExplicitOrNativeAttribute() {
    let attributes = { (span: Span) in SpanAttributes.attributes(for: span, style: AppKitSpanStyle()) }
    #expect(attributes(Span("x", styles: [.code]))[SpanAttributes.codeKey] as? Bool == true)
    #expect(attributes(Span("x", styles: [.highlight]))[SpanAttributes.highlightKey] as? Bool == true)
    #expect(attributes(Span("x", styles: [.superscript]))[SpanAttributes.verticalPositionKey] as? String == "superscript")
    #expect(attributes(Span("x", styles: [.subscriptText]))[SpanAttributes.verticalPositionKey] as? String == "subscript")
    #expect(attributes(Span("x", textColor: .mint))[SpanAttributes.textColorKey] as? String == "mint")
    #expect(attributes(Span("x", textSize: .small))[SpanAttributes.textSizeKey] as? String == "small")
    // The Mac still draws native script and highlight attributes.
    #expect((attributes(Span("x", styles: [.superscript]))[.superscript] as? Int) == 1)
    #expect((attributes(Span("x", styles: [.subscriptText]))[.superscript] as? Int) == -1)
    #expect((attributes(Span("x", styles: [.highlight]))[.backgroundColor] as? NSColor) == .findHighlightColor)
    #expect(attributes(Span("x"))[SpanAttributes.codeKey] == nil)
    #expect(attributes(Span("x"))[.backgroundColor] == nil)
}

@Test func conflictingStylesRoundTripAsTheirNormalizedWinner() {
    let spans = [Span("x", styles: [.code, .highlight, .superscript, .subscriptText])]
    let native = SpanFormatting.attributedString(from: spans)
    #expect(SpanFormatting.spans(from: native) == [Span("x", styles: [.highlight, .superscript])])
}

@Test func unsafeLinksAreNeitherRenderedNorReadBack() {
    for unsafe in ["javascript:alert(1)", "file:///etc/passwd", "ftp://example.com", "not a url", ""] {
        let native = SpanFormatting.attributedString(from: [Span("Link", textColor: nil, link: unsafe)])
        #expect(native.attribute(.link, at: 0, effectiveRange: nil) == nil, "\(unsafe)")
        #expect((native.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == .textColor)
        #expect(SpanFormatting.spans(from: native) == [Span("Link")], "\(unsafe)")
    }

    // A native link attribute arriving from elsewhere passes the same check.
    let pasted = NSMutableAttributedString(string: "ab")
    pasted.addAttribute(.link, value: "javascript:alert(1)", range: NSRange(location: 0, length: 1))
    pasted.addAttribute(.link, value: URL(string: "https://example.com")!, range: NSRange(location: 1, length: 1))
    #expect(SpanAttributes.spans(from: pasted) == [Span("a"), Span("b", link: "https://example.com")])
    #expect(SpanAttributes.validatedURL("mailto:a@example.com")?.scheme == "mailto")
    #expect(SpanAttributes.validatedURL(nil) == nil)
}

@Test func validLinksUseTheLinkColorOnlyWithoutAnExplicitColor() {
    let native = SpanFormatting.attributedString(from: [
        Span("a", link: "https://example.com"),
        Span("b", textColor: .red, link: "https://example.com"),
    ])
    #expect((native.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == .linkColor)
    #expect((native.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor) == SpanFormatting.nsColor(for: .red))
    #expect((native.attribute(.link, at: 1, effectiveRange: nil) as? URL)?.absoluteString == "https://example.com")
}

@Test func languageMetadataSeparatesRunsAndReachesSwiftUIText() {
    let spans = [Span("Hello "), Span("Bonjour", language: "fr-FR"), Span(" ok", language: "not a tag!")]
    let native = SpanFormatting.attributedString(from: spans)
    #expect(SpanFormatting.spans(from: native) == spans)

    let text = SpanFormatting.swiftUIAttributedString(from: spans)
    let tags = text.runs.map(\.languageIdentifier)
    #expect(tags == [nil, "fr-FR", nil])
    #expect(SpanAttributes.accessibilityLanguageTag(from: " pt_BR ") == "pt-BR")
    #expect(SpanAttributes.accessibilityLanguageTag(from: "x") == nil)
}

@Test @MainActor func typingInsideFormattedRunsKeepsEverySemanticAttribute() {
    let spans = [
        Span("Large", styles: [.bold, .italic, .underline], textColor: .red, textSize: .large),
        Span(" code", styles: [.code], textColor: .blue, textSize: .small),
        Span(" marked", styles: [.highlight, .strikethrough, .superscript]),
        Span(" sub", styles: [.subscriptText], language: "fr"),
    ]
    let textView = NSTextView(frame: .zero)
    textView.isRichText = true
    textView.textStorage?.setAttributedString(SpanFormatting.attributedString(from: spans))

    // Native typing takes each run's attributes from the character before it.
    var expected = spans
    var offset = 0
    for index in spans.indices {
        offset += spans[index].text.utf16.count
        textView.setSelectedRange(NSRange(location: offset - 1, length: 0))
        textView.insertText("x", replacementRange: textView.selectedRange())
        offset += 1
        let text = expected[index].text
        expected[index].text = String(text.dropLast()) + "x" + String(text.last!)
    }
    #expect(SpanFormatting.spans(from: textView.attributedString()) == expected)
}

@Test func sharedSpanRulesMergeOnlyIdenticalFormatting() {
    #expect(SpanAttributes.mergeAdjacent([
        Span("a", styles: [.bold]), Span("b", styles: [.bold]), Span(""), Span("c"),
        Span("d", language: "fr"), Span("e", ruby: RubyAnnotation(reading: "e")), Span("f"),
    ]) == [
        Span("ab", styles: [.bold]), Span("c"), Span("d", language: "fr"),
        Span("e", ruby: RubyAnnotation(reading: "e")), Span("f"),
    ])
    #expect(SpanAttributes.plainText(from: [Span("  a"), Span("b  ")]) == "ab")
}

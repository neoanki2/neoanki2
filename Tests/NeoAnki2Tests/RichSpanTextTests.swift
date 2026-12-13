import Foundation
import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI
import Testing

// The iPhone/iPad card renderer's rich text: links must pass the same
// validation as the editors and Mac rendering, and language tags reach VoiceOver.

@Test func richSpanTextLinksOnlyValidatedURLs() {
    let text = RichSpanText.attributed([
        Span("safe", link: "https://example.com/path"),
        Span(" script", link: "javascript:alert(1)"),
        Span(" file", link: "file:///etc/passwd"),
        Span(" mail", link: "mailto:someone@example.com"),
    ])
    let links = text.runs.map { (String(text[$0.range].characters), $0.link?.absoluteString) }

    #expect(String(text.characters) == "safe script file mail")
    #expect(links.compactMap(\.1) == ["https://example.com/path", "mailto:someone@example.com"])
    // The rejected links leave their text as one plain, untappable run.
    #expect(links.contains { $0.0 == " script file" && $0.1 == nil })
}

@Test func richSpanTextCarriesSpanLanguageAndStyles() {
    let text = RichSpanText.attributed([
        Span("hola", styles: [.bold], language: "es_MX"),
        Span(" plain", language: "not a tag"),
    ])
    let runs = Array(text.runs)

    #expect(runs.count == 2)
    #expect(runs[0].languageIdentifier == "es-MX")
    #expect(runs[0].inlinePresentationIntent == .stronglyEmphasized)
    #expect(runs[1].languageIdentifier == nil)
}

@Test func plainTextLanguageMetadataNormalizesTags() {
    let text = LanguageMetadata.attributedString("bonjour", language: " fr_CA ")
    #expect(text.runs.first?.languageIdentifier == "fr-CA")
}

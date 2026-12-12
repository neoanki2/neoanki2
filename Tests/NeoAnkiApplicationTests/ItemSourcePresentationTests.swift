import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

/// Item detail on Mac and iOS describes an item's source the same way.
@Test func titledWebSourcesShowTheTitleHostAndQuotedExcerpt() {
    let source = ItemSource(
        title: "  Photosynthesis  ",
        url: URL(string: "https://example.org/biology"),
        excerpt: "Chlorophyll absorbs mostly blue and red light.",
        locator: .textQuote(prefix: "", exact: "Chlorophyll absorbs mostly blue and red light.", suffix: "")
    )
    let presentation = ItemSourcePresentation(source)
    #expect(presentation.heading == "Photosynthesis")
    #expect(presentation.link == URL(string: "https://example.org/biology"))
    #expect(presentation.host == "example.org")
    #expect(presentation.excerpt == "Chlorophyll absorbs mostly blue and red light.")
    #expect(presentation.position == nil)
}

@Test func untitledSourcesFallBackToTheHostThenAGenericHeading() {
    let linked = ItemSourcePresentation(ItemSource(url: URL(string: "https://es.wikipedia.org/wiki/Fotos%C3%ADntesis")))
    #expect(linked.heading == "es.wikipedia.org")
    #expect(linked.host == nil)

    let quoted = ItemSourcePresentation(ItemSource(locator: .textQuote(prefix: "a ", exact: "quoted words", suffix: "")))
    #expect(quoted.heading == "Source")
    #expect(quoted.link == nil)
    #expect(quoted.excerpt == "quoted words")
}

@Test func onlyWebLinksAreOfferedForOpening() {
    // Stored sources are validated, but presentation never trusts that alone.
    let unsafe = ItemSourcePresentation(ItemSource(title: "Local", url: URL(string: "file:///etc/hosts")))
    #expect(unsafe.link == nil)
    #expect(unsafe.heading == "Local")
}

@Test func pageAndTimestampLocatorsDescribeThePosition() {
    #expect(ItemSourcePresentation(ItemSource(title: "Book", locator: .page(12))).position == "Page 12")
    #expect(ItemSourcePresentation(ItemSource(title: "Talk", locator: .timestamp(seconds: 83.9))).position == "At 1:23")
    #expect(ItemSourcePresentation(ItemSource(title: "Lecture", locator: .timestamp(seconds: 3_725))).position == "At 1:02:05")
}

@Test func videoMomentsOpenAtTheirTime() {
    let watch = ItemSourcePresentation(ItemSource(title: "Talk", url: URL(string: "https://www.youtube.com/watch?v=abc&t=5s"),
                                                  locator: .timestamp(seconds: 83.9)))
    #expect(watch.openLink == URL(string: "https://www.youtube.com/watch?v=abc&t=83s"))
    #expect(watch.openTitle == "Open at 1:23")
    #expect(watch.link == URL(string: "https://www.youtube.com/watch?v=abc&t=5s"))
    #expect(ItemSourcePresentation(ItemSource(url: URL(string: "https://youtu.be/abc"), locator: .timestamp(seconds: 7))).openLink
            == URL(string: "https://youtu.be/abc?t=7s"))
    #expect(ItemSourcePresentation(ItemSource(url: URL(string: "https://example.org/lecture.webm"), locator: .timestamp(seconds: 3_725))).openLink
            == URL(string: "https://example.org/lecture.webm#t=3725"))
    // A page cannot be opened at a moment: it opens as it is, and the time is shown.
    let page = ItemSourcePresentation(ItemSource(url: URL(string: "https://example.org/watch"), locator: .timestamp(seconds: 7)))
    #expect(page.openLink == URL(string: "https://example.org/watch") && page.openTitle == nil && page.position == "At 0:07")
    #expect(ItemSourcePresentation(ItemSource(url: URL(string: "https://www.youtube.com/watch?v=abc"))).openTitle == nil)
}

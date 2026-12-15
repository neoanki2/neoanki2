import Foundation
import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI
import Testing

// Layout decisions for rich documents, on-demand readings, internal links,
// and field labels. Both platforms render from these values.

@Test func listMarkersCountFromStartForEveryStyle() {
    #expect(RichDocumentLayout.listMarker(style: .decimal, start: 1, index: 0) == "1.")
    #expect(RichDocumentLayout.listMarker(style: .decimal, start: 4, index: 2) == "6.")
    #expect(RichDocumentLayout.listMarker(style: .lowerAlpha, start: 1, index: 1) == "b.")
    #expect(RichDocumentLayout.listMarker(style: .upperAlpha, start: 3, index: 0) == "C.")
    // Invalid starts clamp to the first ordinal.
    #expect(RichDocumentLayout.listMarker(style: .decimal, start: 0, index: 0) == "1.")
    #expect(RichDocumentLayout.listMarker(style: .bullet, start: 1, index: 5) == "•")
    #expect(RichDocumentLayout.listMarker(style: .bullet, start: 1, index: 0, depth: 1) == "◦")
    #expect(RichDocumentLayout.listMarker(style: .bullet, start: 1, index: 0, depth: 3) == "•")
}

@Test func alphabeticMarkersContinuePastTwentySixLikeCSS() {
    #expect(RichDocumentLayout.alphabetic(1) == "a")
    #expect(RichDocumentLayout.alphabetic(26) == "z")
    #expect(RichDocumentLayout.alphabetic(27) == "aa")
    #expect(RichDocumentLayout.alphabetic(28) == "ab")
    #expect(RichDocumentLayout.alphabetic(52) == "az")
    #expect(RichDocumentLayout.alphabetic(53) == "ba")
    #expect(RichDocumentLayout.alphabetic(702) == "zz")
    #expect(RichDocumentLayout.alphabetic(703) == "aaa")
    #expect(RichDocumentLayout.listMarker(style: .upperAlpha, start: 26, index: 1) == "AA.")
}

@Test func headingStylesAndNumbers() {
    #expect(RichDocumentLayout.headingStyle(level: 1) == .title1)
    #expect(RichDocumentLayout.headingStyle(level: 2) == .title2)
    #expect(RichDocumentLayout.headingStyle(level: 3) == .body)
    #expect(RichDocumentLayout.headingStyle(level: 9) == .body)
    #expect(RichDocumentLayout.headingStyle(level: 0) == .title1)
    #expect(RichDocumentLayout.headingPrefix(number: 2) == "2. ")
    #expect(RichDocumentLayout.headingPrefix(number: nil) == nil)
}

@Test func calloutsHaveDistinctIconsColorsAndSpokenMeaning() {
    let styles = DocumentCalloutKind.allCases.map(RichDocumentLayout.calloutStyle)
    #expect(Set(styles.map(\.systemImage)).count == DocumentCalloutKind.allCases.count)
    #expect(RichDocumentLayout.calloutStyle(.incorrect).accessibilityLabel == "Incorrect example")
    #expect(RichDocumentLayout.calloutStyle(.correct).accessibilityLabel == "Correct example")
    #expect(RichDocumentLayout.calloutStyle(.incorrect).tint == .red)
    #expect(RichDocumentLayout.calloutStyle(.correct).tint == .green)
    #expect(RichDocumentLayout.calloutStyle(.warning).systemImage == "exclamationmark.triangle.fill")
    #expect(RichDocumentLayout.calloutStyle(.note).accessibilityLabel == "Note")
    #expect(RichDocumentLayout.calloutStyle(.tip).accessibilityLabel == "Tip")
}

@Test func inlineSegmentsGroupSpansAroundAudio() {
    let audio = MediaRef(kind: .audio, assetHash: String(repeating: "a", count: 64), fileExtension: "m4a")
    let segments = RichDocumentLayout.inlineSegments([
        .span(Span("Listen ")), .span(Span("here", styles: [.bold])), .audio(audio), .span(Span(" again")),
    ])
    #expect(segments == [
        .text([Span("Listen "), Span("here", styles: [.bold])]), .audio(audio), .text([Span(" again")]),
    ])
    #expect(RichDocumentLayout.inlineSegments([]) == [])
}

@Test func secondaryAndEmphasizedSpansKeepExplicitFormatting() {
    let spans = [Span("plain"), Span("red", textColor: .red), Span("link", link: "https://example.com")]
    #expect(RichDocumentLayout.secondary(spans).map(\.textColor) == [.gray, .red, nil])
    #expect(RichDocumentLayout.emphasized(spans).allSatisfy { $0.styles.contains(.bold) })
    #expect(RichDocumentLayout.emphasized(spans)[1].textColor == .red)
}

@Test func longDocumentsRenderLazily() {
    #expect(!RichDocumentLayout.rendersLazily(blockCount: 10))
    #expect(RichDocumentLayout.rendersLazily(blockCount: 300))
}

private func extent(_ column: Int, _ width: Double, span: Int = 1) -> RichDocumentLayout.TableCellExtent {
    RichDocumentLayout.TableCellExtent(column: column, columnSpan: span, idealWidth: width)
}

@Test func shortTableColumnsHugTheirContentWithoutScrolling() {
    // A compact chart on a phone: each column keeps its own width, unpadded.
    let cells = [extent(0, 60), extent(1, 70), extent(2, 110), extent(0, 50), extent(1, 66), extent(2, 90)]
    let widths = RichDocumentLayout.tableColumnWidths(columnCount: 3, cells: cells, available: 350)
    #expect(widths == [60, 70, 110])
    // Its narrowest readable form also fits, so it never scrolls.
    let narrowest = RichDocumentLayout.tableColumnWidths(columnCount: 3, cells: cells, available: nil)
    #expect(narrowest == [60, 70, 100])
    #expect(narrowest.reduce(0, +) <= 350)
}

@Test func wideTableColumnsShrinkTowardTheMinimumBeforeScrolling() {
    let minimum = RichDocumentLayout.minimumColumnWidth
    let cells = [extent(0, 40), extent(1, 400), extent(2, 200)]
    let widths = RichDocumentLayout.tableColumnWidths(columnCount: 3, cells: cells, available: 400)
    // Narrow content keeps its width; long columns give space in proportion.
    #expect(widths[0] == 40)
    #expect(abs(widths.reduce(0, +) - 400) < 0.001)
    #expect(widths[1] > widths[2])
    #expect(widths[2] > minimum)
    // Too narrow for every minimum: the minimums, wider than the space, scroll.
    #expect(RichDocumentLayout.tableColumnWidths(columnCount: 3, cells: cells, available: 200)
        == [40, minimum, minimum])
}

@Test func tableColumnWidthsHandleSpansAndEmptyColumns() {
    let empty = RichDocumentLayout.emptyColumnWidth
    #expect(RichDocumentLayout.tableColumnWidths(columnCount: 0, cells: [], available: 300) == [])
    #expect(RichDocumentLayout.tableColumnWidths(columnCount: 2, cells: [extent(0, 50)], available: 300)
        == [50, empty])
    // A spanning cell wider than its columns widens them evenly.
    let spanned = RichDocumentLayout.tableColumnWidths(
        columnCount: 2, cells: [extent(0, 40), extent(1, 40), extent(0, 120, span: 2)], available: 300)
    #expect(spanned == [60, 60])
    // Out-of-range and non-finite measurements can't crash or poison widths.
    let malformed = RichDocumentLayout.tableColumnWidths(
        columnCount: 2, cells: [extent(5, 30, span: 9), extent(0, .infinity)], available: 300)
    #expect(malformed == [empty, 30])
}

private func cell(_ text: String, header: Bool = false, rows: Int = 1, columns: Int = 1) -> DocumentTableCell {
    DocumentTableCell([.span(Span(text))], isHeader: header, rowSpan: rows, columnSpan: columns)
}

@Test func tableGridPlacesSimpleRows() {
    let grid = RichDocumentLayout.tableGrid([
        DocumentTableRow(cells: [cell("A", header: true), cell("B", header: true)]),
        DocumentTableRow(cells: [cell("1"), cell("2")]),
    ])
    #expect(grid.columnCount == 2)
    #expect(grid.rows == [
        [.cell(row: 0, cell: 0, columnSpan: 1, rowSpan: 1), .cell(row: 0, cell: 1, columnSpan: 1, rowSpan: 1)],
        [.cell(row: 1, cell: 0, columnSpan: 1, rowSpan: 1), .cell(row: 1, cell: 1, columnSpan: 1, rowSpan: 1)],
    ])
}

@Test func tableGridMergesRowSpansWithPlaceholders() {
    // | Verb (2 rows) | present | past |
    // |               | 食べる   | 食べた |
    // | ok            | wide (2 columns)  |
    let grid = RichDocumentLayout.tableGrid([
        DocumentTableRow(cells: [cell("Verb", rows: 2), cell("present"), cell("past")]),
        DocumentTableRow(cells: [cell("食べる"), cell("食べた")]),
        DocumentTableRow(cells: [cell("ok"), cell("wide", columns: 2)]),
    ])
    #expect(grid.columnCount == 3)
    #expect(grid.rows[0] == [
        .cell(row: 0, cell: 0, columnSpan: 1, rowSpan: 2),
        .cell(row: 0, cell: 1, columnSpan: 1, rowSpan: 1),
        .cell(row: 0, cell: 2, columnSpan: 1, rowSpan: 1),
    ])
    #expect(grid.rows[1] == [
        .continuation(row: 0, cell: 0, columnSpan: 1, isLast: true),
        .cell(row: 1, cell: 0, columnSpan: 1, rowSpan: 1),
        .cell(row: 1, cell: 1, columnSpan: 1, rowSpan: 1),
    ])
    #expect(grid.rows[2] == [
        .cell(row: 2, cell: 0, columnSpan: 1, rowSpan: 1),
        .cell(row: 2, cell: 1, columnSpan: 2, rowSpan: 1),
    ])
    for row in grid.rows { #expect(row.map(\.columnSpan).reduce(0, +) == grid.columnCount) }
}

@Test func tableGridHandlesBlockSpansRaggedRowsAndOversizedSpans() {
    let grid = RichDocumentLayout.tableGrid([
        DocumentTableRow(cells: [cell("block", rows: 3, columns: 2), cell("x")]),
        DocumentTableRow(cells: [cell("y")]),
        DocumentTableRow(cells: []),
        DocumentTableRow(cells: [cell("tall", rows: 99), cell("a"), cell("b"), cell("c")]),
    ])
    #expect(grid.columnCount == 4)
    #expect(grid.rows[0] == [.cell(row: 0, cell: 0, columnSpan: 2, rowSpan: 3),
                             .cell(row: 0, cell: 1, columnSpan: 1, rowSpan: 1), .empty])
    #expect(grid.rows[1] == [.continuation(row: 0, cell: 0, columnSpan: 2, isLast: false),
                             .cell(row: 1, cell: 0, columnSpan: 1, rowSpan: 1), .empty])
    #expect(grid.rows[2] == [.continuation(row: 0, cell: 0, columnSpan: 2, isLast: true), .empty, .empty])
    // A row span past the last row clamps to the table.
    #expect(grid.rows[3].first == .cell(row: 3, cell: 0, columnSpan: 1, rowSpan: 1))
    for row in grid.rows { #expect(row.map(\.columnSpan).reduce(0, +) == grid.columnCount) }

    let clamped = RichDocumentLayout.tableGrid([DocumentTableRow(cells: [cell("huge", columns: 10_000)])])
    #expect(clamped.columnCount == RichDocumentLayout.maximumColumnSpan)
    #expect(RichDocumentLayout.tableGrid([]).columnCount == 0)
}

@Test func tableGridStopsAColumnSpanAtACellReservedFromAbove() {
    let grid = RichDocumentLayout.tableGrid([
        DocumentTableRow(cells: [cell("a"), cell("b"), cell("down", rows: 2)]),
        DocumentTableRow(cells: [cell("wide", columns: 3)]),
    ])
    #expect(grid.columnCount == 3)
    #expect(grid.rows[1] == [.cell(row: 1, cell: 0, columnSpan: 2, rowSpan: 1),
                             .continuation(row: 0, cell: 2, columnSpan: 1, isLast: true)])
}

// MARK: - On-demand readings

@Test func onDemandReadingsToggleByWordAndFollowShowAll() {
    let spans = [
        Span("田中", ruby: RubyAnnotation(reading: "たなか")),
        Span("さんが"),
        Span("学校", ruby: RubyAnnotation(reading: "がっこう", visibility: .onDemand)),
        Span("に", ruby: nil),
        Span("行く", ruby: RubyAnnotation(reading: "いく", visibility: .onDemand)),
    ]
    var state = RubyReadingVisibility()
    #expect(state.showsReading(of: spans[0], at: 0, showsAll: false))
    #expect(!state.showsReading(of: spans[1], at: 1, showsAll: true))
    #expect(!state.showsReading(of: spans[2], at: 2, showsAll: false))
    #expect(state.showsReading(of: spans[2], at: 2, showsAll: true))

    // Always readings and plain text don't toggle, so a tap can open a link.
    let toggled1 = state.toggle(0, in: spans)
    #expect(!toggled1)
    let toggled2 = state.toggle(1, in: spans)
    #expect(!toggled2)
    let toggled3 = state.toggle(42, in: spans)
    #expect(!toggled3)
    let toggled4 = state.toggle(2, in: spans)
    #expect(toggled4)
    #expect(state.showsReading(of: spans[2], at: 2, showsAll: false))
    #expect(!state.showsReading(of: spans[4], at: 4, showsAll: false))
    #expect(!state.allRevealed(in: spans))
    let toggled5 = state.toggle(2, in: spans)
    #expect(toggled5)
    #expect(!state.showsReading(of: spans[2], at: 2, showsAll: false))

    state.toggleAll(in: spans)
    #expect(state.revealed == [2, 4])
    #expect(state.allRevealed(in: spans))
    state.toggleAll(in: spans)
    #expect(state.revealed.isEmpty)
}

@Test @MainActor func onDemandReadingsReserveTheirRowAndDrawOnlyWhenShown() throws {
    func spans(_ visibility: RubyAnnotation.Visibility) -> [Span] {
        [Span("学校", ruby: RubyAnnotation(reading: "がっこう", visibility: visibility), language: "ja"),
         Span("に行きます")]
    }
    func render(_ spans: [Span], showsAll: Bool) throws -> CGImage {
        let defaults = try #require(UserDefaults(suiteName: "RichDocumentLayoutTests.\(UUID().uuidString)"))
        defaults.set(showsAll, forKey: ReaderSettings.showAllReadingsKey)
        let renderer = ImageRenderer(content:
            ContentValueView(value: .rich(spans), textStyle: .title1, alignment: .leading)
                .frame(width: 320)
                .background(Color.white)
                .environment(\.colorScheme, .light)
                .defaultAppStorage(defaults)
        )
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }
    func pixels(_ image: CGImage) throws -> Data {
        try #require(image.dataProvider?.data) as Data
    }

    let always = try render(spans(.always), showsAll: false)
    let hidden = try render(spans(.onDemand), showsAll: false)
    let shownByPreference = try render(spans(.onDemand), showsAll: true)
    #expect(hidden.height == always.height)
    #expect(try pixels(hidden) != pixels(always))
    #expect(try pixels(shownByPreference) == pixels(always))
}

// MARK: - Internal links

@Test func internalItemLinksRouteToTheHandlerOnly() throws {
    let id = UUID()
    let link = try #require(URL(string: "neoanki://item/\(id.uuidString.lowercased())"))
    #expect(InternalItemLinkRoute.route(for: link, hasHandler: true) == .item(id))
    #expect(InternalItemLinkRoute.route(for: link, hasHandler: false) == .inert)
    let malformed = try #require(URL(string: "neoanki://item/not-a-uuid"))
    #expect(InternalItemLinkRoute.route(for: malformed, hasHandler: true) == .inert)
    let otherHost = try #require(URL(string: "NEOANKI://deck/\(id.uuidString)"))
    #expect(InternalItemLinkRoute.route(for: otherHost, hasHandler: true) == .inert)
    let web = try #require(URL(string: "https://example.com/neoanki://item"))
    #expect(InternalItemLinkRoute.route(for: web, hasHandler: true) == .passThrough)
}

// MARK: - Field labels

@Test func fieldLabelsFollowPresentationShowsLabel() {
    let meaning = FieldDef(name: "Meaning", type: .text)
    let audio = FieldDef(name: "Audio", type: .audio)
    let labeled = TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(meaning.id),
                                    presentation: Presentation(showsLabel: true))
    let unlabeled = TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .field(audio.id))
    let literal = TemplateComponent(region: .secondary, purpose: .expectedAnswer, source: .literal("Hint"),
                                    presentation: Presentation(showsLabel: true))
    let template = Template(name: "Card", layout: .focus, components: [labeled, unlabeled, literal],
                            interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall))
    let itemType = ItemType(name: "Word", fields: [meaning, audio], templates: [template])
    func resolved(_ component: TemplateComponent) -> ResolvedTemplateComponent {
        ResolvedTemplateComponent(id: component.id, region: component.region, purpose: component.purpose,
                                  value: .text("apple"), presentation: component.presentation)
    }

    #expect(ContentValueLabel.fieldName(for: resolved(labeled), in: template, itemType: itemType) == "Meaning")
    #expect(ContentValueLabel.fieldName(for: resolved(labeled), in: template, itemType: nil) == nil)
    #expect(ContentValueLabel.fieldName(for: resolved(unlabeled), in: template, itemType: itemType) == nil)
    #expect(ContentValueLabel.fieldName(for: resolved(literal), in: template, itemType: itemType) == nil)
    #expect(ContentValueLabel.combinesWithContent(.text("apple")))
    #expect(!ContentValueLabel.combinesWithContent(.document(RichDocument())))
}

// MARK: - Rendering

private func sampleDocument(audio: MediaRef) -> RichDocument {
    RichDocument(blocks: [
        .heading([.span(Span("Particles"))], level: 1, number: 2),
        .paragraph([.span(Span("は marks the ", styles: [.italic])), .span(Span("topic", textColor: .blue)),
                    .audio(audio), .span(Span(" of a sentence."))], alignment: .center),
        .list(style: .upperAlpha, start: 26, items: [
            [.paragraph([.span(Span("First"))])],
            [.paragraph([.span(Span("Nested"))]), .list(style: .bullet, items: [[.paragraph([.span(Span("deep"))])]])],
        ]),
        .table(rows: [
            DocumentTableRow(cells: [cell("Form", header: true), cell("Example", header: true, columns: 2)]),
            DocumentTableRow(cells: [cell("plain", rows: 2), cell("食べる"), cell("to eat")]),
            DocumentTableRow(cells: [cell("食べた"), cell("ate")]),
        ]),
        .callout(kind: .incorrect, title: [.span(Span("Avoid"))], blocks: [.paragraph([.span(Span("私が学生"))])]),
        .example(sentence: [.span(Span("学校", ruby: RubyAnnotation(reading: "がっこう", visibility: .onDemand)))],
                 translation: [.span(Span("school"))], audio: audio),
        .media(MediaRef(kind: .image, assetHash: String(repeating: "b", count: 64), fileExtension: "png"),
               caption: [.span(Span("A diagram"))]),
        .collapsible(title: [.span(Span("More"))], blocks: [.paragraph([.span(Span("Hidden"))])]),
        .divider,
        .paragraph([.span(Span("See ", link: nil)),
                    .span(Span("the next lesson", link: "neoanki://item/\(UUID().uuidString.lowercased())"))]),
    ])
}

@Test @MainActor func documentsRenderEveryBlockKindAndLongLessons() throws {
    let audio = MediaRef(kind: .audio, assetHash: String(repeating: "a", count: 64), fileExtension: "m4a")
    let document = sampleDocument(audio: audio)
    let renderer = ImageRenderer(content:
        ContentValueView(value: .document(document), label: "Lesson")
            .frame(width: 420)
            .environment(\.internalItemLinkHandler) { _ in }
    )
    let image = try #require(renderer.cgImage)
    #expect(image.height > 200)

    let narrow = ImageRenderer(content: ContentValueView(value: .document(document)).frame(width: 200))
    #expect(narrow.cgImage != nil)

    let long = RichDocument(blocks: Array(repeating: document.blocks, count: 30).flatMap { $0 })
    #expect(RichDocumentLayout.rendersLazily(blockCount: long.blocks.count))
    let longRenderer = ImageRenderer(content: ScrollView { RichDocumentView(document: long) }.frame(width: 420, height: 600))
    #expect(longRenderer.cgImage != nil)
}

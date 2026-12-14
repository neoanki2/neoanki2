import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiPlatformViews
import SwiftUI

/// Renders a `RichDocument` such as a course lesson on every platform.
/// Inline text reuses the rich-text span renderer, so styles, colors, ruby,
/// and links match rich-text fields. Long documents lay out lazily, so a
/// lesson with hundreds of blocks appears progressively as it scrolls.
public struct RichDocumentView: View {
    let document: RichDocument
    let context: DocumentRenderContext

    public init(document: RichDocument, mediaStore: MediaStore? = nil, isAnswerRevealed: Bool = true,
                textStyle: ContentTextStyle = .body) {
        self.document = document
        context = DocumentRenderContext(mediaStore: mediaStore, isAnswerRevealed: isAnswerRevealed,
                                        textStyle: textStyle)
    }

    public var body: some View {
        let blocks = document.blocks
        Group {
            if RichDocumentLayout.rendersLazily(blockCount: blocks.count) {
                LazyVStack(alignment: .leading, spacing: DocumentMetrics.blockSpacing) {
                    ForEach(blocks.indices, id: \.self) { index in
                        DocumentBlockView(block: blocks[index], context: context, depth: 0)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: DocumentMetrics.blockSpacing) {
                    ForEach(blocks.indices, id: \.self) { index in
                        DocumentBlockView(block: blocks[index], context: context, depth: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .routingInternalItemLinks()
    }
}

struct DocumentRenderContext {
    let mediaStore: MediaStore?
    let isAnswerRevealed: Bool
    let textStyle: ContentTextStyle
}

private enum DocumentMetrics {
    static let blockSpacing: CGFloat = 12
    static let nestedSpacing: CGFloat = 8
    static let cellPadding: CGFloat = 8
    static let cornerRadius: CGFloat = 8
    static let rule = Color.secondary.opacity(0.3)
    static let headerFill = Color.secondary.opacity(0.12)
}

private extension DocumentAlignment {
    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var frame: Alignment {
        switch self {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }
}

private extension RichDocumentLayout.CalloutTint {
    var color: Color {
        switch self {
        case .blue: .blue
        case .teal: .teal
        case .orange: .orange
        case .green: .green
        case .red: .red
        }
    }
}

// MARK: - Blocks

struct DocumentBlockView: View {
    let block: DocumentBlock
    let context: DocumentRenderContext
    let depth: Int
    /// Header table cells render their text bold.
    var emphasized = false

    var body: some View {
        if depth > RichDocumentLayout.maximumRenderedDepth {
            Text(RichDocument(blocks: [block]).plainText)
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch block {
        case let .paragraph(inlines, alignment):
            DocumentInlineView(inlines: inlines, context: context, alignment: alignment.text,
                               emphasized: emphasized)
                .frame(maxWidth: .infinity, alignment: alignment.frame)
        case let .heading(inlines, level, number):
            let style = RichDocumentLayout.headingStyle(level: level)
            let prefix = RichDocumentLayout.headingPrefix(number: number).map { [DocumentInline.span(Span($0))] } ?? []
            DocumentInlineView(inlines: prefix + inlines, context: context, textStyle: style, emphasized: true)
                .font(style.font.bold())
                .padding(.top, level <= 1 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case let .list(style, start, items):
            DocumentListView(style: style, start: start, items: items, context: context, depth: depth)
        case let .table(rows):
            DocumentTableView(rows: rows, context: context, depth: depth)
        case let .callout(kind, title, blocks):
            DocumentCalloutView(kind: kind, title: title, blocks: blocks, context: context, depth: depth)
        case let .example(sentence, translation, audio):
            DocumentExampleView(sentence: sentence, translation: translation, audio: audio, context: context)
        case let .media(reference, caption):
            VStack(alignment: .leading, spacing: 4) {
                ResolvedMediaView(reference: reference, isAnswerRevealed: context.isAnswerRevealed,
                                  store: context.mediaStore)
                if let caption, !caption.isEmpty {
                    DocumentInlineView(inlines: caption, context: context, textStyle: .caption, secondary: true)
                        .font(.caption)
                }
            }
        case let .collapsible(title, blocks):
            DocumentCollapsibleView(title: title, blocks: blocks, context: context, depth: depth)
        case .divider:
            Divider().padding(.vertical, 4)
        }
    }
}

/// A vertical run of nested blocks.
private struct DocumentBlockStack: View {
    let blocks: [DocumentBlock]
    let context: DocumentRenderContext
    let depth: Int
    var alignment: HorizontalAlignment = .leading
    var emphasized = false

    var body: some View {
        VStack(alignment: alignment, spacing: DocumentMetrics.nestedSpacing) {
            ForEach(blocks.indices, id: \.self) { index in
                DocumentBlockView(block: blocks[index], context: context, depth: depth, emphasized: emphasized)
            }
        }
    }
}

private struct DocumentListView: View {
    let style: DocumentListStyle
    let start: Int
    let items: [[DocumentBlock]]
    let context: DocumentRenderContext
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(RichDocumentLayout.listMarker(style: style, start: start, index: index, depth: depth))
                        .font(context.textStyle.font)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: style == .bullet ? 12 : 24, alignment: .trailing)
                    DocumentBlockStack(blocks: items[index], context: context, depth: depth + 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct DocumentCalloutView: View {
    let kind: DocumentCalloutKind
    let title: [DocumentInline]?
    let blocks: [DocumentBlock]
    let context: DocumentRenderContext
    let depth: Int

    var body: some View {
        let style = RichDocumentLayout.calloutStyle(kind)
        let tint = style.tint.color
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: style.systemImage)
                .foregroundStyle(tint)
                .font(context.textStyle.font)
                .accessibilityLabel(style.accessibilityLabel)
            VStack(alignment: .leading, spacing: DocumentMetrics.nestedSpacing) {
                if let title, !title.isEmpty {
                    DocumentInlineView(inlines: title, context: context, emphasized: true)
                }
                DocumentBlockStack(blocks: blocks, context: context, depth: depth + 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: DocumentMetrics.cornerRadius))
        .overlay(alignment: .leading) {
            Rectangle().fill(tint).frame(width: 3).accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: DocumentMetrics.cornerRadius))
        .accessibilityElement(children: .contain)
    }
}

private struct DocumentExampleView: View {
    let sentence: [DocumentInline]
    let translation: [DocumentInline]?
    let audio: MediaRef?
    let context: DocumentRenderContext

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                DocumentInlineView(inlines: sentence, context: context)
                if let translation, !translation.isEmpty {
                    DocumentInlineView(inlines: translation, context: context, secondary: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let audio {
                InlineAudioButton(reference: audio, context: context)
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
            Rectangle().fill(DocumentMetrics.rule).frame(width: 2).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct DocumentCollapsibleView: View {
    let title: [DocumentInline]
    let blocks: [DocumentBlock]
    let context: DocumentRenderContext
    let depth: Int
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            DocumentBlockStack(blocks: blocks, context: context, depth: depth + 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            DocumentInlineView(inlines: title, context: context, emphasized: true)
        }
    }
}

// MARK: - Tables

private struct DocumentTableView: View {
    let rows: [DocumentTableRow]
    let context: DocumentRenderContext
    let depth: Int

    var body: some View {
        let grid = RichDocumentLayout.tableGrid(rows)
        let scrollingWidth = RichDocumentLayout.scrollingTableWidth(columnCount: grid.columnCount)
        // A table that fits wraps its cells in the column; a wide one keeps
        // readable columns and scrolls sideways.
        ViewThatFits(in: .horizontal) {
            table(grid)
                .frame(idealWidth: scrollingWidth, maxWidth: .infinity, alignment: .leading)
            ScrollView(.horizontal) {
                table(grid).frame(width: scrollingWidth)
            }
        }
    }

    private func table(_ grid: RichDocumentLayout.TableGrid) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(grid.rows.indices, id: \.self) { rowIndex in
                GridRow {
                    ForEach(grid.rows[rowIndex].indices, id: \.self) { slotIndex in
                        let slot = grid.rows[rowIndex][slotIndex]
                        slotView(slot).gridCellColumns(slot.columnSpan)
                    }
                }
            }
        }
        // Rows take their tallest cell's height, so every cell fills its row.
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            RoundedRectangle(cornerRadius: 4).stroke(DocumentMetrics.rule).accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private func slotView(_ slot: RichDocumentLayout.TableSlot) -> some View {
        switch slot {
        case let .cell(row, index, _, _):
            let cell = rows[row].cells[index]
            DocumentBlockStack(blocks: cell.blocks, context: context, depth: depth + 1,
                               alignment: cell.alignment.horizontal, emphasized: cell.isHeader)
                .multilineTextAlignment(cell.alignment.text)
                .padding(DocumentMetrics.cellPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cell.alignment.frame)
                .background(cell.isHeader ? DocumentMetrics.headerFill : .clear)
                .modifier(CellRules(top: true))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(cell.isHeader ? .isHeader : [])
        case let .continuation(row, index, _, _):
            // The merged lower part of a row-spanning cell: same fill, no rule above.
            (rows[row].cells[index].isHeader ? DocumentMetrics.headerFill : Color.clear)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CellRules(top: false))
                .accessibilityHidden(true)
        case .empty:
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CellRules(top: true))
                .accessibilityHidden(true)
        }
    }
}

/// Each cell draws its top and leading rules; the table outline closes the edges.
private struct CellRules: ViewModifier {
    let top: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if top { Rectangle().fill(DocumentMetrics.rule).frame(height: 1) }
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(DocumentMetrics.rule).frame(width: 1)
            }
    }
}

// MARK: - Inline content

/// Inline spans and audio. Spans render through `RichSpansView`, exactly like
/// rich-text fields; audio becomes a compact play button within the line.
struct DocumentInlineView: View {
    let inlines: [DocumentInline]
    let context: DocumentRenderContext
    var textStyle: ContentTextStyle?
    var alignment: TextAlignment = .leading
    var secondary = false
    var emphasized = false

    var body: some View {
        let segments = RichDocumentLayout.inlineSegments(inlines)
        if segments.count == 1, case let .text(spans) = segments[0] {
            text(spans)
        } else if !segments.isEmpty {
            InlineFlowLayout() {
                ForEach(segments.indices, id: \.self) { index in
                    switch segments[index] {
                    case let .text(spans): text(spans)
                    case let .audio(reference): InlineAudioButton(reference: reference, context: context)
                    }
                }
            }
        }
    }

    private func text(_ spans: [Span]) -> some View {
        var styled = spans
        if emphasized { styled = RichDocumentLayout.emphasized(styled) }
        if secondary { styled = RichDocumentLayout.secondary(styled) }
        return RichSpansView(spans: styled, textStyle: textStyle ?? context.textStyle, alignment: alignment)
    }
}

/// A small play control that sits inside a sentence. Playback, audio session
/// setup, and learning-time tracking come from the shared audio clip view.
struct InlineAudioButton: View {
    let reference: MediaRef
    let context: DocumentRenderContext

    var body: some View {
        ResolvedMediaView(reference: reference, behavior: .playOnTap, isAnswerRevealed: context.isAnswerRevealed,
                          store: context.mediaStore)
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .fixedSize()
    }
}

/// Lays segments out in lines, wrapping before a segment that doesn't fit.
/// A segment wider than the line starts a new line and wraps within it.
struct InlineFlowLayout: Layout {
    var spacing: CGFloat = 4
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, arrangement.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let limit = width.flatMap { $0.isFinite ? max(1, $0) : nil } ?? .greatestFiniteMagnitude
        var frames: [CGRect] = []
        var line: [Int] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        func finishLine() {
            // Center each segment on its line so a play button sits beside its words.
            for index in line { frames[index].origin.y = y + (lineHeight - frames[index].height) / 2 }
            y += lineHeight
            line = []
            x = 0
            lineHeight = 0
        }

        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if !line.isEmpty, x + spacing + size.width > limit {
                finishLine()
                y += lineSpacing
            }
            let start = line.isEmpty ? 0 : x + spacing
            if start + size.width > limit {
                size = subview.sizeThatFits(ProposedViewSize(width: limit - start, height: nil))
            }
            frames.append(CGRect(x: start, y: 0, width: size.width, height: size.height))
            line.append(index)
            x = start + size.width
            lineHeight = max(lineHeight, size.height)
            usedWidth = max(usedWidth, x)
        }
        if !line.isEmpty { finishLine() }
        return (CGSize(width: usedWidth, height: y), frames)
    }
}

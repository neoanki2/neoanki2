import CoreText
import NeoAnkiCore
import SwiftUI

#if os(macOS)
import AppKit
private typealias NativeColor = NSColor
#else
import UIKit
private typealias NativeColor = UIColor
#endif

/// Core Text lays out the base and reading together, including ascent and line breaks.
/// On-demand readings keep their row reserved, so revealing one by tap or
/// click never reflows the text; "Show all readings" draws them all.
public struct RubyText: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @AppStorage(ReaderSettings.showAllReadingsKey) private var showsAllReadings = false
    @State private var visibility = RubyReadingVisibility()

    let spans: [Span]
    let attributed: NSAttributedString
    let alignment: TextAlignment

    public init(_ spans: [Span], attributed: NSAttributedString, alignment: TextAlignment) {
        self.spans = spans
        self.attributed = attributed
        self.alignment = alignment
    }

    public var body: some View {
        let measurement = preparedText()
        RubyLayout(drawing: measurement) {
            Canvas { context, size in
                context.withCGContext { cg in measurement.draw(in: cg, size: size) }
            }
            .overlay {
                if spans.contains(where: { $0.link != nil }) || hasHiddenToggles {
                    GeometryReader { proxy in
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { point in tap(at: point, size: proxy.size, in: measurement) }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Text(spokenText))
            .accessibilityInputLabels([Text(verbatim: attributed.string)])
            .accessibilityActions {
                if hasHiddenToggles {
                    Button(visibility.allRevealed(in: spans) ? "Hide Readings" : "Show Readings") {
                        visibility.toggleAll(in: spans)
                    }
                }
            }
        }
        .onChange(of: spans) { visibility = RubyReadingVisibility() }
    }

    /// On-demand readings respond to taps unless the reader shows them all.
    private var hasHiddenToggles: Bool {
        !showsAllReadings && spans.contains(where: RubyReadingVisibility.isOnDemand)
    }

    private func tap(at point: CGPoint, size: CGSize, in drawing: RubyDrawing) {
        if !showsAllReadings, let span = drawing.readingSpan(at: point, size: size),
           visibility.toggle(span, in: spans) {
            return
        }
        if let url = drawing.link(at: point, size: size) { openURL(url) }
    }

    private func showsReading(at index: Int) -> Bool {
        visibility.showsReading(of: spans[index], at: index, showsAll: showsAllReadings)
    }

    private var spokenText: AttributedString {
        spans.enumerated().reduce(into: AttributedString()) { result, entry in
            let (index, span) = entry
            // A hidden reading isn't spoken either; the base keeps its language.
            var part = AttributedString(showsReading(at: index) ? span.ruby?.reading ?? span.text : span.text)
            part.languageIdentifier = span.language ?? (span.ruby == nil ? nil : "ja")
            result.append(part)
        }
    }

    private func preparedText() -> RubyDrawing {
        let value = NSMutableAttributedString(attributedString: attributed)
        let paragraph = NSMutableParagraphStyle()
        switch alignment {
        case .leading: paragraph.alignment = .natural
        case .center: paragraph.alignment = .center
        case .trailing: paragraph.alignment = .right
        }
        paragraph.lineBreakMode = .byWordWrapping
        value.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))

        var offset = 0
        var readings: [RubyDrawing.Reading] = []
        for (spanIndex, span) in spans.enumerated() {
            let range = NSRange(location: offset, length: span.text.utf16.count)
            offset += range.length
            guard range.length > 0 else { continue }
            if let language = span.language ?? (span.ruby == nil ? nil : "ja") {
                value.addAttribute(NSAttributedString.Key(kCTLanguageAttributeName as String), value: language, range: range)
            }
            var foreground: CGColor?
            if let color = value.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NativeColor {
                let resolved = resolved(color)
                foreground = resolved
                value.removeAttribute(.foregroundColor, range: range)
                value.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: resolved, range: range)
            }
            if let background = value.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NativeColor {
                value.addAttribute(RubyDrawing.background, value: resolved(background), range: range)
            }
            if let ruby = span.ruby {
                let color = foreground ?? CGColor(gray: colorScheme == .dark ? 1 : 0, alpha: 1)
                let font = value.attribute(.font, at: range.location, effectiveRange: nil)
                #if os(macOS)
                let pointSize = (font as? NSFont)?.pointSize ?? NSFont.systemFontSize
                #else
                let pointSize = (font as? UIFont)?.pointSize ?? UIFont.systemFontSize
                #endif
                let language = (span.language ?? "ja") as CFString
                let readingFont = CTFontCreateUIFontForLanguage(.system, pointSize * 0.55, language)
                    ?? CTFontCreateWithName("Helvetica" as CFString, pointSize * 0.55, nil)
                let attributes: [String: Any] = [
                    kCTFontAttributeName as String: readingFont,
                    kCTForegroundColorAttributeName as String: color,
                    kCTLanguageAttributeName as String: language,
                ]
                let reading = NSAttributedString(
                    string: ruby.reading,
                    attributes: Dictionary(uniqueKeysWithValues: attributes.map { (NSAttributedString.Key($0.key), $0.value) })
                )
                // Keep native ruby metrics and wrapping. Draw the reading at
                // the base glyphs' measured offset so mixed font runs don't
                // add their preceding advances a second time in CTFrameDraw.
                var measurementAttributes = attributes
                measurementAttributes[kCTForegroundColorAttributeName as String] = CGColor(gray: 0, alpha: 0)
                let annotation = CTRubyAnnotationCreateWithAttributes(
                    .center, .none, .before, ruby.reading as CFString, measurementAttributes as CFDictionary
                )
                value.addAttribute(NSAttributedString.Key(kCTRubyAnnotationAttributeName as String),
                                   value: annotation, range: range)
                readings.append(.init(range: range, text: reading, baseSize: pointSize, spanIndex: spanIndex,
                                      isVisible: showsReading(at: spanIndex), hintColor: color))
            }
        }
        return RubyDrawing(text: NSAttributedString(attributedString: value), readings: readings)
    }

    private func resolved(_ color: NativeColor) -> CGColor {
        #if os(macOS)
        var result: CGColor?
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        appearance?.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result ?? color.cgColor
        #else
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        return color.resolvedColor(with: traits).cgColor
        #endif
    }
}

private struct RubyLayout: Layout {
    let drawing: RubyDrawing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        drawing.size(for: proposal.width)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

// The attributed text and its Core Text attributes are immutable. Layout
// creates fresh frames instead of sharing Core Text layout objects.
private struct RubyDrawing: @unchecked Sendable {
    struct Reading {
        let range: NSRange
        let text: NSAttributedString
        let baseSize: CGFloat
        let spanIndex: Int
        /// Hidden on-demand readings keep their row but draw a dotted hint.
        let isVisible: Bool
        let hintColor: CGColor
    }

    static let background = NSAttributedString.Key("NeoAnki.rubyBackground")
    let text: NSAttributedString
    let readings: [Reading]

    func size(for proposedWidth: CGFloat?) -> CGSize {
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let range = CFRange(location: 0, length: text.length)
        let width = proposedWidth.flatMap { $0.isFinite ? max(1, $0) : nil }
        let measured = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, range, nil, CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude), nil
        )
        return CGSize(width: width ?? ceil(measured.width), height: ceil(measured.height) + 3)
    }

    private func frame(in size: CGSize) -> CTFrame {
        // A few extra points protect the first and last glyph bounds from rounding.
        let path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        return CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text),
                                        CFRange(location: 0, length: text.length), path, nil)
    }

    func draw(in context: CGContext, size: CGSize) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        let frame = frame(in: size)
        forEachRun(in: frame) { run, origin, bounds in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            if let background = attributes[Self.background.rawValue] {
                context.setFillColor(background as! CGColor)
                context.fill(bounds.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        CTFrameDraw(frame, context)
        drawReadings(in: frame, context: context)
        forEachRun(in: frame) { run, origin, bounds in
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let strike = attributes[NSAttributedString.Key.strikethroughStyle.rawValue] as? NSNumber,
                  strike.intValue != 0,
                  let color = attributes[kCTForegroundColorAttributeName as String] else { return }
            context.setFillColor(color as! CGColor)
            let y = origin.y + bounds.maxY * 0.29
            context.fill(CGRect(x: origin.x + bounds.minX, y: y, width: bounds.width, height: max(1, bounds.height * 0.045)))
        }
    }

    private func drawReadings(in frame: CTFrame, context: CGContext) {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        var nextReading = 0
        for (line, origin) in zip(lines, origins) {
            let range = CTLineGetStringRange(line)
            while nextReading < readings.count && readings[nextReading].range.location < range.location + range.length {
                let reading = readings[nextReading]
                nextReading += 1
                guard reading.isVisible else {
                    drawHiddenHint(for: reading, in: line, origin: origin, context: context)
                    continue
                }
                let readingLine = CTLineCreateWithAttributedString(reading.text)
                let width = CTLineGetTypographicBounds(readingLine, nil, nil, nil)
                let left = CTLineGetOffsetForStringIndex(line, reading.range.location, nil)
                let right = CTLineGetOffsetForStringIndex(line, NSMaxRange(reading.range), nil)
                // Native line metrics reserve a ruby row above the base. Hang
                // the reading by its measured ascent inside that row.
                var ascent: CGFloat = 0
                var readingAscent: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, nil, nil)
                CTLineGetTypographicBounds(readingLine, &readingAscent, nil, nil)
                let y = max(reading.baseSize * 0.86, ascent - readingAscent)
                context.textPosition = CGPoint(x: origin.x + (left + right - width) / 2, y: origin.y + y)
                CTLineDraw(readingLine, context)
            }
        }
    }

    /// A dotted underline marks a word whose reading appears on tap.
    private func drawHiddenHint(for reading: Reading, in line: CTLine, origin: CGPoint, context: CGContext) {
        let left = CTLineGetOffsetForStringIndex(line, reading.range.location, nil)
        let right = CTLineGetOffsetForStringIndex(line, NSMaxRange(reading.range), nil)
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(line, nil, &descent, nil)
        let thickness = max(1, reading.baseSize * 0.06)
        let y = origin.y - min(descent * 0.5, reading.baseSize * 0.15)
        context.saveGState()
        context.setStrokeColor(reading.hintColor.copy(alpha: 0.55) ?? reading.hintColor)
        context.setLineWidth(thickness)
        context.setLineDash(phase: 0, lengths: [thickness, thickness * 2])
        context.move(to: CGPoint(x: origin.x + left, y: y))
        context.addLine(to: CGPoint(x: origin.x + right, y: y))
        context.strokePath()
        context.restoreGState()
    }

    /// The span whose base or reading row is under `point`, in view coordinates.
    func readingSpan(at point: CGPoint, size: CGSize) -> Int? {
        let frame = frame(in: size)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let target = CGPoint(x: point.x, y: size.height - point.y)
        for (line, origin) in zip(lines, origins) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            guard target.y >= origin.y - descent, target.y <= origin.y + ascent else { continue }
            let range = CTLineGetStringRange(line)
            for reading in readings where reading.range.location >= range.location
                && reading.range.location < range.location + range.length {
                let left = CTLineGetOffsetForStringIndex(line, reading.range.location, nil)
                let right = CTLineGetOffsetForStringIndex(line, NSMaxRange(reading.range), nil)
                if target.x >= origin.x + left, target.x <= origin.x + right { return reading.spanIndex }
            }
        }
        return nil
    }

    private func forEachRun(in frame: CTFrame, _ visit: (CTRun, CGPoint, CGRect) -> Void) {
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        for (line, origin) in zip(lines, origins) {
            for run in CTLineGetGlyphRuns(line) as! [CTRun] where CTRunGetGlyphCount(run) > 0 {
                var position = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let width = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil)
                visit(run, origin, CGRect(x: position.x, y: position.y - descent,
                                          width: width, height: ascent + descent))
            }
        }
    }

    func link(at point: CGPoint, size: CGSize) -> URL? {
        let frame = frame(in: size)
        var result: URL?
        forEachRun(in: frame) { run, origin, bounds in
            guard bounds.offsetBy(dx: origin.x, dy: origin.y).contains(CGPoint(x: point.x, y: size.height - point.y))
            else { return }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            result = attributes[NSAttributedString.Key.link.rawValue] as? URL
        }
        return result
    }
}

import AppKit
import NeoAnkiCore
import NeoAnkiSharedUI
import SwiftUI
import Testing
@testable import NeoAnki2
@testable import NeoAnkiTextEditing

@MainActor
private final class RubyUndoTextView: NSTextView {
    private let editingUndoManager = UndoManager()
    override var undoManager: UndoManager? { editingUndoManager }
}

@Test @MainActor func nativeRubyEditorPreservesDistinctRunsAndInvalidatesEditedBase() throws {
    let annotation = RubyAnnotation(reading: "たなか")
    let spans = [Span("田中", ruby: annotation, language: "ja"),
                 Span("田中", ruby: annotation, language: "ja"), Span("です。", language: "ja")]
    let native = NSMutableAttributedString(attributedString: SpanFormatting.attributedString(from: spans))
    #expect(SpanFormatting.spans(from: native) == spans)
    let target = try #require(RubyEditorRun.target(in: native, selection: NSRange(location: 0, length: 1),
                                                  spans: SpanFormatting.spans))
    #expect(target.range == NSRange(location: 0, length: 2))
    target.apply("たちゅう", to: native)
    #expect(SpanFormatting.spans(from: native).map(\.ruby?.reading) == ["たちゅう", "たなか", nil])
    native.replaceCharacters(in: NSRange(location: 0, length: 1), with: "村")
    let edited = SpanFormatting.spans(from: native)
    #expect(edited[0].ruby == nil)
    #expect(edited[1].ruby == annotation)
}

@Test @MainActor func nativeRubyReadingEditsSupportUndoAndRedo() throws {
    let editor = RubyUndoTextView(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
    let storage = try #require(editor.textStorage)
    let undo = try #require(editor.undoManager)
    undo.groupsByEvent = false
    storage.setAttributedString(SpanFormatting.attributedString(from: [Span("田中")]))
    let range = NSRange(location: 0, length: 2)
    editor.setSelectedRange(range)
    let target = try #require(RubyEditorRun.target(in: storage, selection: range, spans: SpanFormatting.spans))

    undo.beginUndoGrouping()
    RichTextEditing.setReading("たなか", target: target, in: editor)
    undo.endUndoGrouping()
    #expect(SpanFormatting.spans(from: storage).first?.ruby?.reading == "たなか")
    undo.undo()
    #expect(SpanFormatting.spans(from: storage) == [Span("田中")])
    undo.redo()
    #expect(SpanFormatting.spans(from: storage).first?.ruby?.reading == "たなか")
}

@Test @MainActor func nativeRubyUsesMeasuredAscentAndPreservesOrdinaryParentheses() throws {
    let spans = [
        Span("田中", styles: [.bold], ruby: RubyAnnotation(reading: "たなか"), language: "ja"),
        Span("さんが"), Span("学校", ruby: RubyAnnotation(reading: "がっこう"), language: "ja"),
        Span("に来ました（例）。"),
    ]
    let base = spans.map { span in
        var copy = span
        copy.ruby = nil
        return copy
    }

    func image(_ spans: [Span], width: CGFloat, color: ColorScheme) throws -> CGImage {
        let renderer = ImageRenderer(content:
            ContentValueView(value: .rich(spans), richTextPointSize: 26, textAlignment: .leading)
                .frame(width: width)
                .padding(16)
                .background(color == .dark ? Color.black : Color.white)
                .environment(\.colorScheme, color)
        )
        renderer.scale = 2
        return try #require(renderer.cgImage)
    }

    let wide = try image(spans, width: 560, color: .light)
    let plain = try image(base, width: 560, color: .light)
    let narrow = try image(spans, width: 180, color: .dark)
    #expect(wide.height > plain.height + 8)
    #expect(narrow.height > wide.height)
    #expect(ItemDisplay.plainText(from: .rich(spans)) == "田中さんが学校に来ました（例）。")

    func hasInk(_ image: CGImage) throws -> Bool {
        let bytes = try #require(image.dataProvider?.data) as Data
        let stride = image.bitsPerPixel / 8
        let background = bytes.prefix(stride)
        return Swift.stride(from: 0, to: bytes.count - stride, by: stride).contains { start in
            bytes[start..<(start + stride)] != background
        }
    }
    #expect(try hasInk(wide))
    #expect(try hasInk(narrow))
    let bitmap = NSBitmapImageRep(cgImage: wide)
    let secondReadingIsAboveItsBase = (280..<380).contains { x in
        (36..<62).contains { y in
            guard let ink = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return ink.redComponent < 0.5
        }
    }
    #expect(secondReadingIsAboveItsBase)

    if let destination = ProcessInfo.processInfo.environment["NEOANKI_RUBY_SNAPSHOTS"] {
        let directory = URL(fileURLWithPath: destination, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, image) in [("mac-ruby-light", wide), ("mac-ruby-dark-narrow", narrow), ("mac-base-text", plain)] {
            let bitmap = NSBitmapImageRep(cgImage: image)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }
}

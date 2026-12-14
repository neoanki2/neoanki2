#if os(macOS)
import AppKit
import NeoAnkiCore

/// Formatting commands for the Mac rich-text editor. Each command reads the
/// selected runs as spans, changes them, and writes them back through the
/// shared `SpanAttributes` rules, so no formatting is inferred from visuals.
enum RichTextEditing {
    struct SelectionState: Equatable, Sendable {
        var activeStyles: Set<Span.Style>
        var mixedStyles: Set<Span.Style>
        var textColor: Span.TextColor?
        var textColorIsMixed: Bool
        var textSize: Span.TextSize?
        var textSizeIsMixed: Bool
        var link: String?
        var linkIsMixed: Bool
        var rubyTarget: RubyEditorRun.Target? = nil

        static let empty = SelectionState(
            activeStyles: [],
            mixedStyles: [],
            textColor: nil,
            textColorIsMixed: false,
            textSize: nil,
            textSizeIsMixed: false,
            link: nil,
            linkIsMixed: false
        )

        var accessibilitySummary: String {
            if !mixedStyles.isEmpty || textColorIsMixed || textSizeIsMixed || linkIsMixed {
                return "Selection contains mixed formatting"
            }
            var values = activeStyles.map(\.rawValue).sorted()
            if let textColor {
                values.append("\(textColor.rawValue) text")
            }
            if let textSize {
                values.append("\(textSize.rawValue) text")
            }
            if link != nil {
                values.append("link")
            }
            return values.isEmpty ? "No active formatting" : values.joined(separator: ", ")
        }
    }

    @MainActor
    static func selectionState(in textView: NSTextView?) -> SelectionState {
        guard let textView, let textStorage = textView.textStorage else { return .empty }
        let selection = textView.selectedRange()
        var spans: [Span] = []
        if selection.length == 0 || !rangeIsValid(selection, for: textStorage.length) {
            spans = [span(from: textView.typingAttributes)]
        } else {
            textStorage.enumerateAttributes(in: selection) { attributes, _, _ in
                spans.append(span(from: attributes))
            }
        }
        var state = selectionState(from: spans)
        state.rubyTarget = RubyEditorRun.target(in: textStorage, selection: selection)
        return state
    }

    @MainActor
    static func setReading(_ reading: String?, target: RubyEditorRun.Target, in textView: NSTextView?) {
        guard let textView, let storage = textView.textStorage,
              RubyEditorRun.target(in: storage, selection: target.range) == target
        else { return }
        let before = storage.attributedSubstring(from: target.range)
        target.apply(reading, to: storage)
        registerUndo(before, in: target.range, selectedRange: textView.selectedRange(), textView: textView)
        textView.typingAttributes.removeValue(forKey: RubyEditorRun.key)
        textView.didChangeText()
    }

    @MainActor
    static func synchronizeTypingAttributes(in textView: NSTextView) {
        guard let textStorage = textView.textStorage, textStorage.length > 0 else {
            resetTypingAttributes(in: textView)
            return
        }
        let selection = textView.selectedRange()
        let location = selection.location == NSNotFound
            ? textStorage.length
            : min(max(0, selection.location), textStorage.length)
        let attributeIndex = location > 0 ? location - 1 : 0
        textView.typingAttributes = attributes(
            for: span(from: textStorage.attributes(at: attributeIndex, effectiveRange: nil))
        )
    }

    @MainActor
    static func resetTypingAttributes(in textView: NSTextView) {
        textView.typingAttributes = SpanFormatting.defaultTypingAttributes
    }

    @MainActor
    static func toggleStyle(
        _ style: Span.Style,
        in textView: NSTextView?,
        preferredRange: NSRange = NSRange(location: NSNotFound, length: 0)
    ) {
        guard let textView, let textStorage = textView.textStorage else { return }

        let range = resolvedRange(
            in: textView,
            textLength: textStorage.length,
            preferredRange: preferredRange
        )
        if range != textView.selectedRange() {
            textView.setSelectedRange(range)
        }
        let targetRange = range.length > 0 ? range : NSRange(location: range.location, length: 0)
        let isActive = styleIsActive(style, in: textStorage, range: targetRange, typingAttributes: textView.typingAttributes)
        let applying = !isActive

        if range.length == 0 {
            var span = span(from: textView.typingAttributes)
            applyStyle(style, active: applying, to: &span)
            textView.typingAttributes = attributes(for: span)
            return
        }

        applyFormatting(in: range, textView: textView) { span in
            applyStyle(style, active: applying, to: &span)
        }
    }

    @MainActor
    static func setTextColor(
        _ color: Span.TextColor?,
        in textView: NSTextView?,
        preferredRange: NSRange = NSRange(location: NSNotFound, length: 0)
    ) {
        applyFormatting(in: textView, preferredRange: preferredRange) {
            $0.textColor = color
        }
    }

    @MainActor
    static func setTextSize(
        _ size: Span.TextSize?,
        in textView: NSTextView?,
        preferredRange: NSRange = NSRange(location: NSNotFound, length: 0)
    ) {
        applyFormatting(in: textView, preferredRange: preferredRange) {
            $0.textSize = size
        }
    }

    @MainActor
    static func setLink(
        _ link: String?,
        in textView: NSTextView?,
        preferredRange: NSRange = NSRange(location: NSNotFound, length: 0)
    ) {
        if let link, !RichTextValidation.isValidLink(link) {
            return
        }
        applyFormatting(in: textView, preferredRange: preferredRange) {
            $0.link = link
        }
    }

    @MainActor
    static func clearFormatting(
        in textView: NSTextView?,
        preferredRange: NSRange = NSRange(location: NSNotFound, length: 0)
    ) {
        applyFormatting(in: textView, preferredRange: preferredRange) { span in
            span.styles = []
            span.textColor = nil
            span.textSize = nil
            span.link = nil
        }
    }

    static func sanitizedAttributedString(
        _ attributedString: NSAttributedString
    ) -> NSAttributedString {
        SpanFormatting.attributedString(from: SpanAttributes.spans(from: attributedString))
    }

    static func sanitizedSelection(
        _ selection: NSRange,
        from attributedString: NSAttributedString
    ) -> NSRange {
        let length = attributedString.length
        let start = selection.location == NSNotFound || selection.location < 0
            ? length
            : min(selection.location, length)
        let selectedLength = min(max(0, selection.length), length - start)
        let end = start + selectedLength

        func attachmentLength(before boundary: Int) -> Int {
            guard boundary > 0 else { return 0 }
            var removedLength = 0
            attributedString.enumerateAttribute(
                .attachment,
                in: NSRange(location: 0, length: boundary)
            ) { value, range, _ in
                if value != nil {
                    removedLength += range.length
                }
            }
            return removedLength
        }

        let sanitizedStart = start - attachmentLength(before: start)
        let sanitizedEnd = end - attachmentLength(before: end)
        return NSRange(
            location: sanitizedStart,
            length: max(0, sanitizedEnd - sanitizedStart)
        )
    }

    private static func selectionState(from spans: [Span]) -> SelectionState {
        guard let first = spans.first else { return .empty }
        var commonStyles = first.styles
        var allStyles = first.styles
        var textColorIsMixed = false
        var textSizeIsMixed = false
        var linkIsMixed = false

        for span in spans.dropFirst() {
            commonStyles.formIntersection(span.styles)
            allStyles.formUnion(span.styles)
            textColorIsMixed = textColorIsMixed || span.textColor != first.textColor
            textSizeIsMixed = textSizeIsMixed || span.textSize != first.textSize
            linkIsMixed = linkIsMixed || span.link != first.link
        }

        return SelectionState(
            activeStyles: commonStyles,
            mixedStyles: allStyles.subtracting(commonStyles),
            textColor: textColorIsMixed ? nil : first.textColor,
            textColorIsMixed: textColorIsMixed,
            textSize: textSizeIsMixed ? nil : first.textSize,
            textSizeIsMixed: textSizeIsMixed,
            link: linkIsMixed ? nil : first.link,
            linkIsMixed: linkIsMixed
        )
    }

    private static func rangeIsValid(_ range: NSRange, for textLength: Int) -> Bool {
        range.location != NSNotFound
            && range.location >= 0
            && range.length >= 0
            && range.location <= textLength
            && range.length <= textLength - range.location
    }

    private static func styleIsActive(
        _ style: Span.Style,
        in textStorage: NSTextStorage,
        range: NSRange,
        typingAttributes: [NSAttributedString.Key: Any]
    ) -> Bool {
        if range.length == 0 {
            return span(from: typingAttributes).styles.contains(style)
        }

        var found = false
        var allActive = true
        textStorage.enumerateAttributes(in: range) { attributes, _, stop in
            found = true
            if !span(from: attributes).styles.contains(style) {
                allActive = false
                stop.pointee = true
            }
        }
        return found && allActive
    }

    private static func applyStyle(
        _ style: Span.Style,
        active: Bool,
        to span: inout Span
    ) {
        if active {
            if style == .code {
                span.styles.remove(.highlight)
            } else if style == .highlight {
                span.styles.remove(.code)
            } else if style == .superscript {
                span.styles.remove(.subscriptText)
            } else if style == .subscriptText {
                span.styles.remove(.superscript)
            }
            span.styles.insert(style)
        } else {
            span.styles.remove(style)
        }
    }

    @MainActor
    private static func applyFormatting(
        in textView: NSTextView?,
        preferredRange: NSRange,
        update: (inout Span) -> Void
    ) {
        guard let textView, let textStorage = textView.textStorage else { return }
        let range = resolvedRange(
            in: textView,
            textLength: textStorage.length,
            preferredRange: preferredRange
        )
        if range != textView.selectedRange() {
            textView.setSelectedRange(range)
        }

        if range.length == 0 {
            var span = span(from: textView.typingAttributes)
            update(&span)
            textView.typingAttributes = attributes(for: span)
            return
        }

        applyFormatting(in: range, textView: textView, update: update)
    }

    @MainActor
    private static func applyFormatting(
        in selection: NSRange,
        textView: NSTextView,
        update: (inout Span) -> Void
    ) {
        guard let textStorage = textView.textStorage else { return }
        let range = RubyEditorRun.expandedFormattingRange(selection, in: textStorage)
        guard rangeIsValid(range, for: textStorage.length) else {
            return
        }

        let previousValue = textStorage.attributedSubstring(from: range)
        var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
        textStorage.enumerateAttributes(in: range) { attributes, subrange, _ in
            var span = span(from: attributes)
            update(&span)
            var updated = self.attributes(for: span)
            updated[RubyEditorRun.key] = attributes[RubyEditorRun.key]
            updates.append((subrange, updated))
        }

        textStorage.beginEditing()
        for (subrange, attributes) in updates {
            textStorage.setAttributes(attributes, range: subrange)
        }
        textStorage.endEditing()

        let updatedValue = textStorage.attributedSubstring(from: range)
        guard !previousValue.isEqual(to: updatedValue) else { return }

        registerUndo(
            previousValue,
            in: range,
            selectedRange: textView.selectedRange(),
            textView: textView
        )
        textView.didChangeText()
    }

    @MainActor
    private static func registerUndo(
        _ attributedString: NSAttributedString,
        in range: NSRange,
        selectedRange: NSRange,
        textView: NSTextView
    ) {
        let undoValue = UndoAttributedString(attributedString)
        textView.undoManager?.registerUndo(withTarget: textView) { target in
            MainActor.assumeIsolated {
                guard let textStorage = target.textStorage,
                      rangeIsValid(range, for: textStorage.length)
                else {
                    return
                }

                let inverseValue = textStorage.attributedSubstring(from: range)
                textStorage.replaceCharacters(in: range, with: undoValue.value)
                target.setSelectedRange(selectedRange)
                registerUndo(
                    inverseValue,
                    in: range,
                    selectedRange: selectedRange,
                    textView: target
                )
                target.didChangeText()
            }
        }
        textView.undoManager?.setActionName("Change Formatting")
    }

    @MainActor
    private static func resolvedRange(
        in textView: NSTextView,
        textLength: Int,
        preferredRange: NSRange
    ) -> NSRange {
        let selection = textView.selectedRange()
        if selection.length > 0,
           rangeIsValid(selection, for: textLength) {
            return selection
        }
        if preferredRange.length > 0,
           rangeIsValid(preferredRange, for: textLength) {
            return preferredRange
        }
        let location = selection.location == NSNotFound
            ? textLength
            : min(selection.location, textLength)
        return NSRange(location: location, length: 0)
    }

    private static func span(
        from attributes: [NSAttributedString.Key: Any]
    ) -> Span {
        SpanAttributes.span("x", attributes: attributes)
    }

    private static func attributes(
        for span: Span
    ) -> [NSAttributedString.Key: Any] {
        SpanAttributes.attributes(for: span, style: AppKitSpanStyle())
    }
}

private final class UndoAttributedString: @unchecked Sendable {
    let value: NSAttributedString

    init(_ value: NSAttributedString) {
        self.value = NSAttributedString(attributedString: value)
    }
}
#endif

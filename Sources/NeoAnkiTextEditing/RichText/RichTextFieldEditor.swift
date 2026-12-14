#if os(macOS)
import AppKit
import NeoAnkiCore
import SwiftUI

final class TextViewHolder {
    weak var textView: NSTextView?
    var lastSelectedRange = NSRange(location: NSNotFound, length: 0)
}

/// Avoid AppKit's synchronous HTML-to-attributed-string paste path. Some
/// clipboard providers answer that request through an XPC service that can
/// stall the main thread; rich formatting can still be applied with the editor
/// toolbar after inserting the plain-text flavor.
private final class SafePasteTextView: NSTextView {
    override func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        insertText(text, replacementRange: selectedRange())
    }
}

/// The Mac rich-text field: a formatting toolbar over a native `NSTextView`
/// whose runs carry the explicit span attributes from `SpanAttributes`.
public struct RichTextFieldEditor: View {
    let label: String
    @Binding var spans: [Span]
    var accessibilityIdentifier: String?
    var isFocused: Binding<Bool>?

    @State private var textViewHolder = TextViewHolder()
    @State private var selectionFormatting = RichTextEditing.SelectionState.empty
    @State private var linkDraft = "https://"
    @State private var isLinkEditorPresented = false
    @FocusState private var isLinkFieldFocused: Bool
    @State private var readingTarget: RubyEditorRun.Target?
    @State private var readingDraft = ""
    @State private var showsReadingEditor = false

    public init(
        label: String,
        spans: Binding<[Span]>,
        accessibilityIdentifier: String? = nil,
        isFocused: Binding<Bool>? = nil
    ) {
        self.label = label
        _spans = spans
        self.accessibilityIdentifier = accessibilityIdentifier
        self.isFocused = isFocused
    }

    public static func listCell(_ field: FieldDef, spans: Binding<[Span]>) -> AnyView {
        AnyView(RichTextFieldEditor(label: field.name, spans: spans))
    }

    public var body: some View {
        // Matches the Mac shell's `DesignSystem.Spacing.rowTight` and `Typography.uiHint`.
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            formattingToolbar

            RichTextEditorRepresentable(
                label: label,
                spans: $spans,
                accessibilityIdentifier: accessibilityIdentifier,
                textViewHolder: textViewHolder,
                isFocused: isFocused,
                selectionFormatting: $selectionFormatting
            )
            .frame(minHeight: 88)
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }

            if ProcessInfo.processInfo.environment["NEOANKI_TESTING"] == "1",
               let accessibilityIdentifier {
                Text(SpanFormatting.testingDescription(from: spans))
                    .accessibilityIdentifier("\(accessibilityIdentifier)-spans")
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
            }
        }
        .alert("Add Link", isPresented: $isLinkEditorPresented) {
            TextField("https://example.com", text: $linkDraft)
                .focused($isLinkFieldFocused)
            Button("Cancel", role: .cancel) {}
            Button("Apply") {
                guard let link = normalizedLinkDraft else { return }
                RichTextEditing.setLink(
                    link,
                    in: textViewHolder.textView,
                    preferredRange: textViewHolder.lastSelectedRange
                )
                refreshSelectionFormatting()
            }
            .disabled(normalizedLinkDraft == nil)
        } message: {
            Text("Use an HTTP, HTTPS, or mailto link.")
        }
        .onChange(of: isLinkEditorPresented) { _, isPresented in
            if isPresented {
                isLinkFieldFocused = true
            } else {
                textViewHolder.textView?.window?.makeFirstResponder(textViewHolder.textView)
            }
        }
        .alert(readingTarget?.annotation == nil ? "Add Reading" : "Edit Reading", isPresented: $showsReadingEditor) {
            TextField("Reading", text: $readingDraft)
            Button("Cancel", role: .cancel) {}
            Button("Apply") { changeReading(readingDraft) }
                .disabled(readingTarget?.accepts(readingDraft) != true)
        } message: {
            if let readingTarget { Text(readingTarget.base) }
        }
    }

    private var formattingToolbar: some View {
        HStack(spacing: 2) {
            FormatButton(title: "Bold", systemImage: "bold", state: controlState(for: .bold), accessibilityIdentifier: formatButtonID("formatBold")) {
                RichTextEditing.toggleStyle(.bold, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }
            FormatButton(title: "Italic", systemImage: "italic", state: controlState(for: .italic), accessibilityIdentifier: formatButtonID("formatItalic")) {
                RichTextEditing.toggleStyle(.italic, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }
            FormatButton(title: "Underline", systemImage: "underline", state: controlState(for: .underline), accessibilityIdentifier: formatButtonID("formatUnderline")) {
                RichTextEditing.toggleStyle(.underline, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }
            FormatButton(title: "Strikethrough", systemImage: "strikethrough", state: controlState(for: .strikethrough), accessibilityIdentifier: formatButtonID("formatStrikethrough")) {
                RichTextEditing.toggleStyle(.strikethrough, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }
            FormatButton(title: "Highlight", systemImage: "highlighter", state: controlState(for: .highlight), accessibilityIdentifier: formatButtonID("formatHighlight")) {
                RichTextEditing.toggleStyle(.highlight, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }
            FormatButton(title: "Code", systemImage: "chevron.left.forwardslash.chevron.right", state: controlState(for: .code), accessibilityIdentifier: formatButtonID("formatCode")) {
                RichTextEditing.toggleStyle(.code, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                refreshSelectionFormatting()
            }

            Menu {
                Button("Superscript", systemImage: menuImage(for: .superscript, fallback: "textformat.superscript")) {
                    RichTextEditing.toggleStyle(.superscript, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                    refreshSelectionFormatting()
                }
                Button("Subscript", systemImage: menuImage(for: .subscriptText, fallback: "textformat.subscript")) {
                    RichTextEditing.toggleStyle(.subscriptText, in: textViewHolder.textView, preferredRange: textViewHolder.lastSelectedRange)
                    refreshSelectionFormatting()
                }

                Menu("Text Size", systemImage: "textformat.size") {
                    Button("Small", systemImage: sizeMenuImage(for: .small)) {
                        setTextSize(.small)
                    }
                    Button("Default", systemImage: sizeMenuImage(for: nil)) {
                        setTextSize(nil)
                    }
                    Button("Large", systemImage: sizeMenuImage(for: .large)) {
                        setTextSize(.large)
                    }
                }

                Menu("Text Color", systemImage: "paintpalette") {
                    Button("Default", systemImage: colorMenuImage(for: nil)) {
                        setTextColor(nil)
                    }
                    ForEach(Span.TextColor.allCases, id: \.self) { color in
                        Button {
                            setTextColor(color)
                        } label: {
                            Label {
                                Text(color.displayName)
                            } icon: {
                                Image(systemName: colorMenuImage(for: color))
                                    .foregroundStyle(Color(nsColor: SpanFormatting.nsColor(for: color)))
                            }
                        }
                    }
                }

                Divider()

                Button(selectionFormatting.link == nil ? "Add Link…" : "Edit Link…", systemImage: "link") {
                    linkDraft = selectionFormatting.link ?? "https://"
                    isLinkEditorPresented = true
                }
                Button("Remove Link", systemImage: "link.badge.minus") {
                    RichTextEditing.setLink(
                        nil,
                        in: textViewHolder.textView,
                        preferredRange: textViewHolder.lastSelectedRange
                    )
                    refreshSelectionFormatting()
                }

                Button(selectionFormatting.rubyTarget?.annotation == nil ? "Add Reading…" : "Edit Reading…",
                       systemImage: "textformat") {
                    readingTarget = selectionFormatting.rubyTarget
                    readingDraft = readingTarget?.annotation?.reading ?? ""
                    showsReadingEditor = true
                }
                .disabled(selectionFormatting.rubyTarget == nil)

                if let target = selectionFormatting.rubyTarget, target.annotation != nil {
                    Button("Remove Reading", systemImage: "minus.circle") {
                        readingTarget = target
                        changeReading(nil)
                    }
                }

                Divider()

                Button("Clear Formatting", systemImage: "eraser") {
                    RichTextEditing.clearFormatting(
                        in: textViewHolder.textView,
                        preferredRange: textViewHolder.lastSelectedRange
                    )
                    refreshSelectionFormatting()
                }
            } label: {
                Label("More Formatting", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .help("More Formatting")
            .accessibilityValue(selectionFormatting.accessibilitySummary)
            .accessibilityIdentifier(formatButtonID("formatMore") ?? "More Formatting")
        }
        .buttonStyle(.borderless)
        .controlSize(.regular)
    }

    private func formatButtonID(_ suffix: String) -> String? {
        guard let accessibilityIdentifier else { return nil }
        return "\(accessibilityIdentifier)-\(suffix)"
    }

    private var normalizedLinkDraft: String? {
        let trimmed = linkDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate = trimmed.contains("://") || trimmed.lowercased().hasPrefix("mailto:")
            ? trimmed
            : "https://\(trimmed)"
        return RichTextValidation.isValidLink(candidate) ? candidate : nil
    }

    private func setTextColor(_ color: Span.TextColor?) {
        RichTextEditing.setTextColor(
            color,
            in: textViewHolder.textView,
            preferredRange: textViewHolder.lastSelectedRange
        )
        refreshSelectionFormatting()
    }

    private func changeReading(_ reading: String?) {
        guard let readingTarget else { return }
        RichTextEditing.setReading(reading, target: readingTarget, in: textViewHolder.textView)
        refreshSelectionFormatting()
        if let textView = textViewHolder.textView { textView.window?.makeFirstResponder(textView) }
    }

    private func setTextSize(_ size: Span.TextSize?) {
        RichTextEditing.setTextSize(
            size,
            in: textViewHolder.textView,
            preferredRange: textViewHolder.lastSelectedRange
        )
        refreshSelectionFormatting()
    }

    private func controlState(for style: Span.Style) -> FormatControlState {
        if selectionFormatting.mixedStyles.contains(style) {
            return .mixed
        }
        return selectionFormatting.activeStyles.contains(style) ? .active : .inactive
    }

    private func menuImage(for style: Span.Style, fallback: String) -> String {
        switch controlState(for: style) {
        case .active: "checkmark"
        case .mixed: "minus"
        case .inactive: fallback
        }
    }

    private func sizeMenuImage(for size: Span.TextSize?) -> String {
        if selectionFormatting.textSizeIsMixed {
            return "minus"
        }
        if selectionFormatting.textSize == size {
            return "checkmark"
        }
        return switch size {
        case .small: "textformat.size.smaller"
        case .large: "textformat.size.larger"
        case nil: "textformat"
        }
    }

    private func colorMenuImage(for color: Span.TextColor?) -> String {
        if selectionFormatting.textColorIsMixed {
            return "minus.circle"
        }
        return selectionFormatting.textColor == color ? "checkmark.circle.fill" : "circle.fill"
    }

    private func refreshSelectionFormatting() {
        guard let textView = textViewHolder.textView else {
            selectionFormatting = .empty
            return
        }

        // Toolbar actions mutate NSTextStorage before the delegate publishes the
        // corresponding binding update. Keep the model in sync immediately so
        // this state change cannot make SwiftUI restore the pre-formatting value.
        let updatedSpans = SpanFormatting.spans(from: textView.attributedString())
        if updatedSpans != spans {
            spans = updatedSpans
        }
        selectionFormatting = RichTextEditing.selectionState(in: textView)
    }
}

private enum FormatControlState: String {
    case inactive = "Off"
    case active = "On"
    case mixed = "Mixed"
}

private struct FormatButton: View {
    let title: String
    let systemImage: String
    let state: FormatControlState
    var accessibilityIdentifier: String?
    let action: () -> Void

    var body: some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .padding(5)
            .background(
                state == .active ? Color.accentColor.opacity(0.18) :
                    state == .mixed ? Color.secondary.opacity(0.12) : .clear,
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .help(title)
            .accessibilityValue(state.rawValue)
            .accessibilityIdentifier(accessibilityIdentifier ?? title)
    }
}

struct RichTextEditorRepresentable: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    @Binding var spans: [Span]
    var accessibilityIdentifier: String?
    var textViewHolder: TextViewHolder
    var isFocused: Binding<Bool>?
    @Binding var selectionFormatting: RichTextEditing.SelectionState

    func makeCoordinator() -> Coordinator {
        Coordinator(
            spans: $spans,
            textViewHolder: textViewHolder,
            isFocused: isFocused,
            selectionFormatting: $selectionFormatting
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        makeNSView(coordinator: context.coordinator)
    }

    // Keep the native adapter lifecycle callable without hosting a window.
    func makeNSView(coordinator: Coordinator) -> NSScrollView {
        let textView = SafePasteTextView(frame: .zero)
        let scrollView = NativeTextEditorPolicy.makeScrollView(for: textView, inset: NSSize(width: 10, height: 10))

        textView.isRichText = true
        textView.isEditable = isEnabled
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .textColor
        textView.delegate = coordinator
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        textView.setAccessibilityLabel(label)
        coordinator.textView = textView
        textViewHolder.textView = textView

        coordinator.setAttributedString(
            SpanFormatting.attributedString(from: spans),
            preservingSelection: false
        )
        if isFocused?.wrappedValue == true {
            coordinator.requestFocus(in: textView)
        }

        return scrollView
    }

    @MainActor
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        updateNSView(scrollView, coordinator: context.coordinator)
    }

    @MainActor
    func updateNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.isEditable = isEnabled
        coordinator.textView = textView
        coordinator.updateBindings(spans: $spans, isFocused: isFocused, selectionFormatting: $selectionFormatting)
        textViewHolder.textView = textView
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        textView.setAccessibilityLabel(label)

        if isFocused?.wrappedValue == true, textView.window?.firstResponder !== textView {
            coordinator.requestFocus(in: textView)
        }

        guard !coordinator.isUpdatingFromView else { return }

        let currentSpans = SpanFormatting.spans(from: textView.attributedString())
        if currentSpans != spans {
            coordinator.setAttributedString(
                SpanFormatting.attributedString(from: spans),
                preservingSelection: true
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var spans: [Span]
        weak var textView: NSTextView?
        var isUpdatingFromView = false
        var isProgrammaticUpdate = false
        private var bindingGeneration: UInt64 = 0
        let textViewHolder: TextViewHolder
        var isFocused: Binding<Bool>?
        @Binding var selectionFormatting: RichTextEditing.SelectionState

        init(
            spans: Binding<[Span]>,
            textViewHolder: TextViewHolder,
            isFocused: Binding<Bool>?,
            selectionFormatting: Binding<RichTextEditing.SelectionState>
        ) {
            _spans = spans
            self.textViewHolder = textViewHolder
            self.isFocused = isFocused
            _selectionFormatting = selectionFormatting
        }

        func requestFocus(in textView: NSTextView) {
            let generation = bindingGeneration
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, generation == bindingGeneration,
                      self.textView === textView, isFocused?.wrappedValue == true else { return }
                textView.window?.makeFirstResponder(textView)
            }
        }

        func updateBindings(spans: Binding<[Span]>, isFocused: Binding<Bool>?,
                            selectionFormatting: Binding<RichTextEditing.SelectionState>) {
            bindingGeneration &+= 1
            _spans = spans
            self.isFocused = isFocused
            _selectionFormatting = selectionFormatting
        }

        func textDidChange(_ notification: Notification) {
            guard let textView, !isProgrammaticUpdate,
                  (notification.object as? NSTextView) === textView else { return }
            // Native user edits publish before another SwiftUI update can
            // replace the binding. Programmatic hydration is guarded above.
            sanitizeContentsIfNeeded(in: textView)
            publishSpans(from: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            if textView.typingAttributes[RubyEditorRun.key] != nil {
                textView.typingAttributes.removeValue(forKey: RubyEditorRun.key)
            }
            textViewHolder.lastSelectedRange = textView.selectedRange()
            let generation = bindingGeneration
            Task { @MainActor [weak self, weak textView] in
                guard let self, let textView, generation == bindingGeneration,
                      self.textView === textView else { return }
                selectionFormatting = RichTextEditing.selectionState(in: textView)
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            isFocused?.wrappedValue = true
        }

        func textDidEndEditing(_ notification: Notification) {
            isFocused?.wrappedValue = false
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.deleteBackward(_:)),
               textView.string.isEmpty {
                DispatchQueue.main.async { [weak textView] in
                    guard let textView, textView.string.isEmpty else { return }
                    RichTextEditing.resetTypingAttributes(in: textView)
                }
            }

            switch RichTextFocusNavigation.direction(for: commandSelector) {
            case .forward:
                isFocused?.wrappedValue = false
                textView.window?.selectNextKeyView(textView)
                return true
            case .backward:
                isFocused?.wrappedValue = false
                textView.window?.selectPreviousKeyView(textView)
                return true
            case nil:
                return false
            }
        }

        @MainActor
        func setAttributedString(_ attributedString: NSAttributedString, preservingSelection: Bool) {
            guard let textView else { return }
            isProgrammaticUpdate = true
            defer { isProgrammaticUpdate = false }

            let selectedRange = preservingSelection ? textView.selectedRange() : NSRange(location: 0, length: 0)
            textView.textStorage?.setAttributedString(attributedString)
            let length = textView.textStorage?.length ?? 0
            let clampedLocation = min(selectedRange.location, length)
            let clampedLength = min(selectedRange.length, length - clampedLocation)
            textView.setSelectedRange(NSRange(location: clampedLocation, length: clampedLength))
            if length == 0 {
                RichTextEditing.resetTypingAttributes(in: textView)
            }
            selectionFormatting = RichTextEditing.selectionState(in: textView)
        }

        @MainActor
        private func publishSpans(from textView: NSTextView) {
            let newSpans = SpanFormatting.spans(from: textView.attributedString())
            if textView.string.isEmpty {
                RichTextEditing.resetTypingAttributes(in: textView)
            }
            selectionFormatting = RichTextEditing.selectionState(in: textView)
            guard newSpans != spans else { return }

            isUpdatingFromView = true
            defer { isUpdatingFromView = false }
            spans = newSpans
        }

        @MainActor
        private func sanitizeContentsIfNeeded(in textView: NSTextView) {
            // Rewriting marked text breaks input methods while they are composing.
            guard !textView.hasMarkedText() else { return }

            let current = textView.attributedString()
            let sanitized = RichTextEditing.sanitizedAttributedString(current)
            guard !RubyEditorRun.equivalent(current, sanitized) else { return }

            isProgrammaticUpdate = true
            defer { isProgrammaticUpdate = false }

            let selectedRange = RichTextEditing.sanitizedSelection(
                textView.selectedRange(),
                from: current
            )
            textView.textStorage?.setAttributedString(sanitized)
            let length = sanitized.length
            let location = min(selectedRange.location, length)
            let selectionLength = min(selectedRange.length, length - location)
            textView.setSelectedRange(NSRange(location: location, length: selectionLength))
            RichTextEditing.synchronizeTypingAttributes(in: textView)
            selectionFormatting = RichTextEditing.selectionState(in: textView)
        }
    }
}

enum RichTextFocusNavigation {
    enum Direction: Equatable {
        case forward
        case backward
    }

    static func direction(for selector: Selector) -> Direction? {
        if selector == #selector(NSResponder.insertTab(_:)) {
            return .forward
        }
        if selector == #selector(NSResponder.insertBacktab(_:)) {
            return .backward
        }
        return nil
    }
}

private extension Span.TextColor {
    var displayName: String {
        rawValue.capitalized
    }
}
#endif

#if os(macOS)
import AppKit
import SwiftUI

/// The Mac cloze sentence editor: a plain native text view that reports its
/// selection in grapheme-cluster offsets, the unit stored cloze blanks use.
/// Tab and Shift-Tab move form focus instead of inserting a tab.
public struct ClozeTextEditor: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    @Binding var selectionStart: Int?
    @Binding var selectionLength: Int
    let accessibilityLabel: String
    let accessibilityIdentifier: String

    public init(
        text: Binding<String>,
        selectionStart: Binding<Int?>,
        selectionLength: Binding<Int>,
        accessibilityLabel: String,
        accessibilityIdentifier: String
    ) {
        _text = text
        _selectionStart = selectionStart
        _selectionLength = selectionLength
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.isEditable = isEnabled
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = NSFont.preferredFont(forTextStyle: .body)
        textView.string = text
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.setAccessibilityIdentifier(accessibilityIdentifier)

        let scrollView = NativeTextEditorPolicy.makeScrollView(for: textView, inset: NSSize(width: 5, height: 5))
        scrollView.borderType = .bezelBorder
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        textView.isEditable = isEnabled
        guard textView.string != text, !textView.hasMarkedText() else { return }
        let selectedRange = textView.selectedRange()
        textView.string = text
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        textView.setSelectedRange(NSIntersectionRange(selectedRange, NSRange(location: 0, length: text.utf16.count)))
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ClozeTextEditor

        init(parent: ClozeTextEditor) {
            self.parent = parent
        }

        public func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            updateSelection(in: textView)
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            updateSelection(in: textView)
        }

        public func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch RichTextFocusNavigation.direction(for: commandSelector) {
            case .forward:
                textView.window?.selectNextKeyView(textView)
                return true
            case .backward:
                textView.window?.selectPreviousKeyView(textView)
                return true
            case nil:
                return false
            }
        }

        private func updateSelection(in textView: NSTextView) {
            let string = textView.string
            let selected = textView.selectedRange()
            guard selected.length > 0,
                  let range = Range(selected, in: string)
            else {
                parent.selectionStart = nil
                parent.selectionLength = 0
                return
            }
            parent.selectionStart = string.distance(from: string.startIndex, to: range.lowerBound)
            parent.selectionLength = string.distance(from: range.lowerBound, to: range.upperBound)
        }
    }
}
#endif

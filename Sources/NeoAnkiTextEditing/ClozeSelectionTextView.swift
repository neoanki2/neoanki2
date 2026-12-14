#if os(iOS)
import SwiftUI
import UIKit

/// The iPhone and iPad cloze sentence editor: a plain `UITextView` that
/// reports its selection in UTF-16 offsets. The Mac counterpart is
/// `ClozeTextEditor`.
public struct ClozeSelectionTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange

    public init(text: Binding<String>, selection: Binding<NSRange>) {
        _text = text
        _selection = selection
    }

    public func makeCoordinator() -> Coordinator { Coordinator(text: $text, selection: $selection) }
    public func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.accessibilityLabel = "Cloze text"
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .body)
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 10
        view.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        return view
    }
    public func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.updateBindings(text: $text, selection: $selection)
        guard view.text != text else { return }
        // Assigning text can invoke the selection delegate synchronously. Keep
        // UIKit's programmatic updates from publishing state during rendering.
        context.coordinator.isUpdatingText = true
        defer { context.coordinator.isUpdatingText = false }
        view.text = text
    }
    @MainActor
    public final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var text: String; @Binding var selection: NSRange
        var isUpdatingText = false
        init(text: Binding<String>, selection: Binding<NSRange>) { _text = text; _selection = selection }
        func updateBindings(text: Binding<String>, selection: Binding<NSRange>) {
            _text = text; _selection = selection
        }
        public func textViewDidChange(_ textView: UITextView) {
            guard !isUpdatingText else { return }
            if text != textView.text { text = textView.text }
            updateSelection(textView)
        }
        public func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isUpdatingText else { return }
            updateSelection(textView)
        }
        private func updateSelection(_ textView: UITextView) {
            if selection != textView.selectedRange { selection = textView.selectedRange }
        }
    }
}
#endif

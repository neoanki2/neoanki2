import NeoAnkiCore

#if os(iOS)
import NeoAnkiApplication
import SwiftUI
import UIKit

struct ClozeSelectionEditor: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var text: String
    @Binding var blanks: [ClozeSpan]
    @State private var selection = NSRange(location: 0, length: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SelectionTextView(text: $text, selection: $selection)
                .modifier(MobileTextEditorHeight())
            MobileAdaptiveActionGroup {
                Button { makeCloze() } label: { Text("Make Cloze").frame(minHeight: 44) }
                    .disabled(selection.length == 0)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                if ClozeSelectionPresentation.showsClearBlanks(blanks) {
                    Button(role: .destructive) { blanks = [] } label: { Text("Clear Blanks").frame(minHeight: 44) }
                }
            }.buttonStyle(.borderless)
            Text(ClozeSelectionPresentation.status(blanks))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func makeCloze() {
        // UITextView reports UTF-16 offsets; stored offsets count grapheme
        // clusters and never split an emoji or combining sequence.
        guard let range = ClozeBlankBuilder.characterSelection(
            in: text, utf16Location: selection.location, utf16Length: selection.length
        ), let marked = try? ClozeBlankBuilder.markingSelection(
            in: text, selectionStart: range.start, selectionLength: range.length, group: nil, blanks: blanks
        ) else { return }
        blanks = marked
    }
}

private struct SelectionTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    func makeCoordinator() -> Coordinator { Coordinator(text: $text, selection: $selection) }
    func makeUIView(context: Context) -> UITextView {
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
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.updateBindings(text: $text, selection: $selection)
        guard view.text != text else { return }
        // Assigning text can invoke the selection delegate synchronously. Keep
        // UIKit's programmatic updates from publishing state during rendering.
        context.coordinator.isUpdatingText = true
        defer { context.coordinator.isUpdatingText = false }
        view.text = text
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        @Binding var text: String; @Binding var selection: NSRange
        var isUpdatingText = false
        init(text: Binding<String>, selection: Binding<NSRange>) { _text = text; _selection = selection }
        func updateBindings(text: Binding<String>, selection: Binding<NSRange>) {
            _text = text; _selection = selection
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !isUpdatingText else { return }
            if text != textView.text { text = textView.text }
            updateSelection(textView)
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isUpdatingText else { return }
            updateSelection(textView)
        }
        private func updateSelection(_ textView: UITextView) {
            if selection != textView.selectedRange { selection = textView.selectedRange }
        }
    }
}
#endif

/// The mobile cloze editor's Clear Blanks action and blank count.
enum ClozeSelectionPresentation {
    static func showsClearBlanks(_ blanks: [ClozeSpan]) -> Bool { !blanks.isEmpty }

    static func status(_ blanks: [ClozeSpan]) -> String {
        blanks.isEmpty ? "Select text, then make it a blank." : "\(blanks.count) \(blanks.count == 1 ? "blank" : "blanks")"
    }
}

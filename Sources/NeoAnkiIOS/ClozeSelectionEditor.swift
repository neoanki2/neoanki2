import NeoAnkiCore

#if os(iOS)
import NeoAnkiApplication
import NeoAnkiTextEditing
import SwiftUI
import UIKit

struct ClozeSelectionEditor: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var text: String
    @Binding var blanks: [ClozeSpan]
    @State private var selection = NSRange(location: 0, length: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClozeSelectionTextView(text: $text, selection: $selection)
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

#endif

/// The mobile cloze editor's Clear Blanks action and blank count.
enum ClozeSelectionPresentation {
    static func showsClearBlanks(_ blanks: [ClozeSpan]) -> Bool { !blanks.isEmpty }

    static func status(_ blanks: [ClozeSpan]) -> String {
        blanks.isEmpty ? "Select text, then make it a blank." : "\(blanks.count) \(blanks.count == 1 ? "blank" : "blanks")"
    }
}

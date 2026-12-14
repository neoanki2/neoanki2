import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTextEditing
import SwiftUI

struct ClozeFieldEditor: View {
    let label: String
    @Binding var text: String
    @Binding var blanks: [ClozeSpan]
    let accessibilityIdentifier: String

    @State private var selectionStart: Int?
    @State private var selectionLength: Int = 0
    @State private var errorMessage: String?
    @State private var selectedGroup: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(label)
                .font(DesignSystem.Typography.uiSecondary)

            ClozeTextEditor(
                text: $text,
                selectionStart: $selectionStart,
                selectionLength: $selectionLength,
                accessibilityLabel: label,
                accessibilityIdentifier: accessibilityIdentifier
            )
                .frame(minHeight: 100)
                .accessibilityLabel(label)
                .accessibilityIdentifier(accessibilityIdentifier)
                .onChange(of: text) { oldText, newText in
                    rebaseBlanks(from: oldText, to: newText)
                }

            HStack {
                Picker("Add to", selection: $selectedGroup) {
                    Text("New group").tag(Int?.none)
                    ForEach(Array(Set(blanks.map(\.group))).sorted(), id: \.self) { group in
                        Text("Group \(group)").tag(Optional(group))
                    }
                }
                .frame(maxWidth: 180)
                .accessibilityIdentifier("\(accessibilityIdentifier)-group")

                Button("Mark Blank") {
                    markSelectionAsBlank()
                }
                .disabled(!ClozeBlankBuilder.canMarkBlank(in: text))
                .accessibilityIdentifier("\(accessibilityIdentifier)-markBlank")

                if !blanks.isEmpty {
                    Button("Clear Blanks", role: .destructive) {
                        blanks = []
                    }
                    .accessibilityIdentifier("\(accessibilityIdentifier)-clearBlanks")
                }
            }

            if !blanks.isEmpty {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.rowTight) {
                    ForEach(Array(blanks.enumerated()), id: \.offset) { index, blank in
                        clozeBlankRow(index: index, blank: blank)
                    }
                }
            }

            if let errorMessage {
                ErrorBanner(message: errorMessage)
            }
        }
    }

    @ViewBuilder
    private func clozeBlankRow(index: Int, blank: ClozeSpan) -> some View {
        let snippet = snippet(for: blank)
        HStack(spacing: DesignSystem.Spacing.sm) {
            Text("Group \(blank.group): \"\(snippet)\"")
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)
            Picker("Group", selection: groupBinding(for: index)) {
                ForEach(Array(Set(blanks.map(\.group))).sorted(), id: \.self) { group in
                    Text("\(group)").tag(group)
                }
                Text("New").tag(ClozeBlankBuilder.nextGroup(after: blanks))
            }
            .labelsHidden()
            .frame(width: 70)
            .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-group")
            TextField("Hint", text: hintBinding(for: index))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
                .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-hint")
            Button(role: .destructive) {
                blanks.remove(at: index)
            } label: {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove blank \(snippet) from group \(blank.group)")
            .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-remove")
        }
    }

    private func groupBinding(for index: Int) -> Binding<Int> {
        Binding(
            get: { blanks[index].group },
            set: { blanks[index].group = $0 }
        )
    }

    private func hintBinding(for index: Int) -> Binding<String> {
        Binding(
            get: { blanks[index].hint ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                blanks[index].hint = trimmed.isEmpty ? nil : trimmed
            }
        )
    }

    private func snippet(for blank: ClozeSpan) -> String {
        let (endOffset, overflowed) = blank.start.addingReportingOverflow(blank.length)
        guard blank.start >= 0, blank.length > 0, !overflowed, endOffset <= text.count,
              let start = text.index(
                  text.startIndex,
                  offsetBy: blank.start,
                  limitedBy: text.endIndex
              ),
              let end = text.index(start, offsetBy: blank.length, limitedBy: text.endIndex)
        else { return "?" }
        return String(text[start ..< end])
    }

    private func markSelectionAsBlank() {
        errorMessage = nil
        do {
            if let marked = try ClozeBlankBuilder.markingSelection(
                in: text,
                selectionStart: selectionStart,
                selectionLength: selectionLength,
                group: selectedGroup,
                blanks: blanks
            ) {
                blanks = marked
            }
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
    }

    private func rebaseBlanks(from oldText: String, to newText: String) {
        let result = ClozeSpanRebaser.rebase(spans: blanks, from: oldText, to: newText)
        guard result.spans != blanks || !result.invalidated.isEmpty else { return }
        blanks = result.spans
        if let selectedGroup, !blanks.contains(where: { $0.group == selectedGroup }) {
            self.selectedGroup = nil
        }
        if let message = ClozeBlankBuilder.removedBlanksMessage(count: result.invalidated.count) {
            errorMessage = message
        }
    }

}

struct ClozeContentView: View {
    let text: String
    let blanks: [ClozeSpan]
    let revealMode: RevealMode
    let isAnswerRevealed: Bool
    var group: Int?

    var body: some View {
        Text(displayText)
            .multilineTextAlignment(.center)
            .font(DesignSystem.Typography.cardPrompt)
    }

    private var displayText: String {
        // A cloze prompt always shows the sentence with its blanks masked; the
        // blanks reveal only once the answer is shown. `revealMode` is
        // intentionally ignored for concealment so an author-selected
        // `.always` slot can't leak the answer on the prompt side.
        ClozeValidation.displayText(
            from: text,
            blanks: blanks,
            revealed: isAnswerRevealed,
            group: group
        )
    }
}

import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTextEditing
import SwiftUI

/// The cloze field editor on every platform: a native sentence editor, Mark
/// Blank for the selection (or the last word), blank groups and hints, and
/// Clear Blanks. Editing the text moves blanks with it and reports any the
/// edit removed.
public struct ClozeFieldEditor: View {
    let label: String?
    @Binding var text: String
    @Binding var blanks: [ClozeSpan]
    let accessibilityIdentifier: String

    @State private var selection = ClozeSelection()
    @State private var errorMessage: String?
    @State private var selectedGroup: Int?

    /// `label` is nil when the surrounding form already shows the field name.
    public init(label: String?, text: Binding<String>, blanks: Binding<[ClozeSpan]>, accessibilityIdentifier: String) {
        self.label = label
        _text = text
        _blanks = blanks
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let label {
                Text(label).font(.callout)
            }

            ClozeSelectableText(
                text: rebasingText,
                selection: $selection,
                accessibilityLabel: label ?? "Cloze text",
                accessibilityIdentifier: accessibilityIdentifier
            )

            ClozeActionRow {
                if !blanks.isEmpty {
                    Picker("Add to", selection: $selectedGroup) {
                        Text("New group").tag(Int?.none)
                        ForEach(groups, id: \.self) { group in
                            Text("Group \(group)").tag(Optional(group))
                        }
                    }
                    .frame(maxWidth: 180)
                    .accessibilityIdentifier("\(accessibilityIdentifier)-group")
                }

                Button("Mark Blank") { markSelectionAsBlank() }
                    .disabled(!ClozeBlankBuilder.canMarkBlank(in: text))
                    .accessibilityIdentifier("\(accessibilityIdentifier)-markBlank")

                if ClozeSelectionPresentation.showsClearBlanks(blanks) {
                    Button("Clear Blanks", role: .destructive) { blanks = [] }
                        .accessibilityIdentifier("\(accessibilityIdentifier)-clearBlanks")
                }
            }

            ForEach(Array(blanks.enumerated()), id: \.offset) { index, blank in
                blankRow(index: index, blank: blank)
            }

            Text(ClozeSelectionPresentation.status(blanks, in: text))
                .font(.caption).foregroundStyle(.secondary)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Error, \(errorMessage)")
                    // VoiceOver hears the error as soon as it appears, as with the
                    // error banner this editor replaced.
                    .task(id: errorMessage) {
                        AccessibilityNotification.Announcement("Error, \(errorMessage)").post()
                    }
            }
        }
    }

    private var groups: [Int] { Array(Set(blanks.map(\.group))).sorted() }

    /// Text edits keep blanks on the same words, or drop the ones they cut.
    private var rebasingText: Binding<String> {
        Binding(get: { text }, set: { newText in
            let result = ClozeSpanRebaser.rebase(spans: blanks, from: text, to: newText)
            text = newText
            guard result.spans != blanks || !result.invalidated.isEmpty else { return }
            blanks = result.spans
            if let selectedGroup, !blanks.contains(where: { $0.group == selectedGroup }) { self.selectedGroup = nil }
            if let message = ClozeBlankBuilder.removedBlanksMessage(count: result.invalidated.count) {
                errorMessage = message
            }
        })
    }

    private func blankRow(index: Int, blank: ClozeSpan) -> some View {
        let snippet = snippet(for: blank)
        return HStack(spacing: 12) {
            Text("Group \(blank.group): \"\(snippet)\"")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Picker("Group", selection: Binding(get: { blanks[index].group }, set: { blanks[index].group = $0 })) {
                ForEach(groups, id: \.self) { group in Text("\(group)").tag(group) }
                Text("New").tag(ClozeBlankBuilder.nextGroup(after: blanks))
            }
            .labelsHidden()
            .frame(width: 70)
            .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-group")
            TextField("Cue", text: Binding(get: { blanks[index].hint ?? "" }, set: { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                blanks[index].hint = trimmed.isEmpty ? nil : trimmed
            }))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 160)
            .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-hint")
            Button(role: .destructive) { blanks.remove(at: index) } label: {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove blank \(snippet) from group \(blank.group)")
            .accessibilityIdentifier("\(accessibilityIdentifier)-blank\(index)-remove")
        }
    }

    private func snippet(for blank: ClozeSpan) -> String {
        let (endOffset, overflowed) = blank.start.addingReportingOverflow(blank.length)
        guard blank.start >= 0, blank.length > 0, !overflowed, endOffset <= text.count,
              let start = text.index(text.startIndex, offsetBy: blank.start, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: blank.length, limitedBy: text.endIndex)
        else { return "?" }
        return String(text[start ..< end])
    }

    private func markSelectionAsBlank() {
        errorMessage = nil
        do {
            if let marked = try ClozeBlankBuilder.markingSelection(
                in: text, selectionStart: selection.start, selectionLength: selection.length,
                group: selectedGroup, blanks: blanks
            ) {
                blanks = marked
            }
        } catch {
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
    }
}

/// The cloze editor's Clear Blanks action and blank count.
public enum ClozeSelectionPresentation {
    public static func showsClearBlanks(_ blanks: [ClozeSpan]) -> Bool { !blanks.isEmpty }

    public static func status(_ blanks: [ClozeSpan], in text: String = "") -> String {
        if blanks.isEmpty { return "Select text, then make it a blank." }
        if ClozeValidation.hasUncuedBlanks(text: text, blanks: blanks) { return "Add a cue for each blank." }
        return "\(blanks.count) \(blanks.count == 1 ? "blank" : "blanks")"
    }
}

/// A selection in grapheme-cluster offsets, the unit stored blanks use.
struct ClozeSelection: Equatable {
    var start: Int?
    var length = 0
}

/// Buttons side by side, stacked at accessibility text sizes.
private struct ClozeActionRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout { content() }
    }
}

/// The native sentence editor: AppKit's `ClozeTextEditor` reports grapheme
/// offsets; UIKit's `ClozeSelectionTextView` reports UTF-16 offsets, which
/// are converted here and never split an emoji or combining sequence.
private struct ClozeSelectableText: View {
    @Binding var text: String
    @Binding var selection: ClozeSelection
    let accessibilityLabel: String
    let accessibilityIdentifier: String

    #if os(iOS)
    @State private var range = NSRange(location: 0, length: 0)
    #endif

    var body: some View {
        #if os(macOS)
        ClozeTextEditor(
            text: $text, selectionStart: $selection.start, selectionLength: $selection.length,
            accessibilityLabel: accessibilityLabel, accessibilityIdentifier: accessibilityIdentifier
        )
        .frame(minHeight: 100)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityIdentifier)
        #else
        ClozeSelectionTextView(text: $text, selection: $range)
            .modifier(MobileTextEditorHeight())
            .accessibilityIdentifier(accessibilityIdentifier)
            .onChange(of: range) { _, range in
                let characters = ClozeBlankBuilder.characterSelection(
                    in: text, utf16Location: range.location, utf16Length: range.length
                )
                selection = ClozeSelection(start: characters?.start, length: characters?.length ?? 0)
            }
        #endif
    }
}

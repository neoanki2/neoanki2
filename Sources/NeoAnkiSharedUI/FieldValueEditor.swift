import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiTextEditing
import SwiftUI

/// The editor for one item field, for every field type, on every platform.
/// It edits an `ItemEditorSnapshot` in place; the hosting form supplies its
/// container, focus, labels, identifiers, and the platform's media picker.
public struct FieldValueEditor<MediaEditor: View>: View {
    let field: FieldDef
    let label: String?
    @Binding var snapshot: ItemEditorSnapshot
    let focus: FocusState<UUID?>.Binding
    let accessibilityIdentifier: String
    let usesPlainTextInput: Bool
    let studyExerciseMode: StudyExercise.Mode
    let mediaStore: MediaStore?
    let trackDraftMedia: (MediaRef) -> Void
    let mediaEditor: () -> MediaEditor

    /// - Parameters:
    ///   - label: The caption each editor shows, or nil when the form row
    ///     already names the field; text inputs then prompt "Enter …".
    ///   - accessibilityIdentifier: The field's text input identifier; other
    ///     controls derive theirs from it.
    ///   - usesPlainTextInput: Edit an unformatted text field with a plain
    ///     text input instead of the rich-text editor.
    ///   - trackDraftMedia: Receives media reserved only for this draft, such
    ///     as an occlusion image, to discard if the draft is abandoned.
    ///   - media: The platform's attachment editor for audio, image, GIF, and
    ///     video fields.
    public init(
        field: FieldDef,
        label: String?,
        snapshot: Binding<ItemEditorSnapshot>,
        focus: FocusState<UUID?>.Binding,
        accessibilityIdentifier: String,
        usesPlainTextInput: Bool = false,
        studyExerciseMode: StudyExercise.Mode = .target,
        mediaStore: MediaStore?,
        trackDraftMedia: @escaping (MediaRef) -> Void = { _ in },
        @ViewBuilder media: @escaping () -> MediaEditor
    ) {
        self.field = field
        self.label = label
        _snapshot = snapshot
        self.focus = focus
        self.accessibilityIdentifier = accessibilityIdentifier
        self.usesPlainTextInput = usesPlainTextInput
        self.studyExerciseMode = studyExerciseMode
        self.mediaStore = mediaStore
        self.trackDraftMedia = trackDraftMedia
        mediaEditor = media
    }

    public var body: some View {
        switch field.type {
        case .text where usesPlainTextInput:
            TextField(prompt, text: Binding(
                get: { snapshot.text(for: field.id) }, set: { snapshot.setPlainText($0, for: field.id) }
            ), axis: .vertical)
            .accessibilityIdentifier(accessibilityIdentifier)
            .focused(focus, equals: field.id)
            .lineLimit(2...6)
        case .text, .richText:
            PlatformRichTextEditor(
                label: label, spans: $snapshot.value(\.fieldSpans, field.id, default: []),
                accessibilityIdentifier: accessibilityIdentifier, isFocused: isFocused
            )
        case .number:
            TextField(prompt, text: $snapshot.value(\.fieldText, field.id, default: ""))
                .decimalKeyboard()
                .focused(focus, equals: field.id)
                .accessibilityIdentifier(accessibilityIdentifier)
        case .checkbox:
            Toggle(label ?? field.name, isOn: Binding(
                get: { snapshot.isChecked(field.id) }, set: { snapshot.setChecked($0, for: field.id) }
            ))
        case .studyExercise:
            StudyExerciseFieldEditor(label: label ?? field.name, text: $snapshot.value(\.fieldText, field.id, default: ""),
                                     defaultMode: studyExerciseMode)
        case .cloze:
            ClozeFieldEditor(
                label: label,
                text: $snapshot.value(\.fieldText, field.id, default: ""),
                blanks: $snapshot.value(\.fieldClozeBlanks, field.id, default: []),
                accessibilityIdentifier: accessibilityIdentifier
            )
            .focused(focus, equals: field.id)
        case .imageOcclusion:
            ImageOcclusionFieldEditor(label: label ?? field.name, content: Binding(
                get: { snapshot.fieldOcclusions[field.id] },
                set: { content in
                    if let content { trackDraftMedia(content.image) }
                    snapshot.fieldOcclusions[field.id] = content
                }
            ), mediaStore: mediaStore)
        case .audio, .image, .gif, .video:
            mediaEditor()
        case .document:
            RichDocumentEditor(
                label: label,
                document: Binding(
                    get: { snapshot.document(for: field.id) }, set: { snapshot.setDocument($0, for: field.id) }
                ),
                accessibilityIdentifier: accessibilityIdentifier
            )
        }
    }

    private var prompt: String { label ?? "Enter \(field.name.lowercased())" }

    private var isFocused: Binding<Bool> {
        Binding(
            get: { focus.wrappedValue == field.id },
            set: { isFocused in
                if isFocused { focus.wrappedValue = field.id }
                else if focus.wrappedValue == field.id { focus.wrappedValue = nil }
            }
        )
    }
}

/// The native rich-text editor: on the Mac a formatting toolbar over an
/// `NSTextView` (`RichTextFieldEditor`), on iPhone and iPad a `UITextView`
/// with formatting and readings in its edit menu (`RichSpanTextEditor`).
public struct PlatformRichTextEditor: View {
    let label: String?
    @Binding var spans: [Span]
    let accessibilityIdentifier: String?
    let isFocused: Binding<Bool>?

    public init(label: String?, spans: Binding<[Span]>, accessibilityIdentifier: String? = nil,
                isFocused: Binding<Bool>? = nil) {
        self.label = label
        _spans = spans
        self.accessibilityIdentifier = accessibilityIdentifier
        self.isFocused = isFocused
    }

    public var body: some View {
        #if os(macOS)
        RichTextFieldEditor(label: label ?? "", spans: $spans, accessibilityIdentifier: accessibilityIdentifier,
                            isFocused: isFocused)
        #else
        VStack(alignment: .leading, spacing: 4) {
            if let label { Text(label).font(.subheadline).foregroundStyle(.secondary) }
            if let accessibilityIdentifier {
                RichSpanTextEditor(spans: $spans)
                    .modifier(MobileTextEditorHeight())
                    .accessibilityIdentifier(accessibilityIdentifier)
            } else {
                RichSpanTextEditor(spans: $spans)
                    .modifier(MobileTextEditorHeight())
            }
        }
        #endif
    }
}

public extension Binding where Value == ItemEditorSnapshot {
    /// One field's entry in a snapshot dictionary, reading `default` while unset.
    func value<Entry: Sendable>(_ keyPath: WritableKeyPath<ItemEditorSnapshot, [UUID: Entry]> & Sendable, _ fieldID: UUID,
                      default defaultValue: Entry) -> Binding<Entry> {
        Binding<Entry>(
            get: { wrappedValue[keyPath: keyPath][fieldID] ?? defaultValue },
            set: { wrappedValue[keyPath: keyPath][fieldID] = $0 }
        )
    }
}

private extension View {
    /// Number fields bring up the decimal keypad where there is one.
    func decimalKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.decimalPad)
        #else
        self
        #endif
    }
}

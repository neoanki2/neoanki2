import NeoAnkiApplication

/// Accessibility labels of the Card setup editor's sections and controls.
/// The editor and its isolated audit sections render these names.
public enum CardSetupEditorAccessibilityLabel {
    public static let preview = "Preview"
    public static let advanced = "Advanced"
    public static let availabilityRule = "Availability rule"
    public static let learningRoute = "Learning route"

    /// The Additional content source button names the content it shows.
    public static func editSource(_ source: CardSetupComponentSourceDraft, fields: [ItemTypeFieldDraft]) -> String {
        "Edit source, \(sourceName(source, fields: fields))"
    }

    public static func sourceName(_ source: CardSetupComponentSourceDraft, fields: [ItemTypeFieldDraft]) -> String {
        switch source {
        case let .field(id):
            return id.flatMap { selected in fields.first(where: { $0.id == selected })?.name } ?? "Choose content"
        case let .fixedText(text):
            return text.isEmpty ? "Fixed text" : text
        }
    }
}

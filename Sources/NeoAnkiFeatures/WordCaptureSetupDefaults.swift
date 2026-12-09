import NeoAnkiCore

public extension VocabularyFieldBinding {
    /// The bindings Set Up This Pair starts from. Fields keep the pair's saved
    /// binding; otherwise the first text field takes the typed word, the
    /// second the dictionary meaning, and audio fields the pronunciation.
    static func setupDefaults(for type: ItemType, current: VocabularyDeckConfiguration?) -> [VocabularyFieldBinding] {
        type.fields.enumerated().map { index, field in
            if let existing = current?.bindings.first(where: { $0.fieldID == field.id && $0.fieldType == field.type }) { return existing }
            let source: VocabularyFieldSource = [.text, .richText].contains(field.type)
                ? (index == 0 ? .typedWord : index == 1 ? .meaning : .manual) : (field.type == .audio ? .pronunciationAudio : .manual)
            return .init(fieldID: field.id, fieldType: field.type, source: source)
        }
    }
}

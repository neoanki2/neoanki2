import NeoAnkiCore

public extension VocabularyFieldBinding {
    /// The bindings Set Up This Pair starts from. Fields keep the pair's saved
    /// binding; otherwise the first text field takes the typed word, the
    /// second the dictionary meaning, and audio fields the pronunciation.
    static func setupDefaults(for type: ItemType, current: VocabularyDeckConfiguration?) -> [VocabularyFieldBinding] {
        VocabularyDeckConfiguration.suggestedBindings(for: type, existing: current)
    }
}

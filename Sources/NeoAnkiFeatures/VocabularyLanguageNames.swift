import Foundation

/// Language codes as learners read them: "Japanese" for `ja`, in the current locale.
public enum VocabularyLanguageNames {
    /// The code's name in the current locale, or the code itself when the locale has none.
    public static func name(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// Orders codes by name; codes with the same name are ordered by code.
    public static func areInIncreasingOrder(_ lhs: String, _ rhs: String) -> Bool {
        let order = name(lhs).localizedStandardCompare(name(rhs))
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }
}

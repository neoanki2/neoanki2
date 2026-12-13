import Foundation

/// Reset-only files for the Transfer UI journeys and their headless tests.
enum MobileImportUITestFixture {
    static let sampleJSON = #"{"itemType":"Basic","rows":[{"Front":"Imported question","Back":"Imported answer"}]}"#
    static let invalidJSON = "invalid JSON"
    /// Row two lacks its required Back; row three names a field Basic lacks.
    static func rowsJSON(fixed: Bool) -> String {
        let rows = fixed
            ? #"[{"Front":"Row one","Back":"One"},{"Front":"Row two","Back":"Two"},{"Front":"Row three","Back":"Three"}]"#
            : #"[{"Front":"Row one","Back":"One"},{"Front":"Row two"},{"Front":"Row three","Back":"Three","Notes":"Not a field"}]"#
        return #"{"itemType":"Basic","rows":"# + rows + "}"
    }
}

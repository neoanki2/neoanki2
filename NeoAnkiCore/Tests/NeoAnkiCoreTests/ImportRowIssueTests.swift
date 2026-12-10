import Foundation
import NeoAnkiTestSupport
import Testing
@testable import NeoAnkiCore

private func makeStore() async throws -> (ItemStore, URL) {
    let root = TestTemporaryDirectory.url
        .appendingPathComponent("import-row-issues-\(UUID().uuidString)", isDirectory: true)
    let media = try MediaStore(rootDirectory: root)
    let store = try ItemStore(databaseURL: root.appendingPathComponent("neoanki2.sqlite"), mediaStore: media)
    try await store.bootstrap()
    return (store, root)
}

@Test func jsonImportReportsEveryProblemRowInOnePassAndImportsNothing() async throws {
    let (store, root) = try await makeStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let json = Data("""
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "Fine", "Back": "Row 1" },
        { "Front": "Missing back" },
        { "Front": "Extra", "Back": "Row 3", "Notes": "not a field" },
        { "Front": 7, "Back": "Row 4" },
        { "Front": "Also fine", "Back": "Row 5" }
      ]
    }
    """.utf8)

    let failure = try await #require(throws: ImportValidationFailure.self) {
        _ = try await store.importItemSummaries(from: json, adapter: JSONImportAdapter(), collectingRowIssues: true)
    }
    #expect(failure.rowCount == 5)
    #expect(failure.affectedRowCount == 3)
    #expect(failure.issues.map(\.row) == [2, 3, 4])
    #expect(failure.issues[0].field == "Back")
    #expect(failure.issues[0].reason == "A value is required.")
    #expect(failure.issues[1].field == "Notes")
    #expect(failure.issues[1].reason.contains("is not a field of Basic"))
    #expect(failure.summary == "3 rows can’t be imported. Nothing was imported; fix the listed rows and try again.")
    #expect(try await store.listItems().isEmpty, "A rejected import must leave the library unchanged")

    let fixed = Data(#"{"itemType":"Basic","rows":[{"Front":"A","Back":"1"},{"Front":"B","Back":"2"}]}"#.utf8)
    let imported = try await store.importItemSummaries(from: fixed, adapter: JSONImportAdapter(), collectingRowIssues: true)
    #expect(imported.count == 2)
}

@Test func csvImportReportsShortRowsAndMissingValuesByRecordNumber() async throws {
    let (store, root) = try await makeStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let csv = Data("Front,Back\nOne,1\nTwo\nThree,\nFour,4\n".utf8)

    let failure = try await #require(throws: ImportValidationFailure.self) {
        _ = try await store.importItemSummaries(from: csv, adapter: CSVImportAdapter(itemTypeName: "Basic"),
                                                collectingRowIssues: true)
    }
    // The header is row 1, so data rows start at row 2.
    #expect(failure.issues.map(\.row) == [3, 4])
    #expect(failure.issues[0].reason == "Every CSV row must have 2 fields; this row has 1.")
    #expect(failure.issues[1].field == "Back")
    #expect(try await store.listItems().isEmpty)
}

@Test func strictImportKeepsItsExistingFirstErrorContract() async throws {
    let (store, root) = try await makeStore()
    defer { try? FileManager.default.removeItem(at: root) }
    await #expect(throws: ImportError.invalidFormat("Every CSV row must have 2 fields.")) {
        _ = try CSVImportAdapter(itemTypeName: "Basic").parse(Data("Front,Back\nOne\n".utf8))
    }
    let json = Data(#"{"itemType":"Basic","rows":[{"Front":"A","Back":"1","Notes":"x"},{"Front":"B"}]}"#.utf8)
    await #expect(throws: ImportError.self) {
        _ = try await store.importItemSummaries(from: json, adapter: JSONImportAdapter())
    }
    #expect(try await store.listItems().isEmpty)
}

@Test func validationFailureCapsTheReportButCountsEveryIssue() {
    let issues = (1...250).map { ImportRowIssue(row: 251 - $0, field: "Back", reason: "A value is required.") }
    let failure = ImportValidationFailure(issues: issues, rowCount: 300)
    #expect(failure.issues.count == ImportValidationFailure.reportedIssueLimit)
    #expect(failure.totalIssueCount == 250)
    #expect(failure.affectedRowCount == 250)
    #expect(failure.issues.first?.row == 1)
    #expect(failure.errorDescription?.hasSuffix("Row 1, Back: A value is required.") == true)
}

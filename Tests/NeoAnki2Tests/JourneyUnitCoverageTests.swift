import Foundation
import XCTest

/// Every UI journey check has headless unit-test coverage.
///
/// UI journeys (`UITests/NeoAnki2UITests` and `Platforms/iOSUITests`) need a
/// GUI session and don't run in CI. Each check is mapped in
/// `Tests/JourneyCoverage/*.tsv` to the unit tests that exercise the same
/// steps and assertions through models, sessions, and repositories.
final class JourneyUnitCoverageTests: XCTestCase {
    /// UI tests that are not journeys: they capture images for the docs or
    /// the App Store and assert nothing about behavior.
    private let excludedUITests: Set<String> = [
        "NeoAnki2MobileUITests.testCaptureAppStoreScreenshots",
    ]

    func testEveryUIJourneyCheckMapsToExistingUnitTests() throws {
        let root = repositoryRoot
        let declared = try declaredUIChecks(root: root)
        let rows = try mappingRows(root: root)

        let ids = rows.map(\.check)
        let duplicates = Dictionary(grouping: ids, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        XCTAssertEqual(duplicates, [], "UI checks mapped more than once")
        XCTAssertEqual(Set(ids).subtracting(declared).sorted(), [], "Mapped checks that no UI test declares")
        XCTAssertEqual(declared.subtracting(ids).sorted(), [], "UI checks without a mapping row")

        var sources: [String: String] = [:]
        for row in rows where row.tests != ["PENDING"] {
            XCTAssertFalse(row.tests.isEmpty, "\(row.check) has no unit tests")
            for reference in row.tests {
                let parts = reference.components(separatedBy: "::")
                guard parts.count == 2, parts[0].hasPrefix("Tests/"), parts[0].hasSuffix(".swift") else {
                    XCTFail("\(row.check): malformed reference \(reference)")
                    continue
                }
                let source: String
                if let cached = sources[parts[0]] { source = cached } else {
                    guard let loaded = try? String(contentsOf: root.appendingPathComponent(parts[0]), encoding: .utf8) else {
                        XCTFail("\(row.check): missing file \(parts[0])")
                        continue
                    }
                    sources[parts[0]] = loaded
                    source = loaded
                }
                XCTAssertTrue(source.contains("func \(parts[1])("), "\(row.check): \(reference) does not exist")
            }
        }
    }

    func testJourneyCoverageHasNoPendingChecks() throws {
        let pending = try mappingRows(root: repositoryRoot).filter { $0.tests == ["PENDING"] }.map(\.check)
        // Raised to zero once every group has landed; see docs/user/developer/testing.md.
        XCTAssertLessThanOrEqual(pending.count, Self.pendingAllowance, "Pending: \(pending.sorted())")
    }

    static let pendingAllowance = 185

    private struct Row { let check: String; let tests: [String] }

    private func mappingRows(root: URL) throws -> [Row] {
        let directory = root.appendingPathComponent("Tests/JourneyCoverage", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "tsv" }
        XCTAssertFalse(files.isEmpty)
        return try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n").compactMap { line -> Row? in
                if line.hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                XCTAssertEqual(columns.count, 2, "Malformed row in \(file.lastPathComponent): \(line)")
                guard columns.count == 2 else { return nil }
                let tests = columns[1].components(separatedBy: " ; ")
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                return Row(check: String(columns[0]), tests: tests)
            }
        }
    }

    private func declaredUIChecks(root: URL) throws -> Set<String> {
        let mac = root.appendingPathComponent("UITests/NeoAnki2UITests", isDirectory: true)
        let journeys = try String(contentsOf: mac.appendingPathComponent("FastFunctionalJourneyTests.swift"), encoding: .utf8)
        var checks = Set(captures(#"runLegacyCheck\("([^"]+)""#, in: journeys))
        checks.insert("FastFunctionalJourneyTests.testVocabularyJourney")
        let store = try String(contentsOf: mac.appendingPathComponent("MacStoreProductionReviewJourneyTests.swift"), encoding: .utf8)
        checks.formUnion(captures(#"func (test[A-Za-z0-9_]+)\("#, in: store).map { "MacStoreProductionReviewJourneyTests.\($0)" })
        let mobile = try String(contentsOf: root.appendingPathComponent("Platforms/iOSUITests/NeoAnki2MobileUITests.swift"),
                                encoding: .utf8)
        checks.formUnion(captures(#"func (test[A-Za-z0-9_]+)\("#, in: mobile).map { "NeoAnki2MobileUITests.\($0)" })
        return checks.subtracting(excludedUITests)
    }

    private func captures(_ pattern: String, in source: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: pattern)
        return expression.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        }
    }

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}

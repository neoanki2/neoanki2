import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Observation

/// One chosen import file, staged in a private copy while it is reviewed.
struct MobileImportPreview: Identifiable {
    var id = UUID()
    let url: URL
    let sourceName: String
    let bytes: Int64
    let payload: ImportPayload?
    /// Row-level problems from the preview parse or a failed import attempt.
    var issues: ImportValidationFailure?
    /// Rows a completed import left out because they already exist.
    var skipped: ImportReport?

    var isCSV: Bool { url.pathExtension.lowercased() == "csv" }

    /// The review lists the first five rows, each value in field-name order.
    static func previewRows(of payload: ImportPayload) -> [[String]] {
        payload.rows.prefix(5).map { row in row.fieldValues.keys.sorted().map { row.fieldValues[$0] ?? "" } }
    }
    /// A file with known problems must be fixed and chosen again first.
    var canImport: Bool { issues == nil && skipped == nil }
}

/// The Transfer screen's import workflow: stage a chosen file, preview its
/// rows, import it, and keep the review open for problems or skipped rows.
@MainActor
@Observable
final class MobileImportReview {
    static let allowedExtensions = ["json", "csv", PortableDeck.fileExtension]

    var pending: MobileImportPreview?
    var deckID: UUID?
    var itemTypeID: UUID?
    var itemTypes: [ItemType] = []
    var skipsExistingItems = false
    private(set) var isWorking = false
    var progressMessage: String?
    var errorMessage: String?
    private var stagedDirectory: URL?
    private let model: LibraryFeatureModel

    init(model: LibraryFeatureModel) { self.model = model }

    func prepare(_ result: Result<URL, Error>) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let source = try result.get()
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            let fileExtension = source.pathExtension.lowercased()
            guard Self.allowedExtensions.contains(fileExtension),
                  try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw PortableDeckError.invalidPackage("Choose a .neodeck, .json, or .csv file.")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staged = folder.appendingPathComponent(source.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: source, to: staged)
                let payload: ImportPayload?
                switch staged.pathExtension.lowercased() {
                case "json": payload = try JSONImportAdapter().parseCollectingRowIssues(Data(contentsOf: staged))
                case "csv": payload = try CSVImportAdapter(itemTypeName: "Imported").parseCollectingRowIssues(Data(contentsOf: staged))
                default: payload = nil
                }
                let size = Int64((try staged.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                stagedDirectory = folder
                let issues = payload.flatMap { payload in
                    payload.rowIssues.isEmpty ? nil
                        : ImportValidationFailure(issues: payload.rowIssues, rowCount: payload.rows.count + payload.rowIssues.count)
                }
                // Replacing the reviewed file keeps the same sheet on screen.
                pending = MobileImportPreview(id: pending?.id ?? UUID(), url: staged,
                                              sourceName: source.lastPathComponent, bytes: size,
                                              payload: payload, issues: issues)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } catch { errorMessage = UserFacingErrorMessages.importMessage(from: error) }
    }

    /// Replaces the reviewed file with another, such as a corrected copy.
    func replace(with url: URL) async {
        cleanup()
        await prepare(.success(url))
    }

    func importPending() async {
        guard let preview = pending else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let url = preview.url
            let report: ImportReport
            switch url.pathExtension.lowercased() {
            case "json":
                report = try await model.importItems(Data(contentsOf: url), format: .json, itemTypeID: nil,
                                                     deckID: deckID, skipsExistingItems: skipsExistingItems)
            case "csv":
                guard let type = itemTypes.first(where: { $0.id == itemTypeID }) else {
                    throw UserFacingError(title: "Choose an Item Type", message: "Choose an item type for this CSV file.")
                }
                report = try await model.importItems(Data(contentsOf: url), format: .csv(itemTypeName: type.name),
                                                     itemTypeID: type.id, deckID: deckID,
                                                     skipsExistingItems: skipsExistingItems)
            case PortableDeck.fileExtension:
                report = ImportReport(importedCount: try await model.importPortableDeck(from: url, conflict: .useMatchingSchema).itemCount)
            default: throw PortableDeckError.invalidPackage("Choose a .neodeck, .json, or .csv file.")
            }
            if !report.skippedRows.isEmpty {
                // Keep the review open so the skipped rows can be checked.
                pending?.skipped = report
                return
            }
            progressMessage = report.summary
            cancel()
        } catch let failure as ImportValidationFailure {
            // Keep the review open so every row-level problem stays visible.
            pending?.issues = failure
        } catch { cancel(); errorMessage = UserFacingErrorMessages.importMessage(from: error) }
    }

    /// Closes a review whose skipped rows were shown.
    func finish() {
        if let skipped = pending?.skipped { progressMessage = skipped.summary }
        cancel()
    }

    func cancel() {
        cleanup()
        pending = nil
    }

    func cleanup() {
        if let stagedDirectory { try? FileManager.default.removeItem(at: stagedDirectory) }
        stagedDirectory = nil
    }

    func loadItemTypes() async {
        let requested = deckID
        do {
            let choices = try await model.authoringChoices(for: requested)
            guard requested == deckID else { return }
            itemTypes = choices.itemTypes
            if !itemTypes.contains(where: { $0.id == itemTypeID }) { itemTypeID = choices.automaticItemTypeID }
        } catch { errorMessage = UserFacingErrorMessages.message(from: error) }
    }
}

extension MobileImportReview {
    /// Reset-only files for the Transfer UI journeys and their headless tests.
    enum Fixture {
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
}

extension LibraryFeatureModel {
    /// Text for an error alert, from the shared user-facing error table.
    static func message(for error: Error) -> String {
        UserFacingErrorMessages.message(from: error)
    }
}

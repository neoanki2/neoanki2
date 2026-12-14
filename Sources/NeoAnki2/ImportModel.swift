import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

/// The Mac import sheet: the shared review over the selected file itself,
/// with a media-folder step for files that name media by relative path.
/// Imported rows are applied to the browser by identity.
@MainActor
@Observable
final class ImportModel {
    let review: ImportReviewModel
    @ObservationIgnored private let scope: ImportScope

    /// The browser scope of the import in progress.
    @MainActor private final class ImportScope { var value: StudyScope = .allDecks }

    init(
        itemsModel: ItemBrowserFeatureModel,
        library: any LibraryImporting,
        scopedAccess: any SecurityScopedResourceAccessing = SystemSecurityScopedResourceAccess(),
        fileInspector: any ImportFileInspecting = SystemImportFileInspector()
    ) {
        let scope = ImportScope()
        self.scope = scope
        review = ImportReviewModel(
            configuration: ImportReviewConfiguration(asksForMediaDirectory: true),
            scopedAccess: scopedAccess,
            fileInspector: fileInspector,
            authoringChoices: { [weak itemsModel] deckID in
                guard let itemsModel else { throw CancellationError() }
                return try await itemsModel.authoringChoices(for: deckID)
            },
            importItems: { [weak itemsModel] request in
                guard let itemsModel else { throw CancellationError() }
                return try await Self.importItems(request, on: library, into: itemsModel, scope: scope.value)
            }
        )
    }

    private static func importItems(_ request: ImportItemsRequest, on library: any LibraryImporting,
                                    into itemsModel: ItemBrowserFeatureModel, scope: StudyScope) async throws
        -> (report: ImportReport, warning: String?) {
        let operation = NativeLibraryCommands.importOperationName(request.fileFormat.rawValue,
                                                                  skipsExistingItems: request.skipsExistingItems)
        let outcome = try await NativeLibraryCommands.perform(on: library,
            context: NativeCommandContext(operation: operation, input: request.data)) {
                try await NativeLibraryCommands.importItemOutcome(on: library, data: request.data,
                    format: request.format, itemTypeID: request.itemTypeID, deckID: request.deckID,
                    context: request.importContext, asOf: .now)
            }
        guard let result = outcome.value else {
            // A recovered receipt has no rows to apply; reload the browser.
            await itemsModel.load(scope: scope)
            return (ImportReport(importedCount: outcome.affectedCount ?? 0), outcome.warnings.first)
        }
        await itemsModel.applyImportedItems(result.imported, scope: scope)
        return (ImportReport(importedCount: result.imported.count, skippedRows: result.skippedRows), nil)
    }

    var selectedURL: URL? { review.pending?.url }
    var format: ImportFileFormat? {
        if case let .items(format)? = review.pending?.format { return format }
        return nil
    }
    var selectedFileName: String { review.pending?.sourceName ?? "" }
    var mediaDirectoryURL: URL? { review.mediaDirectoryURL }
    var selectedMediaDirectoryName: String { review.mediaDirectoryURL?.lastPathComponent ?? "" }
    var requiresMediaDirectory: Bool { review.requiresMediaDirectory }
    var isImporting: Bool { review.isWorking }
    /// The sheet's error banner; row problems also list every row.
    var errorMessage: String? { review.errorMessage ?? review.rowFailure?.summary }
    var rowFailure: ImportValidationFailure? { review.rowFailure }
    var importedCount: Int? { review.report?.importedCount }
    /// Rows the last successful import left out as already present. The
    /// sheet stays open to show them; otherwise it closes on success.
    var skippedReport: ImportReport? { review.skippedReport }
    /// The count to report when the import sheet closes; nil while it must
    /// stay open for a failure or skipped rows.
    var finishedImportCount: Int? { review.finishedReport?.importedCount }
    var needsItemTypeSelection: Bool { review.needsItemTypeSelection }
    var canImport: Bool { review.canImport }
    var availableItemTypes: [ItemType] { review.itemTypes }
    var skipsExistingItems: Bool {
        get { review.skipsExistingItems }
        set { review.skipsExistingItems = newValue }
    }
    var destinationDeckID: UUID? {
        get { review.deckID }
        set { review.deckID = newValue }
    }
    var selectedItemTypeID: ItemType.ID? {
        get { review.itemTypeID }
        set { review.itemTypeID = newValue }
    }

    func configureTypes() async { await review.loadItemTypes() }

    @discardableResult
    func selectFile(_ url: URL) async -> Bool { await review.select(url) }

    @discardableResult
    func selectMediaDirectory(_ url: URL) -> Bool { review.selectMediaDirectory(url) }

    func cancel() { review.cancel() }

    @discardableResult
    func importSelected(scope: StudyScope) async -> Bool {
        self.scope.value = scope
        return await review.importPending()
    }
}

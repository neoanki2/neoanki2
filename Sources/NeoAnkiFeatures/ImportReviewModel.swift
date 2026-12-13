import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// What a chosen import file contains.
public enum ImportSelectionFormat: Equatable, Sendable {
    case items(ImportFileFormat)
    case portableDeck

    /// The format label both review sheets show.
    public var title: String {
        switch self {
        case let .items(format): format.rawValue
        case .portableDeck: PortableDeck.fileExtension.uppercased()
        }
    }
}

/// One chosen import file under review.
public struct ImportReviewSelection: Identifiable, Sendable {
    public var id: UUID
    /// The file the import reads: the original, or a private staged copy.
    public let url: URL
    public let sourceName: String
    public let format: ImportSelectionFormat
    public let bytes: Int64
    /// Rows parsed for the preview, when the review previews them.
    public let payload: ImportPayload?
    /// The file names media by relative path; its folder must be chosen.
    public let requiresMediaDirectory: Bool

    public var isCSV: Bool { format == .items(.csv) }

    /// The review lists the first five rows, each value in field-name order.
    public static func previewRows(of payload: ImportPayload) -> [[String]] {
        payload.rows.prefix(5).map { row in row.fieldValues.keys.sorted().map { row.fieldValues[$0] ?? "" } }
    }
}

/// Everything an item import needs, resolved from the review.
public struct ImportItemsRequest: Sendable {
    public let data: Data
    public let fileFormat: ImportFileFormat
    public let format: NativeImportFormat
    public let itemTypeID: UUID?
    public let deckID: UUID?
    public let baseDirectory: URL?
    public let skipsExistingItems: Bool

    public var importContext: ImportContext {
        ImportContext(baseDirectory: baseDirectory, skipsExistingItems: skipsExistingItems)
    }
}

/// The platform differences of the import review. Everything else, including
/// size limits, item-type choices, and keeping the review open for problems
/// or skipped rows, is shared.
public struct ImportReviewConfiguration: Sendable {
    /// Also accept `.neodeck` packages.
    public var acceptsPortableDecks: Bool
    /// Ask for the folder of files that name media by relative path.
    public var asksForMediaDirectory: Bool
    /// Review a private copy, because the selected file is only readable
    /// while the picker's grant lasts. A copy cannot change, so a file with
    /// row problems must be chosen again after it is fixed.
    public var stagesPrivateCopy: Bool
    /// Parse rows on selection for the preview and its structural problems.
    public var previewsRows: Bool
    /// End the review itself after an import without skipped rows, reporting
    /// the result in `progressMessage`.
    public var closesWhenFinished: Bool
    /// End the review on a failure other than row problems; the error is
    /// shown outside the review.
    public var closesOnUnexpectedFailure: Bool

    public init(acceptsPortableDecks: Bool = false, asksForMediaDirectory: Bool = false,
                stagesPrivateCopy: Bool = false, previewsRows: Bool = false,
                closesWhenFinished: Bool = false, closesOnUnexpectedFailure: Bool = false) {
        self.acceptsPortableDecks = acceptsPortableDecks
        self.asksForMediaDirectory = asksForMediaDirectory
        self.stagesPrivateCopy = stagesPrivateCopy
        self.previewsRows = previewsRows
        self.closesWhenFinished = closesWhenFinished
        self.closesOnUnexpectedFailure = closesOnUnexpectedFailure
    }

    var unsupportedFileMessage: String {
        acceptsPortableDecks ? "Choose a .neodeck, .json, or .csv file." : "Choose a JSON or CSV file."
    }
}

/// The shared JSON/CSV (and optionally `.neodeck`) import review: choose a
/// file within the import size limit, choose a destination deck and, for CSV,
/// an item type from that deck's authoring choices, import, and keep the
/// review open to show row problems or rows skipped as already present.
@MainActor @Observable
public final class ImportReviewModel {
    public typealias ItemImporter = @MainActor (ImportItemsRequest) async throws -> (report: ImportReport, warning: String?)

    /// The file under review. Clearing it ends the review.
    public var pending: ImportReviewSelection?
    public private(set) var mediaDirectoryURL: URL?
    public var deckID: UUID?
    public var itemTypeID: UUID?
    /// The destination's authoring choices, offered for CSV files.
    public var itemTypes: [ItemType] = []
    /// Leave out rows whose content already exists. Off by default so an
    /// import keeps adding every row unless asked otherwise.
    public var skipsExistingItems = false
    public private(set) var isWorking = false
    /// A selection or import failure other than row problems.
    public var errorMessage: String?
    /// The result of a finished review, for a review that closes itself.
    public var progressMessage: String?
    /// Every row-level problem found by the preview or the last attempt;
    /// nothing was imported.
    public private(set) var rowFailure: ImportValidationFailure?
    /// The last successful import.
    public private(set) var report: ImportReport?

    public let configuration: ImportReviewConfiguration
    @ObservationIgnored private let scopedAccess: any SecurityScopedResourceAccessing
    @ObservationIgnored private let fileInspector: any ImportFileInspecting
    @ObservationIgnored private let authoringChoices: @MainActor (UUID?) async throws -> AuthoringItemTypes
    @ObservationIgnored private let importItems: ItemImporter
    @ObservationIgnored private let importPortableDeck: (@MainActor (URL) async throws -> ImportReport)?
    @ObservationIgnored private var stagedDirectory: URL?
    @ObservationIgnored private var typesGeneration = 0

    public init(
        configuration: ImportReviewConfiguration,
        scopedAccess: any SecurityScopedResourceAccessing = SystemSecurityScopedResourceAccess(),
        fileInspector: any ImportFileInspecting = SystemImportFileInspector(),
        authoringChoices: @escaping @MainActor (UUID?) async throws -> AuthoringItemTypes,
        importItems: @escaping ItemImporter,
        importPortableDeck: (@MainActor (URL) async throws -> ImportReport)? = nil
    ) {
        self.configuration = configuration
        self.scopedAccess = scopedAccess
        self.fileInspector = fileInspector
        self.authoringChoices = authoringChoices
        self.importItems = importItems
        self.importPortableDeck = importPortableDeck
    }

    /// Rows the last import left out as already present.
    public var skippedReport: ImportReport? {
        guard let report, !report.skippedRows.isEmpty else { return nil }
        return report
    }

    /// The finished import, or nil while the review must stay open: after a
    /// failure, so the problem can be fixed and retried, or after skipped
    /// rows, so they can be reviewed first.
    public var finishedReport: ImportReport? {
        guard !isWorking, rowFailure == nil, skippedReport == nil else { return nil }
        return report
    }

    public var needsItemTypeSelection: Bool { pending?.isCSV == true }
    public var requiresMediaDirectory: Bool { pending?.requiresMediaDirectory == true }

    public var canImport: Bool {
        guard pending != nil, !isWorking, skippedReport == nil,
              !requiresMediaDirectory || mediaDirectoryURL != nil,
              !needsItemTypeSelection || itemTypeID != nil else { return false }
        return rowFailure == nil || !configuration.stagesPrivateCopy
    }

    // MARK: - Choosing files

    /// Reviews `source`, replacing any previous file in place. A failed
    /// selection ends the review with `errorMessage`.
    @discardableResult
    public func select(_ source: URL) async -> Bool {
        let reviewID = pending?.id ?? UUID()
        cleanup()
        errorMessage = nil
        rowFailure = nil
        report = nil
        guard let format = selectionFormat(of: source) else {
            return failSelection(configuration.unsupportedFileMessage)
        }
        isWorking = true
        defer { isWorking = false }
        let didStart = scopedAccess.startAccessing(source)
        defer { if didStart { scopedAccess.stopAccessing(source) } }
        do {
            var relativeMedia = false
            switch format {
            case let .items(fileFormat):
                relativeMedia = try await fileInspector.inspectSelection(at: source, format: fileFormat)
                    .containsRelativeMediaPaths
            case .portableDeck:
                guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    return failSelection(configuration.unsupportedFileMessage)
                }
            }
            let readable = configuration.stagesPrivateCopy ? try stage(source) : source
            let payload: ImportPayload?
            do {
                payload = try await previewPayload(of: readable, format: format)
            } catch {
                cleanup()
                throw error
            }
            let bytes = Int64((try? readable.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            pending = ImportReviewSelection(id: reviewID, url: readable, sourceName: source.lastPathComponent,
                format: format, bytes: bytes, payload: payload,
                requiresMediaDirectory: configuration.asksForMediaDirectory && relativeMedia)
            mediaDirectoryURL = nil
            rowFailure = payload.flatMap { payload in
                payload.rowIssues.isEmpty ? nil
                    : ImportValidationFailure(issues: payload.rowIssues, rowCount: payload.rows.count + payload.rowIssues.count)
            }
            if format == .items(.csv) { await loadItemTypes() }
            return true
        } catch {
            return failSelection(UserFacingErrorMessages.importMessage(from: error))
        }
    }

    /// Picker results arrive as a `Result`; a failure is reported like an
    /// unreadable file.
    public func select(_ result: Result<URL, any Error>) async {
        switch result {
        case let .success(url): await select(url)
        case let .failure(error): _ = failSelection(UserFacingErrorMessages.importMessage(from: error))
        }
    }

    @discardableResult
    public func selectMediaDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            errorMessage = "Choose the folder containing this import’s media files."
            return false
        }
        mediaDirectoryURL = url
        errorMessage = nil
        return true
    }

    /// Loads the destination deck's item types and keeps a still-offered choice.
    public func loadItemTypes() async {
        typesGeneration += 1
        let generation = typesGeneration
        let requested = deckID
        do {
            let choices = try await authoringChoices(requested)
            guard generation == typesGeneration, requested == deckID else { return }
            itemTypes = choices.itemTypes
            if !itemTypes.contains(where: { $0.id == itemTypeID }) { itemTypeID = choices.automaticItemTypeID }
        } catch {
            guard generation == typesGeneration else { return }
            errorMessage = UserFacingErrorMessages.message(from: error)
        }
    }

    // MARK: - Importing

    /// Imports the reviewed file in one transaction. Returns true when it
    /// committed, including when rows were skipped.
    @discardableResult
    public func importPending() async -> Bool {
        guard let selection = pending else {
            errorMessage = configuration.unsupportedFileMessage
            return false
        }
        isWorking = true
        errorMessage = nil
        rowFailure = nil
        report = nil
        defer { isWorking = false }

        let hasFileScope = scopedAccess.startAccessing(selection.url)
        let mediaDirectory = mediaDirectoryURL
        let hasDirectoryScope = mediaDirectory.map(scopedAccess.startAccessing) ?? false
        defer {
            if hasDirectoryScope, let mediaDirectory { scopedAccess.stopAccessing(mediaDirectory) }
            if hasFileScope { scopedAccess.stopAccessing(selection.url) }
        }

        do {
            switch selection.format {
            case .portableDeck:
                guard let importPortableDeck else {
                    errorMessage = configuration.unsupportedFileMessage
                    return false
                }
                report = try await importPortableDeck(selection.url)
            case let .items(fileFormat):
                let data = try await fileInspector.readPayload(at: selection.url)
                let nativeFormat: NativeImportFormat
                let typeID: UUID?
                switch fileFormat {
                case .json: nativeFormat = .json; typeID = nil
                case .csv:
                    guard let type = itemTypes.first(where: { $0.id == itemTypeID }) else {
                        errorMessage = "Choose an item type for this CSV file."
                        return false
                    }
                    nativeFormat = .csv(itemTypeName: type.name); typeID = type.id
                }
                let baseDirectory = configuration.asksForMediaDirectory
                    ? mediaDirectory ?? selection.url.deletingLastPathComponent() : nil
                let result = try await importItems(ImportItemsRequest(data: data, fileFormat: fileFormat,
                    format: nativeFormat, itemTypeID: typeID, deckID: deckID, baseDirectory: baseDirectory,
                    skipsExistingItems: skipsExistingItems))
                report = result.report
                if let warning = result.warning { errorMessage = warning }
            }
            if configuration.closesWhenFinished, skippedReport == nil { finish() }
            return true
        } catch {
            rowFailure = error as? ImportValidationFailure
            if rowFailure == nil {
                if configuration.closesOnUnexpectedFailure { close() }
                errorMessage = UserFacingErrorMessages.importMessage(from: error)
            }
            return false
        }
    }

    /// Ends a review whose result, including skipped rows, was shown.
    public func finish() {
        if let report { progressMessage = report.summary }
        close()
    }

    /// Ends the review without importing. Unavailable while importing.
    public func cancel() {
        guard !isWorking else { return }
        close()
    }

    /// Removes a staged copy; the review sheet calls this when dismissed.
    public func cleanup() {
        if let stagedDirectory { try? FileManager.default.removeItem(at: stagedDirectory) }
        stagedDirectory = nil
    }

    private func close() {
        cleanup()
        pending = nil
        mediaDirectoryURL = nil
        errorMessage = nil
        rowFailure = nil
        report = nil
    }

    private func failSelection(_ message: String) -> Bool {
        close()
        errorMessage = message
        return false
    }

    private func selectionFormat(of url: URL) -> ImportSelectionFormat? {
        if let format = ImportFileFormat(url: url) { return .items(format) }
        if configuration.acceptsPortableDecks, url.pathExtension.lowercased() == PortableDeck.fileExtension {
            return .portableDeck
        }
        return nil
    }

    private func stage(_ source: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appendingPathComponent(source.lastPathComponent)
        do { try FileManager.default.copyItem(at: source, to: staged) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }
        stagedDirectory = folder
        return staged
    }

    private func previewPayload(of url: URL, format: ImportSelectionFormat) async throws -> ImportPayload? {
        guard configuration.previewsRows, case let .items(fileFormat) = format else { return nil }
        let data = try await fileInspector.readPayload(at: url)
        return try await Task.detached(priority: .userInitiated) {
            switch fileFormat {
            case .json: try JSONImportAdapter().parseCollectingRowIssues(data)
            case .csv: try CSVImportAdapter(itemTypeName: "Imported").parseCollectingRowIssues(data)
            }
        }.value
    }
}

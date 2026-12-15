import Foundation
import NeoAnkiApplication
import NeoAnkiVocabularyKit
import Observation

/// An import outcome for the shell to present.
public struct VocabularyPackLibraryNotice: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let title: String
    public let message: String
    public let isFailure: Bool

    public init(title: String, message: String, isFailure: Bool) {
        self.title = title
        self.message = message
        self.isFailure = isFailure
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.title == rhs.title && lhs.message == rhs.message && lhs.isFailure == rhs.isFailure
    }
}

/// The installed offline vocabulary packs, their iCloud catalog, and the public
/// ready-made pack catalog, shared by
/// the Mac Vocabulary Packs sheet and the iOS Vocabulary Packs screen. Shells
/// supply only the platform download activity and the file they picked.
@MainActor
@Observable
public final class VocabularyPackLibraryModel {
    /// Returns why `url` cannot be imported, or nil when it may be.
    public typealias ImportValidation = @Sendable (URL) -> String?

    /// Accepts only a local `.neovocab` package.
    nonisolated public static let requiresNeoVocabPackage: ImportValidation = { url in
        url.isFileURL && url.pathExtension.lowercased() == "neovocab"
            ? nil
            : "Choose a local directory whose name ends in .neovocab."
    }

    nonisolated public static let importFailureTitle = "Could Not Import Vocabulary Pack"

    public var installedPacks: [InstalledVocabularyPack] { sync.localPacks }
    public private(set) var isLoading = false
    public private(set) var isImporting = false
    public var notice: VocabularyPackLibraryNotice?

    public let rootURL: URL
    public let sync: VocabularyPackSyncModel
    /// Ready-made packs from the public catalog; nil `catalogClient` leaves it unavailable.
    public let catalog: VocabularyPackCatalogModel
    private let validateImport: ImportValidation

    public init(
        rootURL: URL,
        cloudTransport: (any VocabularyPackCloudTransport)? = nil,
        catalogClient: VocabularyPackCatalogClient? = VocabularyPackCatalogClient(),
        makeDownloadActivity: VocabularyPackSyncModel.DownloadActivityFactory? = nil,
        validateImport: @escaping ImportValidation = VocabularyPackLibraryModel.requiresNeoVocabPackage
    ) {
        self.rootURL = rootURL
        self.validateImport = validateImport
        sync = VocabularyPackSyncModel(rootURL: rootURL, transport: cloudTransport, makeDownloadActivity: makeDownloadActivity)
        catalog = VocabularyPackCatalogModel(rootURL: rootURL, sync: sync, client: catalogClient,
                                             makeDownloadActivity: makeDownloadActivity)
    }

    public func load() async {
        guard !isLoading, !isImporting else { return }
        isLoading = true
        defer { isLoading = false }
        await sync.reloadLocal()
    }

    /// Copies, validates, and installs a picked pack, reporting the outcome
    /// through `notice`. Returns whether the pack was installed.
    @discardableResult
    public func importPack(from sourceURL: URL) async -> Bool {
        guard !isImporting else { return false }
        isImporting = true
        notice = nil
        defer { isImporting = false }

        if let problem = validateImport(sourceURL) {
            notice = .init(title: Self.importFailureTitle, message: problem, isFailure: true)
            return false
        }

        let hasSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope { sourceURL.stopAccessingSecurityScopedResource() }
        }

        do {
            let imported = try await sync.installLocal(from: sourceURL)
            notice = .init(
                title: "Vocabulary Pack Imported",
                message: "\(imported.title) is available for offline vocabulary lookup.",
                isFailure: false
            )
            return true
        } catch {
            notice = .init(title: Self.importFailureTitle, message: UserFacingErrorMessages.importMessage(from: error), isFailure: true)
            return false
        }
    }
}

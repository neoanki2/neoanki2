import Foundation

/// Where one platform keeps its library, dictionaries, and device-local sync
/// state inside the library folder.
///
/// Every name is persisted on existing devices. Renaming one strands that
/// data; a renamed sync folder silently restarts with a first merge. The Mac
/// and iOS names differ for historical reasons and must stay different.
/// `LibraryStorageLayoutTests` pins every path of both presets.
public struct LibraryStorageLayout: Sendable, Equatable {
    public enum Platform: Sendable, Equatable {
        case iOS
        case mac
    }

    /// The library folder's name inside Application Support on both platforms.
    public static let standardFolderName = "neoanki2"
    public static let standardDatabaseFileName = "neoanki2.sqlite"

    public let platform: Platform
    public let libraryDirectory: URL
    public let databaseURL: URL

    public init(_ platform: Platform, libraryDirectory: URL, databaseFileName: String = standardDatabaseFileName) {
        self.platform = platform
        self.libraryDirectory = libraryDirectory
        databaseURL = libraryDirectory.appendingPathComponent(databaseFileName)
    }

    public static func iOS(libraryDirectory: URL) -> LibraryStorageLayout {
        LibraryStorageLayout(.iOS, libraryDirectory: libraryDirectory)
    }

    public static func mac(libraryDirectory: URL, databaseFileName: String = standardDatabaseFileName) -> LibraryStorageLayout {
        LibraryStorageLayout(.mac, libraryDirectory: libraryDirectory, databaseFileName: databaseFileName)
    }

    /// The Mac layout around an existing database, such as an isolated test library.
    public static func mac(databaseURL: URL) -> LibraryStorageLayout {
        mac(libraryDirectory: databaseURL.deletingLastPathComponent(), databaseFileName: databaseURL.lastPathComponent)
    }

    /// `Application Support/neoanki2` (inside the app's container when sandboxed).
    /// Does not create the folder.
    public static func standardLibraryDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(standardFolderName, isDirectory: true)
    }

    public var vocabularyPacksDirectory: URL { directory("Vocabulary Packs") }

    /// Library-zone engine state, device identity, and queues.
    public var syncMetadataDirectory: URL { directory(names.syncMetadata) }
    public var learningTimeSyncDirectory: URL { directory(names.learningTime) }
    public var statisticsSyncDirectory: URL { directory(names.statistics) }
    public var knownWordsSyncDirectory: URL { directory(names.knownWords) }
    /// The verified SQLite backup taken before the first merge with iCloud.
    public var preCloudMergeBackupURL: URL { libraryDirectory.appendingPathComponent(names.preCloudMergeBackup) }

    /// Top-level entries holding device-local sync state. Restoring a backup
    /// retires them so the next iCloud enable performs a fresh first merge.
    public var syncStateNames: [String] { names.syncState }

    public var restorePlan: LibraryRestorePlan {
        .beside(libraryDirectory: libraryDirectory, syncStateNames: syncStateNames)
    }

    public static func syncStateNames(for platform: Platform) -> [String] { Names(platform).syncState }

    private var names: Names { Names(platform) }

    private func directory(_ relativePath: String) -> URL {
        libraryDirectory.appendingPathComponent(relativePath, isDirectory: true)
    }

    private struct Names {
        let syncMetadata: String
        let learningTime: String
        let statistics: String
        let knownWords: String
        let preCloudMergeBackup = "pre-cloud-merge.sqlite"
        let syncState: [String]

        init(_ platform: Platform) {
            switch platform {
            case .iOS:
                // One folder holds every zone's state.
                syncMetadata = "sync"
                learningTime = "sync/Learning Time"
                statistics = "sync/Statistics"
                knownWords = "sync/Known Words"
                syncState = [syncMetadata, preCloudMergeBackup]
            case .mac:
                syncMetadata = "Cloud Sync"
                learningTime = "Learning Time Sync"
                statistics = "Statistics Sync"
                knownWords = "Known Words Sync"
                syncState = [syncMetadata, learningTime, statistics, knownWords, preCloudMergeBackup]
            }
        }
    }
}

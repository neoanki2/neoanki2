import Foundation
import NeoAnkiApplication

public extension OfflineFirstSyncService {
    /// The production service for one platform: the library zone plus the
    /// learning-time, statistics, and Known Words zones, each keeping its
    /// device-local state in the folder `layout` names.
    ///
    /// Throws when CloudKit is unavailable to this process (for example, a
    /// missing container entitlement). Nothing is written until the service starts.
    static func make(
        repository: SQLiteLibraryRepository,
        layout: LibraryStorageLayout,
        inactiveRecoveryPollInterval: Duration? = nil
    ) async throws -> OfflineFirstSyncService {
        let metadata = SyncMetadataStore(directory: layout.syncMetadataDirectory)
        let transport = try await CKSyncEngineTransport.make(metadataStore: metadata)
        let backupURL = layout.preCloudMergeBackupURL
        return OfflineFirstSyncService(
            repository: repository,
            adapter: SQLiteLibrarySyncAdapter(repository: repository),
            transport: transport,
            metadataStore: metadata,
            learningTime: try await LearningTimeSyncService.make(
                repository: repository, directory: layout.learningTimeSyncDirectory),
            statistics: try await StatisticsSyncService.make(
                repository: repository, directory: layout.statisticsSyncDirectory),
            knownWords: try await VocabularyJudgmentSyncService.make(
                repository: repository, directory: layout.knownWordsSyncDirectory),
            inactiveRecoveryPollInterval: inactiveRecoveryPollInterval,
            backupURL: { backupURL }
        )
    }
}

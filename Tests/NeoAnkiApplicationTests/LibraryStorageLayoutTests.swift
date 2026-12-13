import Foundation
import NeoAnkiApplication
import Testing

// Every expected string below is a folder or file on existing devices. A
// failing assertion here means a change would strand users' data; never
// update a golden to match new code.

private let root = URL(fileURLWithPath: "/Library/neoanki2", isDirectory: true)

private func relative(_ url: URL) -> String {
    String(url.path.dropFirst(root.path.count + 1))
}

@Test func iOSLayoutKeepsEveryPersistedPath() {
    let layout = LibraryStorageLayout.iOS(libraryDirectory: root)
    #expect(relative(layout.databaseURL) == "neoanki2.sqlite")
    #expect(relative(layout.vocabularyPacksDirectory) == "Vocabulary Packs")
    #expect(relative(layout.syncMetadataDirectory) == "sync")
    #expect(relative(layout.learningTimeSyncDirectory) == "sync/Learning Time")
    #expect(relative(layout.statisticsSyncDirectory) == "sync/Statistics")
    #expect(relative(layout.knownWordsSyncDirectory) == "sync/Known Words")
    #expect(relative(layout.preCloudMergeBackupURL) == "pre-cloud-merge.sqlite")
    #expect(layout.syncStateNames == ["sync", "pre-cloud-merge.sqlite"])
    #expect(relative(layout.restorePlan.safetyDirectory) == "Restore Safety Copies")
    #expect(layout.restorePlan.syncStateDirectories.map(relative) == ["sync", "pre-cloud-merge.sqlite"])
}

@Test func macLayoutKeepsEveryPersistedPath() {
    let layout = LibraryStorageLayout.mac(libraryDirectory: root)
    #expect(relative(layout.databaseURL) == "neoanki2.sqlite")
    #expect(relative(layout.vocabularyPacksDirectory) == "Vocabulary Packs")
    #expect(relative(layout.syncMetadataDirectory) == "Cloud Sync")
    #expect(relative(layout.learningTimeSyncDirectory) == "Learning Time Sync")
    #expect(relative(layout.statisticsSyncDirectory) == "Statistics Sync")
    #expect(relative(layout.knownWordsSyncDirectory) == "Known Words Sync")
    #expect(relative(layout.preCloudMergeBackupURL) == "pre-cloud-merge.sqlite")
    let names = ["Cloud Sync", "Learning Time Sync", "Statistics Sync", "Known Words Sync", "pre-cloud-merge.sqlite"]
    #expect(layout.syncStateNames == names)
    #expect(LibraryStorageLayout.syncStateNames(for: .mac) == names)
    #expect(relative(layout.restorePlan.safetyDirectory) == "Restore Safety Copies")
    #expect(layout.restorePlan.syncStateDirectories.map(relative) == names)
}

@Test(arguments: [LibraryStorageLayout.Platform.iOS, .mac])
func restoreRetiresEverySyncLocation(platform: LibraryStorageLayout.Platform) {
    // Restore must not leave any zone's state behind to resume against
    // replaced library contents.
    let layout = LibraryStorageLayout(platform, libraryDirectory: root)
    let retired = layout.restorePlan.syncStateDirectories.map(\.path)
    for location in [layout.syncMetadataDirectory, layout.learningTimeSyncDirectory, layout.statisticsSyncDirectory,
                     layout.knownWordsSyncDirectory, layout.preCloudMergeBackupURL] {
        #expect(retired.contains { location.path == $0 || location.path.hasPrefix($0 + "/") }, "\(location.path)")
    }
    // The library itself and its dictionaries survive a restore.
    for kept in [layout.databaseURL, layout.vocabularyPacksDirectory] {
        #expect(!retired.contains { kept.path == $0 || kept.path.hasPrefix($0 + "/") })
    }
}

@Test func layoutResolvesTheSameURLsThePlatformsBuiltBefore() {
    // The URLs the shells assembled by hand before the shared layout.
    let iOS = LibraryStorageLayout.iOS(libraryDirectory: root)
    let sync = root.appendingPathComponent("sync", isDirectory: true)
    #expect(iOS.syncMetadataDirectory == sync)
    #expect(iOS.learningTimeSyncDirectory == sync.appendingPathComponent("Learning Time", isDirectory: true))
    #expect(iOS.statisticsSyncDirectory == sync.appendingPathComponent("Statistics", isDirectory: true))
    #expect(iOS.knownWordsSyncDirectory == sync.appendingPathComponent("Known Words", isDirectory: true))
    #expect(iOS.restorePlan == .beside(libraryDirectory: root, syncStateNames: ["sync", "pre-cloud-merge.sqlite"]))

    let mac = LibraryStorageLayout.mac(libraryDirectory: root)
    #expect(mac.learningTimeSyncDirectory == root.appendingPathComponent("Learning Time Sync", isDirectory: true))
    #expect(mac.vocabularyPacksDirectory == root.appendingPathComponent("Vocabulary Packs", isDirectory: true))
}

@Test func macLayoutAroundATestDatabaseKeepsItsFileName() {
    let database = root.appendingPathComponent("test.sqlite")
    let layout = LibraryStorageLayout.mac(databaseURL: database)
    #expect(layout.databaseURL == database)
    #expect(layout.libraryDirectory.path == root.path)
    #expect(relative(layout.syncMetadataDirectory) == "Cloud Sync")
}

@Test func standardLibraryFolderIsInApplicationSupport() {
    let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let directory = LibraryStorageLayout.standardLibraryDirectory()
    #expect(directory.path == applicationSupport.appendingPathComponent("neoanki2").path)
    #expect(LibraryStorageLayout.mac(libraryDirectory: directory).databaseURL.lastPathComponent == "neoanki2.sqlite")
}

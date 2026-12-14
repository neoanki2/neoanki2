import Foundation
import NeoAnkiApplication
@testable import NeoAnkiCloudSync
import NeoAnkiCore
import NeoAnkiTestSupport
import Testing

private struct CourseReplica {
    let repository: SQLiteLibraryRepository
    let directory: URL

    static func make() async throws -> Self {
        let directory = TestTemporaryDirectory.url.appendingPathComponent("course-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let repository = try SQLiteLibraryRepository(databaseURL: directory.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        return .init(repository: repository, directory: directory)
    }

    /// A second device holding the same library contents.
    func copy() async throws -> Self {
        let directory = TestTemporaryDirectory.url.appendingPathComponent("course-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("library.sqlite")
        try await repository.createBackup(at: url)
        let repository = try SQLiteLibraryRepository(databaseURL: url)
        try await repository.bootstrap()
        return .init(repository: repository, directory: directory)
    }

    func records(after cursor: Int64 = 0, deviceID: String) async throws -> [SyncRecordEnvelope] {
        try await SQLiteLibrarySyncAdapter(repository: repository)
            .encode(changes: repository.changes(after: cursor, limit: 1_000), deviceID: deviceID)
    }
}

private struct CourseContent {
    let deck: Deck
    let lessons: [UUID]
    let words: [UUID]

    static func make(in repository: SQLiteLibraryRepository) async throws -> Self {
        let deck = try await repository.createDeck(Deck(name: "Course"))
        let lessonType = try await repository.ensureLessonItemType()
        var lessons: [UUID] = [], words: [UUID] = []
        for index in 1...2 {
            let lesson = Item(itemTypeID: lessonType.id, fields: [
                .init(fieldID: CourseLessonItemType.titleFieldID, value: .text("Lesson \(index)")),
            ], deckID: deck.id)
            _ = try await repository.createItem(lesson)
            let word = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Word \(index)")),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Meaning \(index)")),
            ], deckID: deck.id)
            _ = try await repository.createItem(word)
            lessons.append(lesson.id)
            words.append(word.id)
        }
        return .init(deck: deck, lessons: lessons, words: words)
    }

    func definition(title: String = "Course", reversed: Bool = false) -> CourseDefinition {
        let lessons = zip(lessons, words).map { CourseLesson(itemID: $0, practiceItemIDs: [$1]) }
        return CourseDefinition(title: title, units: [
            CourseUnit(id: UUID(uuidString: "6F0C1D3A-6A1B-4C61-9D35-2B7E0F2C5A11")!, title: "Unit 1",
                       lessons: reversed ? lessons.reversed() : lessons),
        ])
    }
}

/// Copies for the course kinds only: the backup-based second device also
/// re-derives unrelated resources this file does not exercise.
private func courseConflictCopies(_ adapter: SQLiteLibrarySyncAdapter) async -> [SyncConflictCopy] {
    await adapter.preservedConflictCopies().filter { ["course", "lessonProgress"].contains($0.resourceKind) }
}

@Test func courseAndProgressReplicateWithDerivedOrderAndTombstones() async throws {
    let source = try await CourseReplica.make(), target = try await CourseReplica.make()
    defer {
        try? FileManager.default.removeItem(at: source.directory)
        try? FileManager.default.removeItem(at: target.directory)
    }
    let content = try await CourseContent.make(in: source.repository)
    try await source.repository.setCourseDefinition(content.definition(), deckID: content.deck.id)
    let readAt = Date(timeIntervalSince1970: 1_800_000_000)
    try await source.repository.setCourseLessonRead(content.lessons[0], isRead: true, asOf: readAt)
    let sourceAdapter = SQLiteLibrarySyncAdapter(repository: source.repository)
    let targetAdapter = SQLiteLibrarySyncAdapter(repository: target.repository)
    let initial = try await sourceAdapter.initialMerge(remote: [], deviceID: "source")
    #expect(initial.contains { $0.resourceKind == "course" && $0.id == content.deck.id.uuidString })
    #expect(initial.contains { $0.resourceKind == "lessonProgress" && $0.id == content.lessons[0].uuidString })
    // Delivery order does not matter: courses and progress apply after items.
    _ = try await targetAdapter.initialMerge(remote: initial.reversed(), deviceID: "target")
    #expect(try await target.repository.courseDefinition(deckID: content.deck.id) == content.definition())
    let lessons = try await target.repository.studyCourseLessons(in: .deck(content.deck.id))
    #expect(lessons.map(\.id) == content.lessons)
    #expect(lessons.map(\.isRead) == [true, false])
    #expect(lessons.map(\.practiceItemIDs) == content.words.map { [$0] })

    // An edit and a removal travel through the ordinary journal.
    let cursor = try await source.repository.changes(after: 0, limit: 1_000).last?.cursor ?? 0
    try await source.repository.setCourseDefinition(content.definition(reversed: true), deckID: content.deck.id)
    try await targetAdapter.applyRemote(try await source.records(after: cursor, deviceID: "source"), origin: .cloud)
    #expect(try await target.repository.studyCourseLessons(in: .deck(content.deck.id)).map(\.id)
        == content.lessons.reversed())
    let removal = try await source.repository.changes(after: 0, limit: 1_000).last?.cursor ?? 0
    try await source.repository.removeCourse(deckID: content.deck.id)
    let tombstones = try await source.records(after: removal, deviceID: "source")
    #expect(tombstones.map(\.isTombstone) == [true])
    try await targetAdapter.applyRemote(tombstones, origin: .cloud)
    #expect(try await target.repository.courseDefinition(deckID: content.deck.id) == nil)
    #expect(try await target.repository.studyCourseLessons(in: .deck(content.deck.id)).isEmpty)
}

@Test func identicalCoursesFromTwoDevicesMergeWithoutConflict() async throws {
    let local = try await CourseReplica.make()
    let content = try await CourseContent.make(in: local.repository)
    let cloud = try await local.copy()
    defer {
        try? FileManager.default.removeItem(at: local.directory)
        try? FileManager.default.removeItem(at: cloud.directory)
    }
    // Both devices derive the same course independently, as the schema 43
    // migration does.
    try await local.repository.setCourseDefinition(content.definition(), deckID: content.deck.id)
    try await cloud.repository.setCourseDefinition(content.definition(), deckID: content.deck.id)
    let localAdapter = SQLiteLibrarySyncAdapter(repository: local.repository)
    let remote = try await cloud.records(deviceID: "cloud")
    let upload = try await localAdapter.initialMerge(remote: remote, deviceID: "local")
    #expect(await courseConflictCopies(localAdapter).isEmpty)
    #expect(!upload.contains { $0.resourceKind == "course" })
}

@Test func differingCoursesKeepTheServerVersionAndPreserveTheLocalOne() async throws {
    let local = try await CourseReplica.make()
    let content = try await CourseContent.make(in: local.repository)
    let cloud = try await local.copy()
    defer {
        try? FileManager.default.removeItem(at: local.directory)
        try? FileManager.default.removeItem(at: cloud.directory)
    }
    try await local.repository.setCourseDefinition(content.definition(title: "Local"), deckID: content.deck.id)
    try await cloud.repository.setCourseDefinition(content.definition(title: "Cloud"), deckID: content.deck.id)
    let localAdapter = SQLiteLibrarySyncAdapter(repository: local.repository)
    _ = try await localAdapter.initialMerge(remote: try await cloud.records(deviceID: "cloud"), deviceID: "local")
    #expect(try await local.repository.courseDefinition(deckID: content.deck.id)?.title == "Cloud")
    let copies = await courseConflictCopies(localAdapter)
    #expect(copies.map(\.resourceKind) == ["course"])
    #expect(copies.first?.isRestorable == false)
}

@Test func lessonProgressCollisionsResolveByTimestampWithoutConflictCopies() async throws {
    let local = try await CourseReplica.make()
    let content = try await CourseContent.make(in: local.repository)
    try await local.repository.setCourseDefinition(content.definition(), deckID: content.deck.id)
    let cloud = try await local.copy()
    defer {
        try? FileManager.default.removeItem(at: local.directory)
        try? FileManager.default.removeItem(at: cloud.directory)
    }
    let older = Date(timeIntervalSince1970: 1_800_000_000)
    try await cloud.repository.setCourseLessonRead(content.lessons[0], isRead: true, asOf: older)
    try await local.repository.setCourseLessonRead(content.lessons[0], isRead: true,
                                                   asOf: older.addingTimeInterval(60))
    // A newer server state also wins without a copy.
    try await cloud.repository.setCourseLessonRead(content.lessons[1], isRead: true,
                                                   asOf: older.addingTimeInterval(120))
    try await local.repository.setCourseLessonRead(content.lessons[1], isRead: true, asOf: older)
    let localAdapter = SQLiteLibrarySyncAdapter(repository: local.repository)
    let cursor = try await local.repository.changes(after: 0, limit: 1_000).last?.cursor ?? 0
    _ = try await localAdapter.initialMerge(remote: try await cloud.records(deviceID: "cloud"), deviceID: "local")
    #expect(await courseConflictCopies(localAdapter).isEmpty)
    let lessons = try await local.repository.courseLessons(deckID: content.deck.id)
    #expect(lessons.map(\.progress?.readAt) == [older.addingTimeInterval(60), older.addingTimeInterval(120)])
    // The newer local state is journaled again so it replaces the server's.
    let republished = try await local.records(after: cursor, deviceID: "local")
    #expect(republished.contains { $0.resourceKind == "lessonProgress" && $0.id == content.lessons[0].uuidString })
    #expect(SyncMergePolicy.merge(local: republished, server: try await cloud.records(deviceID: "cloud"))
        .conflictCopies.isEmpty)
}

@Test func crossLibraryCollisionRemapsCourseItemsAndProgress() async throws {
    let local = try await CourseReplica.make(), remote = try await CourseReplica.make()
    defer {
        try? FileManager.default.removeItem(at: local.directory)
        try? FileManager.default.removeItem(at: remote.directory)
    }
    let content = try await CourseContent.make(in: remote.repository)
    try await remote.repository.setCourseDefinition(content.definition(), deckID: content.deck.id)
    try await remote.repository.setCourseLessonRead(content.lessons[0], isRead: true, asOf: .now)
    // The local library independently holds a different item with a lesson's ID.
    let clash = Item(id: content.lessons[0], itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Unrelated")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Item")),
    ])
    _ = try await local.repository.createItem(clash)
    let remoteRecords = try await SQLiteLibrarySyncAdapter(repository: remote.repository)
        .initialMerge(remote: [], deviceID: "remote")
    _ = try await SQLiteLibrarySyncAdapter(repository: local.repository)
        .initialMerge(remote: remoteRecords, deviceID: "local")
    let definition = try #require(try await local.repository.courseDefinition(deckID: content.deck.id))
    let lesson = try #require(definition.lessons.first?.itemID)
    #expect(lesson != content.lessons[0])
    #expect(try await local.repository.item(id: lesson)?.item.itemTypeID == CourseLessonItemType.id)
    #expect(try await local.repository.courseLessons(deckID: content.deck.id).first?.isRead == true)
    #expect(try await local.repository.item(id: content.lessons[0])?.item == clash)
}

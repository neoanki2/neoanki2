import Foundation
import NeoAnkiTestSupport
import SQLite3
import Testing
@testable import NeoAnkiCore

private func tempDatabaseURL() -> URL {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent("test.sqlite")
}

private func makeStore() async throws -> ItemStore {
    let store = try ItemStore(databaseURL: tempDatabaseURL())
    try await store.bootstrap()
    return store
}

@Test func bootstrapSeedsBasicItemType() async throws {
    let store = try await makeStore()

    let itemType = try await store.defaultItemType()

    #expect(itemType.id == BuiltInItemTypes.basicID)
    #expect(itemType.name == "Basic")
    #expect(itemType.fields.map(\.name) == ["Front", "Back"])
    #expect(itemType.templates.count == 1)
    #expect(itemType.templates.first?.interaction == .reveal)
}

@Test func createItemPersistsItemAndGeneratedCards() async throws {
    let store = try await makeStore()
    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]
    )

    let saved = try await store.createItem(item)
    let listed = try await store.listItems()

    #expect(saved.title == "Question")
    #expect(saved.subtitle == "Answer")
    #expect(saved.cardCount == 1)
    #expect(listed.count == 1)
    #expect(listed.first?.id == item.id)
    #expect(listed.first?.cardCount == 1)
}

@Test func deleteItemRemovesItemAndCards() async throws {
    let store = try await makeStore()
    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]
    )

    _ = try await store.createItem(item)
    #expect(try await store.listItems().count == 1)
    #expect(try await store.dueCount() == 1)

    let deleted = try await store.deleteItem(id: item.id)
    #expect(deleted == true)
    #expect(try await store.listItems().isEmpty)
    #expect(try await store.dueCount() == 0)
    #expect(try await store.fetchItem(id: item.id) == nil)
    #expect(try await store.deleteItem(id: item.id) == false)
}

@Test func deleteItemTypeRemovesUnusedType() async throws {
    let store = try await makeStore()
    let itemType = try ItemTypeBuilder.makeItemType(
        name: "Temporary",
        fields: [
            FieldDef(name: "A", type: .text, isRequired: true),
            FieldDef(name: "B", type: .text, isRequired: true),
        ]
    )
    let created = try await store.createItemType(itemType)

    #expect(try await store.deleteItemType(id: created.id) == true)
    #expect(try await store.listItemTypes().map(\.name).contains("Temporary") == false)
}

@Test func deletingBasicStarterDoesNotReseedAfterReopen() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()

    #expect(try await store.deleteItemType(id: BuiltInItemTypes.basicID))
    #expect(try await store.listItemTypes().map(\.id) == [BuiltInItemTypes.clozeID])

    let reopened = try ItemStore(databaseURL: databaseURL)
    try await reopened.bootstrap()
    #expect(try await reopened.listItemTypes().map(\.id) == [BuiltInItemTypes.clozeID])
}

@Test func emptyStarterConfigurationIsPersistedAsCompletedFirstRun() async throws {
    let databaseURL = tempDatabaseURL()
    let unseeded = try ItemStore(databaseURL: databaseURL, starterItemTypes: [])
    try await unseeded.bootstrap()
    #expect(try await unseeded.listItemTypes().isEmpty)

    let reopenedWithDefaultStarter = try ItemStore(databaseURL: databaseURL)
    try await reopenedWithDefaultStarter.bootstrap()
    #expect(try await reopenedWithDefaultStarter.listItemTypes().isEmpty)
}

@Test func deleteItemTypeRejectsTypeWithItems() async throws {
    let store = try await makeStore()
    let itemType = try ItemTypeBuilder.makeItemType(
        name: "Occupied",
        fields: [
            FieldDef(name: "A", type: .text, isRequired: true),
            FieldDef(name: "B", type: .text, isRequired: true),
        ]
    )
    let created = try await store.createItemType(itemType)
    let item = Item(
        itemTypeID: created.id,
        fields: [
            FieldValue(fieldID: created.fields[0].id, value: .text("Front")),
            FieldValue(fieldID: created.fields[1].id, value: .text("Back")),
        ]
    )
    _ = try await store.createItem(item)

    await #expect(throws: DatabaseError.invalidItemType("Remove all items of this type before deleting it.")) {
        try await store.deleteItemType(id: created.id)
    }
}

@Test func itemsSurviveStoreReopen() async throws {
    let databaseURL = tempDatabaseURL()
    let itemID: UUID

    do {
        let store = try ItemStore(databaseURL: databaseURL)
        try await store.bootstrap()
        let itemType = try await store.defaultItemType()
        let item = Item(
            itemTypeID: itemType.id,
            fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
            ]
        )
        itemID = item.id
        _ = try await store.createItem(item)
    }

    let reopened = try ItemStore(databaseURL: databaseURL)
    try await reopened.bootstrap()
    let listed = try await reopened.listItems()

    #expect(listed.count == 1)
    #expect(listed.first?.id == itemID)
    #expect(listed.first?.title == "Front")
    #expect(listed.first?.subtitle == "Back")
}

@Test func requiredFieldsMustBePresent() async throws {
    let store = try await makeStore()
    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Only front")),
        ]
    )

    await #expect(throws: DatabaseError.requiredFieldEmpty("Back")) {
        try await store.createItem(item)
    }
}

@Test func itemTypeAndCardSyncRollBackTogether() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    var itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]
    )
    _ = try await store.createItem(item)
    let reverse = try TemplateBuilder.makeRevealTemplate(
        name: "Reverse",
        promptFieldID: BuiltInItemTypes.backFieldID,
        answerFieldID: BuiltInItemTypes.frontFieldID,
        in: itemType
    )
    itemType.templates.append(reverse)
    try executeTestSQL(
        """
        CREATE TRIGGER force_card_insert_failure
        BEFORE INSERT ON cards
        BEGIN
            SELECT RAISE(ABORT, 'forced card sync failure');
        END;
        """,
        at: databaseURL
    )

    await #expect(throws: DatabaseError.self) {
        try await store.updateItemType(itemType)
    }

    let persistedType = try await store.defaultItemType()
    #expect(persistedType.templates.count == 1)
    #expect(try await store.listItems().first?.cardCount == 1)
}

@Test func batchImportRollsBackEveryRowOnDatabaseFailure() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    try executeTestSQL(
        """
        CREATE TRIGGER force_second_item_failure
        BEFORE INSERT ON items
        WHEN (SELECT COUNT(*) FROM items) >= 1
        BEGIN
            SELECT RAISE(ABORT, 'forced second item failure');
        END;
        """,
        at: databaseURL
    )
    let json = """
    {
      "itemType": "Basic",
      "rows": [
        { "Front": "One", "Back": "1" },
        { "Front": "Two", "Back": "2" }
      ]
    }
    """.data(using: .utf8)!

    await #expect(throws: DatabaseError.self) {
        try await store.importItems(from: json, adapter: JSONImportAdapter())
    }

    #expect(try await store.listItems().isEmpty)
    #expect(try await store.dueCount() == 0)
}

@Test func fetchItemReturnsItemAndType() async throws {
    let store = try await makeStore()
    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Question")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
        ]
    )
    _ = try await store.createItem(item)

    let fetched = try await store.fetchItem(id: item.id)
    #expect(fetched?.item.id == item.id)
    #expect(fetched?.itemType.id == itemType.id)
    #expect(fetched?.item.value(for: BuiltInItemTypes.frontFieldID) == .text("Question"))
}

private func executeTestSQL(_ sql: String, at url: URL) throws {
    var db: OpaquePointer?
    guard sqlite3_open(url.path(percentEncoded: false), &db) == SQLITE_OK, let db else {
        throw DatabaseError.openFailed("Could not open test database.")
    }
    defer { sqlite3_close(db) }

    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
        throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(db)))
    }
}

@Test func fetchItemReturnsNilForMissingID() async throws {
    let store = try await makeStore()
    #expect(try await store.fetchItem(id: UUID()) == nil)
}

@Test func persistedLegacyProfileIsQuarantinedAndDoesNotDriveScheduling() async throws {
    let databaseURL = tempDatabaseURL()
    var weights = FSRSScheduler.Parameters.defaultWeights
    weights[0] = 2.5
    let expected = FSRSScheduler.Parameters(weights: weights, enableFuzz: false)

    let database = try SQLiteDatabase(path: databaseURL)
    try await database.migrate()
    let hex = try JSONEncoder().encode(expected).map { String(format: "%02x", $0) }.joined()
    try executeTestSQL(
        """
        INSERT INTO scheduler_params
            (profile_id, parameters, optimized_at, sample_count, log_loss)
        VALUES ('learner-a', X'\(hex)', 100, 120, 0.4);
        """,
        at: databaseURL
    )

    let store = try ItemStore(databaseURL: databaseURL, profileID: "learner-a")
    try await store.bootstrap()
    #expect(await store.schedulingParameters() == FSRSScheduler.Parameters())
    #expect(try await store.schedulingHealthSnapshot().legacyParametersQuarantined)

    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
        ]
    )
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    _ = try await store.createItem(item, now: now)
    let card = try #require(await store.fetchDueCards(asOf: now).first)
    let memory = try await store.submitReview(cardID: card.id, rating: .again, now: now)

    #expect(memory.stability == FSRSScheduler.Parameters.defaultWeights[0])
}

@Test func persistedFSRS5ProfileIsQuarantinedAcrossRelaunch() async throws {
    let databaseURL = tempDatabaseURL()
    let database = try SQLiteDatabase(path: databaseURL)
    try await database.migrate()
    let legacyWeights = [
        0.40255, 1.18385, 3.173, 15.69105, 7.1949, 0.5345, 1.4604, 0.0046,
        1.54575, 0.1192, 1.01925, 1.9395, 0.11, 0.29605, 2.2698, 0.2315,
        2.9898, 0.51655, 0.6621,
    ]
    let json = try JSONSerialization.data(withJSONObject: [
        "weights": legacyWeights,
        "requestRetention": 0.9,
        "maximumInterval": 36_500,
        "enableFuzz": false,
    ])
    let hex = json.map { String(format: "%02x", $0) }.joined()
    try executeTestSQL(
        """
        INSERT INTO scheduler_params
            (profile_id, parameters, optimized_at, sample_count, log_loss)
        VALUES ('legacy-v5', X'\(hex)', 100, 120, 0.4);
        """,
        at: databaseURL
    )

    let firstOpen = try ItemStore(databaseURL: databaseURL, profileID: "legacy-v5")
    try await firstOpen.bootstrap()
    let first = await firstOpen.schedulingParameters()
    #expect(first == FSRSScheduler.Parameters())
    #expect(try await firstOpen.schedulingHealthSnapshot().legacyParametersQuarantined)

    let reopened = try ItemStore(databaseURL: databaseURL, profileID: "legacy-v5")
    try await reopened.bootstrap()
    #expect(await reopened.schedulingParameters() == first)
    #expect(try await reopened.schedulingHealthSnapshot().legacyParametersQuarantined)
}

@Test func revertMarksReviewInactiveWithoutDeletingHistory() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let itemType = try await store.defaultItemType()
    let item = Item(
        itemTypeID: itemType.id,
        fields: [
            FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
            FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
        ]
    )
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    _ = try await store.createItem(item, now: now)
    let card = try #require(await store.fetchDueCards(asOf: now).first)

    let submission = try await store.submitReviewWithReceipt(
        cardID: card.id,
        rating: .good,
        now: now
    )
    try await store.revertReview(reviewLogID: submission.reviewLogID, now: now)

    #expect(try await store.reviewLogCount(for: card.id) == 0)
    #expect(try await store.rawReviewLogCount(for: card.id) == 1)
}

@Test func immediateRepairStatePersistsAcrossReopenAndUndoRestoresExactState() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let itemType = try await store.defaultItemType()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    _ = try await store.createItem(
        Item(
            itemTypeID: itemType.id,
            fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
            ]
        ),
        now: start
    )
    let original = try #require(await store.fetchDueCards(asOf: start).first)

    let first = try await store.submitReviewWithReceipt(
        cardID: original.id,
        rating: .again,
        now: start
    )
    #expect(first.memory.phase == .learning)
    #expect(first.memory.stepIndex == 0)
    #expect(first.memory.due == start)
    #expect(try await store.fetchDueCards(asOf: start).count == 1)

    let reopened = try ItemStore(databaseURL: databaseURL)
    try await reopened.bootstrap()
    let due = try #require(
        await reopened.fetchDueCards(asOf: start).first
    )
    #expect(due.card.memory == first.memory)

    let second = try await reopened.submitReviewWithReceipt(
        cardID: due.id,
        rating: .again,
        now: start.addingTimeInterval(30)
    )
    #expect(second.memory.lapses == 0)
    let logs = try await SQLiteDatabase(path: databaseURL).fetchActiveReviewLogs()
    #expect(logs.count == 2)
    #expect(logs[1].scheduledDays == 0)
    #expect(abs(logs[1].elapsedDays - (30 / 86_400)) < 1e-12)
    #expect(logs[1].phaseBefore == .learning)

    try await reopened.revertReview(
        reviewLogID: second.reviewLogID,
        now: start.addingTimeInterval(30)
    )
    let restored = try #require(
        await reopened.fetchDueCards(asOf: start.addingTimeInterval(30)).first
    )
    #expect(restored.card.memory == first.memory)
}

@Test func reviewAgainEntersImmediateRelearningThroughStore() async throws {
    let databaseURL = tempDatabaseURL()
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let itemType = try await store.defaultItemType()
    let now = Date(timeIntervalSinceReferenceDate: 806_926_474.635_533)
    _ = try await store.createItem(
        Item(
            itemTypeID: itemType.id,
            fields: [
                FieldValue(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Front")),
                FieldValue(fieldID: BuiltInItemTypes.backFieldID, value: .text("Back")),
            ]
        ),
        now: now.addingTimeInterval(-3_600)
    )
    let card = try #require(await store.fetchDueCards(asOf: now).first)
    let reviewMemory = MemoryState(
        stability: 0.006940758044349528,
        difficulty: 9.955935509193166,
        due: Date(timeIntervalSinceReferenceDate: 806_923_269.169_737),
        lastReview: Date(timeIntervalSinceReferenceDate: 806_922_669.488_242),
        reps: 7,
        lapses: 0,
        phase: .review
    )
    let active = try #require(
        try await store.schedulingHealthSnapshot().activeParameterSet
    )
    try await SQLiteDatabase(path: databaseURL).updateCardSchedulingMemory(
        card.id,
        memory: reviewMemory,
        modelVersion: active.modelVersion,
        parameterSetID: active.id
    )

    let submission = try await store.submitReviewWithReceipt(
        cardID: card.id,
        rating: .again,
        now: now
    )

    #expect(submission.memory.phase == .relearning)
    #expect(submission.memory.due == now)
    #expect(submission.memory.lapses == 1)
    let persisted = try #require(try await SQLiteDatabase(path: databaseURL).fetchCard(id: card.id))
    #expect(persisted.memory == submission.memory)
}

@Test func optimizationPersistsThroughStoreAPIAndReopen() async throws {
    let databaseURL = tempDatabaseURL()
    defer { try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent()) }
    let store = try ItemStore(databaseURL: databaseURL, profileID: "learner-b")
    try await store.bootstrap()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let card = try await createOptimizationFixtureCard(in: store, start: start)
    _ = try await seedEligibleOptimizationHistory(in: store, card: card, start: start)

    let result = try #require(try await store.runAutomaticFSRSOptimization(
        minimumObservations: 400,
        now: .now,
        enforceCadence: false
    ))
    let health = try await store.schedulingHealthSnapshot()
    let run = try #require(health.lastOptimizationRun)
    let candidateID = try #require(run.candidateParameterSetID)
    let candidate = try #require(
        try await store.fsrsParameterSets().first { $0.id == candidateID }
    )
    #expect(candidate.weights == result.parameters.weights)
    if run.decision == .promoted {
        #expect(run.reason == nil)
        #expect((run.metrics["tuning.stepFraction"] ?? 0) > 0)
        #expect((run.metrics["tuning.stepFraction"] ?? 1) <= 0.125)
        #expect(abs(run.metrics["tuning.estimatedWorkloadChange"] ?? 1) <= 0.05)
        #expect(health.activeParameterSet?.id == candidateID)
    } else {
        #expect(health.activeParameterSet?.id != candidateID)
    }

    let reopened = try ItemStore(databaseURL: databaseURL, profileID: "learner-b")
    try await reopened.bootstrap()
    let reopenedHealth = try await reopened.schedulingHealthSnapshot()
    #expect(reopenedHealth.lastOptimizationRun?.id == run.id)
    #expect(reopenedHealth.activeParameterSet?.id == health.activeParameterSet?.id)
}

@Test func automaticOptimizationContinuesOnlyWhenHistoryChanges() async throws {
    let databaseURL = tempDatabaseURL()
    defer { try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent()) }
    let store = try ItemStore(databaseURL: databaseURL)
    try await store.bootstrap()
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let card = try await createOptimizationFixtureCard(in: store, start: start)

    // Too little history to fit: the automatic path must not touch parameters
    // and must not record an attempt it never made.
    let untuned = await store.schedulingParameters()
    #expect(try await store.runAutomaticFSRSOptimization(
        minimumObservations: FSRSOptimizer.defaultMinimumObservations,
        now: start
    ) == nil)
    #expect(await store.schedulingParameters() == untuned)
    #expect(try await store.lastOptimizationAttempt() == nil)

    let end = try await seedEligibleOptimizationHistory(in: store, card: card, start: start)

    let result = try #require(try await store.runAutomaticFSRSOptimization(
        minimumObservations: FSRSOptimizer.defaultMinimumObservations,
        now: end
    ))
    #expect(result.observationCount >= 400)
    let attempt = try #require(await store.lastOptimizationAttempt())
    #expect(attempt.reviewLogCount == 500)
    #expect(attempt.attemptedAt == end)

    // A second call with no new reviews must not refit.
    #expect(try await store.runAutomaticFSRSOptimization(
        minimumObservations: FSRSOptimizer.defaultMinimumObservations,
        now: end
    ) == nil)
    #expect(try await store.fsrsOptimizationRuns().count == 1)

    // One new usable outcome is reconsidered once the 30-day maintenance
    // interval has elapsed. Earlier calls wait for 100 new targets.
    let database = await store.database
    let prior = try #require(try await database.fetchActiveReviewLogs().last)
    let continuedAt = end.addingTimeInterval(30 * 86_400)
    try await store.applySynchronizedReview(ReviewLog(
        cardID: prior.cardID,
        reviewedAt: continuedAt,
        rating: .good,
        elapsedDays: 1,
        scheduledDays: 1,
        phaseBefore: .review,
        durationMs: 500
    ))
    _ = try #require(try await store.runAutomaticFSRSOptimization(
        minimumObservations: FSRSOptimizer.defaultMinimumObservations,
        now: continuedAt
    ))
    #expect(try await store.fsrsOptimizationRuns().count == 2)

    // Each profile fits its own weights, so a different profile in the same
    // library starts with no attempt of its own.
    let otherProfile = try ItemStore(databaseURL: databaseURL, profileID: "learner-c")
    try await otherProfile.bootstrap()
    #expect(try await otherProfile.lastOptimizationAttempt() == nil)
}

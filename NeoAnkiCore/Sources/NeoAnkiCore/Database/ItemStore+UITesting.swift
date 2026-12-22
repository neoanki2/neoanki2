import Foundation

extension ItemStore {
    /// Corrupts a persisted item type definition for UI testing only.
    public func testingCorruptItemTypeDefinition(id: UUID) async throws {
        try await database.replaceItemTypeDefinition(
            id: id,
            with: Data(#"{"templates":[{"broken":true}]}"#.utf8)
        )
    }

    /// Makes a card a review last seen at `lastReview` and due at `due`, as if
    /// graded under the active scheduler, so the next grade schedules from it
    /// instead of replaying history. For tests only.
    public func testingScheduleReview(cardID: UUID, lastReview: Date, due: Date) async throws {
        let context = try await activeSchedulingContext(for: try await card(id: cardID), now: lastReview)
        try await database.updateCardSchedulingMemory(cardID, memory: MemoryState(
            stability: due.timeIntervalSince(lastReview) / 86_400, difficulty: 5, due: due, lastReview: lastReview,
            reps: 4, phase: .review), modelVersion: context.parameterSet.modelVersion, parameterSetID: context.parameterSet.id)
    }
}

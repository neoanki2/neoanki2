import Foundation
import NeoAnkiTestSupport
import NeoAnkiApplication
import NeoAnkiCore
import Testing
@testable import NeoAnkiFeatures

/// The batch organizer both library shells wrap.
@Suite @MainActor struct LibraryItemOrganizerTests {
    private func makeLibrary() async throws -> (SQLiteLibraryRepository, [UUID], URL) {
        let root = TestTemporaryDirectory.url.appendingPathComponent("organizer-\(UUID())")
        let repository = try SQLiteLibraryRepository(databaseURL: root.appendingPathComponent("library.sqlite"))
        try await repository.bootstrap()
        var ids: [UUID] = []
        for title in ["One", "Two"] {
            let item = Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
                .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text(title)),
                .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("Answer")),
            ])
            ids.append(try await repository.createItem(item, asOf: .now).id)
        }
        return (repository, ids, root)
    }

    @Test func batchesReportReceiptsAroundTheCommandAndOfferOneUndo() async throws {
        let (repository, ids, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        var events: [String] = []
        let organizer = LibraryItemOrganizer(library: repository,
            commandBoundary: { events.append("boundary") },
            commandFinished: { receipt, _ in events.append(receipt == nil ? "finished" : "receipt") })
        #expect(organizer.isSupported)

        let receipt = try await organizer.changeTag("unit", adding: true, itemIDs: Set(ids))
        #expect(receipt.changedItemCount == 2)
        #expect(events == ["boundary", "receipt", "boundary"])
        #expect(organizer.message == "Added “unit” to 2 items.")
        #expect(organizer.lastBatch == receipt)
        #expect(try await organizer.tagUsage().map(\.name) == ["unit"])

        #expect(try await organizer.undoLastBatch())
        #expect(organizer.message == "Undone.")
        #expect(organizer.lastBatch == nil)
        #expect(try await organizer.tagUsage().isEmpty)
        #expect(try await organizer.undoLastBatch() == false, "Nothing is left to undo")
    }

    @Test func aBatchThatChangesNothingOffersNoUndo() async throws {
        let (repository, ids, root) = try await makeLibrary()
        defer { try? FileManager.default.removeItem(at: root) }
        let organizer = LibraryItemOrganizer(library: repository)
        try await organizer.changeTag("absent", adding: false, itemIDs: Set(ids))
        #expect(organizer.lastBatch == nil)
        #expect(organizer.message == "No items had “absent”.")
        organizer.dismissMessage()
        #expect(organizer.message == nil)
    }

    @Test func theRequestHashDistinguishesTagsAndDestinations() {
        let ids: Set<UUID> = [UUID(), UUID()]
        #expect(LibraryItemOrganizer.requestInput(ids: ids, extra: "a")
            != LibraryItemOrganizer.requestInput(ids: ids, extra: "b"))
        #expect(LibraryItemOrganizer.requestInput(ids: ids, extra: "a")
            == LibraryItemOrganizer.requestInput(ids: Set(ids.reversed()), extra: "a"))
    }

    @Test func anUnsupportedLibraryReportsUnavailableWithoutABoundary() async throws {
        var boundaries = 0
        let organizer = LibraryItemOrganizer(library: "not a library", commandBoundary: { boundaries += 1 })
        #expect(!organizer.isSupported)
        #expect(try await organizer.tagUsage().isEmpty)
        await #expect(throws: LibraryOrganizationUnavailable.self) {
            try await organizer.forget([UUID()])
        }
        #expect(boundaries == 2, "The boundary also closes around a failed command")
        #expect(organizer.message == nil)
    }
}

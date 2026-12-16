import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing

@Test func userFacingErrorMapsRequiredField() {
    let error = DatabaseError.requiredFieldEmpty("Back")
    #expect(UserFacingErrorMessages.message(from: error) == "Back is required.")
}

@Test func userFacingErrorMapsGenericDatabaseError() {
    let error = DatabaseError.openFailed("test")
    #expect(
        UserFacingErrorMessages.message(from: error)
            == "NeoAnki2 couldn't open your library. Check that its folder is available, then try again."
    )
}

@Test func userFacingErrorMapsUnknownError() {
    struct SampleError: Error {}
    #expect(UserFacingErrorMessages.message(from: SampleError()) == "Something went wrong. Try again.")
}

@Test func userFacingErrorExplainsNewerLibrary() {
    let error = DatabaseError.unsupportedSchemaVersion(999)
    #expect(
        UserFacingErrorMessages.message(from: error)
            == "This library was created by a newer version of NeoAnki2."
    )
}

@Test func userFacingErrorExplainsPreReleaseLibrary() {
    let message = UserFacingErrorMessages.message(from: DatabaseError.librarySchemaTooOld(20))
    #expect(
        message
            == "This library was created by a NeoAnki2 pre-release build from before August 2026 and can't be upgraded by this version. Export its decks with that build, or contact support."
    )
    #expect(message != UserFacingErrorMessages.message(from: DatabaseError.unsupportedSchemaVersion(999)))
}

@Test func userFacingErrorExplainsUnreadableSchema() {
    #expect(
        UserFacingErrorMessages.message(from: DatabaseError.schemaVersionReadFailed)
            == "NeoAnki2 couldn't read this library. Its database may be damaged."
    )
}

@Test func userFacingErrorMapsInvalidItemType() {
    let error = DatabaseError.invalidItemType("Template is invalid.")
    #expect(UserFacingErrorMessages.message(from: error) == "This item type isn't valid. Check its fields and templates.")
}

@Test func userFacingErrorMapsMediaErrorsWithoutTechnicalDetails() {
    #expect(
        UserFacingErrorMessages.message(from: MediaError.fileTooLarge(.audio, maxBytes: 20_000_000))
            == "Choose an audio file smaller than 20 MB."
    )
    #expect(
        UserFacingErrorMessages.message(from: MediaError.readFailed)
            == "That media file couldn't be read. Check that it still exists and try again."
    )
}

@Test func userFacingErrorMapsClozeErrorsToRecoverySteps() {
    #expect(
        UserFacingErrorMessages.message(from: ClozeValidationError.blankOutOfBounds)
            == "That blank no longer matches the text. Mark it again."
    )
    #expect(
        UserFacingErrorMessages.message(from: ClozeValidationError.overlappingBlanks)
            == "Blanks can't overlap."
    )
}

@Test func userFacingErrorDoesNotExposeImportParserDetails() {
    let message = UserFacingErrorMessages.message(
        from: ImportError.invalidFormat("NSCocoaErrorDomain Code=3840")
    )
    #expect(message == "This import file couldn't be read. Check its format and try again.")
    #expect(!message.contains("NSCocoaErrorDomain"))
}

@Test func userFacingErrorExplainsImportFormatProblem() {
    let error = ImportError.invalidFormat(
        "CSV cannot import the structured field \"Image\". Use JSON for cloze and media fields."
    )
    #expect(
        UserFacingErrorMessages.importMessage(from: error)
            == "This file couldn’t be imported. CSV cannot import the structured field \"Image\". Use JSON for cloze and media fields."
    )
}

@Test func userFacingErrorExplainsMissingImportItemType() {
    let error = ImportError.itemTypeNotFound("Vocabulary")
    #expect(
        UserFacingErrorMessages.importMessage(from: error)
            == "There is no item type named “Vocabulary”. Create it first or update the JSON file."
    )
}

@Test func importMessageMapsClozeAndMediaErrorsToPlainLanguage() {
    // These previously leaked raw `localizedDescription` text through the import path.
    #expect(
        UserFacingErrorMessages.importMessage(from: ClozeValidationError.overlappingBlanks)
            == "Blanks can't overlap."
    )
    #expect(
        UserFacingErrorMessages.importMessage(from: MediaError.fileTooLarge(.image, maxBytes: 10_000_000))
            == "Choose an image file smaller than 10 MB."
    )
    #expect(
        UserFacingErrorMessages.importMessage(from: MediaError.unsupportedFormat(.video))
            == "Choose a supported video file."
    )
}

@Test func userFacingErrorKeepsLearnerWrittenDescriptions() {
    #expect(UserFacingErrorMessages.message(from: SampleDeckError.libraryNotEmpty)
        == "The sample deck is only offered for an empty library.")
    let presented = UserFacingError(title: "Sync Is Offline", message: "Reconnect to iCloud and try again.")
    #expect(UserFacingErrorMessages.message(from: presented) == "Reconnect to iCloud and try again.")
    #expect(UserFacingErrorMessages.importMessage(from: presented) == "Reconnect to iCloud and try again.")
}

@Test func userFacingErrorHidesFileSystemDetails() {
    let error = CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "/private/var/secret.json"])
    #expect(UserFacingErrorMessages.message(from: error)
        == "NeoAnki2 couldn’t read or write the file. Check that it is available and that there is enough free space.")
    #expect(UserFacingErrorMessages.importMessage(from: error)
        == "NeoAnki2 couldn’t read the selected file. Check that it still exists and try again.")
    #expect(UserFacingErrorMessages.message(from: NSError(domain: "SQLite", code: 11))
        == UserFacingErrorMessages.genericMessage)
}

/// The mapper behind every shared feature model, used as-is on iOS, must
/// present the shared table and never the error's debug text.
@Test func defaultMapperNeverShowsRawErrorText() {
    let mapper = DefaultUserFacingErrorMapper()
    let known: [any Error] = [
        DatabaseError.queryFailed("SELECT * FROM cards: disk I/O error"),
        DatabaseError.openFailed("/Users/someone/Library/neoanki.sqlite"),
        DatabaseError.executeFailed("constraint failed"),
        DatabaseError.itemNotFound(UUID()),
        DatabaseError.invalidItemType("Template is invalid."),
        MediaError.readFailed,
        MediaError.fileTooLarge(.video, maxBytes: 100_000_000),
        ClozeValidationError.overlappingBlanks,
        ImportError.invalidFormat("NSCocoaErrorDomain Code=3840"),
        CocoaError(.fileWriteOutOfSpace),
        NSError(domain: "NSPOSIXErrorDomain", code: 28),
    ]
    for error in known {
        let mapped = mapper.map(error)
        #expect(mapped.message == UserFacingErrorMessages.message(from: error))
        #expect(mapped.message != String(describing: error))
        #expect(mapped.message != error.localizedDescription)
        for leak in ["queryFailed", "SELECT", "/Users/", "constraint", "NSCocoaErrorDomain", "Error Domain", "Code="] {
            #expect(!mapped.message.contains(leak), "\(error) leaked \(leak)")
        }
    }
    #expect(mapper.map(DatabaseError.queryFailed("x")).message == "Your library couldn't be loaded. Try again.")
}

@Test func defaultMapperPassesPresentedErrorsThrough() {
    let presented = UserFacingError(title: "Reminders Are Disabled", message: "Allow notifications.")
    #expect(DefaultUserFacingErrorMapper().map(presented) == presented)
}

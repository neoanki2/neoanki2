import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures

/// The Transfer screen's import review: the shared review over a private
/// staged copy, with a row preview and `.neodeck` packages. It closes itself
/// when finished and reports unexpected failures in an alert.
typealias MobileImportReview = ImportReviewModel

extension ImportReviewModel {
    convenience init(model: LibraryFeatureModel) {
        self.init(
            configuration: ImportReviewConfiguration(acceptsPortableDecks: true, stagesPrivateCopy: true,
                previewsRows: true, closesWhenFinished: true, closesOnUnexpectedFailure: true),
            authoringChoices: { [weak model] deckID in
                guard let model else { throw CancellationError() }
                return try await model.authoringChoices(for: deckID)
            },
            importItems: { [weak model] request in
                guard let model else { throw CancellationError() }
                let report = try await model.importItems(request.data, format: request.format,
                    itemTypeID: request.itemTypeID, deckID: request.deckID,
                    skipsExistingItems: request.skipsExistingItems)
                return (report, nil)
            },
            importPortableDeck: { [weak model] url in
                guard let model else { throw CancellationError() }
                return ImportReport(importedCount: try await model.importPortableDeck(from: url,
                    conflict: .useMatchingSchema).itemCount)
            }
        )
    }

    /// Replaces the reviewed file with another, such as a corrected copy.
    func replace(with url: URL) async { await select(url) }
}

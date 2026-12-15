import Foundation
import NeoAnkiFeatures
import NeoAnkiVocabularyKit

extension VocabularyPackLibraryModel {
    /// The iOS composition of the shared vocabulary pack library: iCloud and
    /// catalog pack downloads continue as background tasks.
    static func mobile(
        rootURL: URL,
        cloudTransport: (any VocabularyPackCloudTransport)? = nil
    ) -> VocabularyPackLibraryModel {
        #if os(iOS)
        VocabularyPackLibraryModel(rootURL: rootURL, cloudTransport: cloudTransport) { subject, onExpiration in
            MobileVocabularyDownloadActivity(subject: subject, onExpiration: onExpiration)
        }
        #else
        // Headless tests run the same model without iOS background tasks.
        VocabularyPackLibraryModel(rootURL: rootURL, cloudTransport: cloudTransport)
        #endif
    }
}

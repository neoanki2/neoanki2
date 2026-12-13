import Foundation
import NeoAnkiFeatures
import NeoAnkiVocabularyKit

extension VocabularyPackLibraryModel {
    /// The iOS composition of the shared vocabulary pack library: pack
    /// downloads continue as background tasks.
    static func mobile(
        rootURL: URL,
        cloudTransport: (any VocabularyPackCloudTransport)? = nil
    ) -> VocabularyPackLibraryModel {
        #if os(iOS)
        VocabularyPackLibraryModel(rootURL: rootURL, cloudTransport: cloudTransport) { pack, onExpiration in
            MobileVocabularyDownloadActivity(pack: pack, onExpiration: onExpiration)
        }
        #else
        // Headless tests run the same model without iOS background tasks.
        VocabularyPackLibraryModel(rootURL: rootURL, cloudTransport: cloudTransport)
        #endif
    }
}

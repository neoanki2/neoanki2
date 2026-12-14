import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Testing
import UniformTypeIdentifiers

/// The iOS add and edit screens share how a media field receives content.
@Suite struct MediaIngestPolicyTests {
    @Test func mediaFieldsStoreTheirOwnKindAndEverythingElseStoresAnImage() {
        let expected: [FieldType: MediaKind] = [
            .audio: .audio, .image: .image, .gif: .gif, .video: .video, .imageOcclusion: .image,
            .text: .image, .richText: .image, .number: .image, .checkbox: .image, .cloze: .image, .studyExercise: .image, .document: .image,
        ]
        #expect(Set(expected.keys) == Set(FieldType.allCases))
        for type in FieldType.allCases {
            #expect(MediaIngestPolicy.mediaKind(for: type) == expected[type], "\(type)")
        }
    }

    @Test func filePickersOfferTheFieldsContentTypeAndAnyDataOtherwise() {
        #expect(MediaIngestPolicy.allowedContentTypes(for: .audio) == [.audio])
        #expect(MediaIngestPolicy.allowedContentTypes(for: .image) == [.image])
        #expect(MediaIngestPolicy.allowedContentTypes(for: .gif) == [.gif])
        #expect(MediaIngestPolicy.allowedContentTypes(for: .video) == [.movie])
        #expect(MediaIngestPolicy.allowedContentTypes(for: .imageOcclusion) == [.data])
        #expect(MediaIngestPolicy.allowedContentTypes(for: nil) == [.data])
        for type in FieldType.allCases where type.mediaKind == nil {
            #expect(MediaIngestPolicy.allowedContentTypes(for: type) == [.data], "\(type)")
        }
    }

    @Test func onlyAUserCancellationIsSilenced() {
        #expect(MediaIngestPolicy.isUserCancellation(CocoaError(.userCancelled)))
        #expect(!MediaIngestPolicy.isUserCancellation(CocoaError(.fileReadNoSuchFile)))
        #expect(!MediaIngestPolicy.isUserCancellation(MediaError.readFailed))
        // Characterizes the existing rule: only the code is compared, not the domain.
        #expect(MediaIngestPolicy.isUserCancellation(NSError(domain: "picker", code: CocoaError.userCancelled.rawValue)))
    }
}

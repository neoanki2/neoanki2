import Foundation
import NeoAnkiCore
import UniformTypeIdentifiers

/// Pure rules shared by the iOS add and edit screens when a media field
/// receives a photo, file, or camera capture.
public enum MediaIngestPolicy {
    /// Image occlusion stores its picture as an image; a field without a
    /// media kind falls back to image as well.
    public static func mediaKind(for fieldType: FieldType) -> MediaKind {
        fieldType.mediaKind ?? .image
    }

    /// File-picker content types for a media field. Image occlusion and
    /// non-media fields accept any data.
    public static func allowedContentTypes(for fieldType: FieldType?) -> [UTType] {
        switch fieldType {
        case .audio: [.audio]
        case .image: [.image]
        case .gif: [.gif]
        case .video: [.movie]
        default: [.data]
        }
    }

    /// Placeholder of a media field's optional description on every platform.
    public static func descriptionPrompt(for kind: MediaKind) -> String {
        kind == .audio ? "Audio description (optional)" : "Visual description (optional)"
    }

    public static func descriptionPrompt(for fieldType: FieldType) -> String {
        descriptionPrompt(for: mediaKind(for: fieldType))
    }

    /// A dismissed picker or camera is not reported as an error.
    public static func isUserCancellation(_ error: any Error) -> Bool {
        (error as NSError).code == CocoaError.userCancelled.rawValue
    }
}

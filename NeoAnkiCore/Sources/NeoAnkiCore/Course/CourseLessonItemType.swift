import Foundation

/// The built-in Lesson item type: a titled document that a course asks the
/// learner to read. It has no card setups, so lessons are never scheduled.
/// Stable identities let independently created libraries share lessons.
public enum CourseLessonItemType {
    public static let id = UUID(uuidString: "A2000003-0000-4000-8000-000000000001")!
    public static let titleFieldID = UUID(uuidString: "A2000003-0001-4000-8000-000000000001")!
    public static let contentFieldID = UUID(uuidString: "A2000003-0002-4000-8000-000000000001")!

    public static let itemType = ItemType(
        id: id,
        name: "Lesson",
        fields: [
            FieldDef(id: titleFieldID, name: "Title", type: .text, isRequired: true),
            FieldDef(id: contentFieldID, name: "Content", type: .document),
        ],
        templates: []
    )
}

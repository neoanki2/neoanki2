import Foundation
@testable import NeoAnkiAPI
import NeoAnkiCore
import Testing

private func lessonType() -> (ItemType, FieldDef, FieldDef) {
    let title = FieldDef(name: "Title", type: .text, isRequired: true)
    let lesson = FieldDef(name: "Lesson", type: .document)
    let type = ItemType(name: "API Lesson", fields: [title, lesson], templates: [
        Template(name: "Lesson", prompt: Side(slots: [Slot(source: .field(title.id))]),
                 answer: Side(slots: [Slot(source: .field(lesson.id))]), interaction: .reveal,
                 skill: Skill(input: .text, output: .text, operation: .recall)),
    ])
    return (type, title, lesson)
}

private func createLesson(
    _ api: NeoAnkiAPIService, token: String, type: ItemType, title: FieldDef, lesson: FieldDef,
    document: Any, key: String
) async throws -> APIResponse {
    let body: [String: Any] = [
        "itemTypeId": type.id.uuidString.lowercased(),
        "deckId": NSNull(),
        "fields": [
            ["fieldId": title.id.uuidString.lowercased(), "value": ["type": "text", "text": "Lesson"]],
            ["fieldId": lesson.id.uuidString.lowercased(), "value": ["type": "document", "document": document]],
        ],
        "tags": [],
    ]
    return await api.handle(APIRequest(
        method: .post, path: "/v1/items",
        headers: ["Host": "127.0.0.1:8766", "Authorization": "Bearer \(token)", "Idempotency-Key": key],
        body: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    ))
}

private func firstError(_ response: APIResponse) throws -> [String: Any]? {
    (try jsonObject(response)["errors"] as? [[String: Any]])?.first
}

@Test func itemCreationRoundTripsADocumentWithReadingsLinksAndTables() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write"])
    let (type, title, lesson) = lessonType()
    _ = try await store.createItemType(type)
    let linked = UUID().uuidString.lowercased()
    let document: [String: Any] = ["blocks": [
        ["type": "heading", "level": 1, "number": 2, "inlines": [["span": ["text": "Particles", "styles": []]]]],
        ["type": "paragraph", "inlines": [
            ["span": ["text": "猫", "styles": ["bold"], "language": "ja",
                      "ruby": ["reading": "ねこ", "visibility": "onDemand"]]],
            ["span": ["text": " lesson", "styles": [], "link": "neoanki://item/\(linked)"]],
        ]],
        ["type": "table", "rows": [
            ["cells": [["blocks": [["type": "paragraph", "inlines": [["span": ["text": "Head", "styles": []]]]]],
                        "isHeader": true, "columnSpan": 2]]],
            ["cells": [["blocks": []], ["blocks": [["type": "divider"]]]]],
        ]],
        ["type": "callout", "kind": "incorrect", "blocks": [
            ["type": "list", "style": "decimal", "start": 3, "items": [[["type": "divider"]]]],
        ]],
    ]]
    let created = try await createLesson(api, token: token, type: type, title: title, lesson: lesson,
                                         document: document, key: "document-valid")
    #expect(created.status == 201)
    let representation = try APIJSON.decoder.decode(APIItem.self, from: created.body)
    #expect(representation.fields.map(\.value.type) == ["text", "document"])
    let expected = try JSONDecoder().decode(RichDocument.self, from: JSONSerialization.data(withJSONObject: document))
    #expect(representation.fields[1].value.document == expected)
    let persisted = try await store.itemRecord(id: try #require(UUID(uuidString: representation.id)))
    #expect(persisted.item.value(for: lesson.id) == .document(expected))
    guard case let .paragraph(inlines, _) = expected.blocks[1], case let .span(reading) = inlines[0] else {
        Issue.record("Expected a paragraph"); return
    }
    #expect(reading.ruby?.visibility == .onDemand)
}

@Test func documentValidationErrorsPointIntoTheDocument() async throws {
    let (api, store) = try await makeAPIAndStore()
    let token = try await pair(api, scopes: ["library.read", "items.write"])
    let (type, title, lesson) = lessonType()
    _ = try await store.createItemType(type)
    let cases: [(Any, String, String)] = [
        (["blocks": [["type": "heading", "level": 5, "inlines": []]]],
         "/fields/1/value/document/blocks/0/level", "invalid"),
        (["blocks": [["type": "table", "rows": [["cells": [["blocks": [], "rowSpan": 3]]]]]]],
         "/fields/1/value/document/blocks/0/rows/0/cells/0/rowSpan", "invalid"),
        (["blocks": [["type": "paragraph", "inlines": [["span": ["text": "x", "styles": [], "link": "neoanki://deck/1"]]]]]],
         "/fields/1/value/document/blocks/0/inlines/0/span/link", "invalid"),
        (["blocks": [["type": "divider", "extra": true]]],
         "/fields/1/value/document/blocks/0/extra", "unknown_member"),
        (["blocks": [["type": "paragraph", "inlines": [["span": ["text": "x", "styles": [], "ruby": ["reading": "y", "mode": 1]]]]]]],
         "/fields/1/value/document/blocks/0/inlines/0/span/ruby/mode", "unknown_member"),
        (["blocks": [["type": "poem"]]], "/fields/1/value/document/blocks/0/type", "invalid"),
        (["blocks": [], "title": "x"], "/fields/1/value/document/title", "unknown_member"),
    ]
    for (index, (document, pointer, code)) in cases.enumerated() {
        let response = try await createLesson(api, token: token, type: type, title: title, lesson: lesson,
                                              document: document, key: "document-invalid-\(index)")
        #expect(response.status == 422, "\(pointer)")
        let error = try firstError(response)
        #expect(error?["pointer"] as? String == pointer)
        #expect(error?["code"] as? String == code, "\(pointer)")
    }
    #expect(try await store.listItems().isEmpty)
}

@Test func openAPIDescribesDocumentsReadingsAndCaptions() throws {
    let document = try #require(try JSONSerialization.jsonObject(with: APIOpenAPI.document) as? [String: Any])
    let schemas = try #require((document["components"] as? [String: Any])?["schemas"] as? [String: Any])
    for name in ["RichDocument", "DocumentBlock", "DocumentInline", "DocumentTableRow", "DocumentTableCell",
                 "DocumentMediaReference"] {
        #expect(schemas[name] != nil, "\(name)")
    }
    let blockTypes = try #require((schemas["DocumentBlock"] as? [String: Any])?["oneOf"] as? [[String: Any]]).compactMap {
        (($0["properties"] as? [String: Any])?["type"] as? [String: Any])?["const"] as? String
    }
    #expect(Set(blockTypes) == ["paragraph", "heading", "list", "table", "callout", "example", "media", "collapsible", "divider"])
    let contentTypes = try #require((schemas["ContentValue"] as? [String: Any])?["oneOf"] as? [[String: Any]]).compactMap {
        (($0["properties"] as? [String: Any])?["type"] as? [String: Any])?["const"] as? String
    }
    #expect(contentTypes.contains("document"))
    let fieldTypes = ((((schemas["FieldDefinition"] as? [String: Any])?["properties"] as? [String: Any])?["type"]
        as? [String: Any])?["enum"] as? [String]) ?? []
    #expect(fieldTypes.contains("document"))
    let presentation = (schemas["Presentation"] as? [String: Any])?["properties"] as? [String: Any]
    #expect(presentation?["showsLabel"] != nil)
    let ruby = (((schemas["RichSpan"] as? [String: Any])?["properties"] as? [String: Any])?["ruby"] as? [String: Any])?["properties"] as? [String: Any]
    #expect(ruby?["visibility"] != nil)
}

@Test func apiPresentationCarriesCaptionsOnlyWhenShown() throws {
    let shown = APIPresentation(Presentation(showsLabel: true))
    #expect(shown.showsLabel == true)
    #expect(try shown.domain(pointer: "") == Presentation(showsLabel: true))
    let hidden = APIPresentation(Presentation())
    #expect(hidden.showsLabel == nil)
    #expect(!String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self).contains("showsLabel"))
}

import Foundation

/// A concrete piece of knowledge: values for the fields of its `ItemType`.
/// An item holds content once; cards are generated from it per template, so
/// editing the item updates every card that draws from it.
public struct Item: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var itemTypeID: UUID
    public var fields: [FieldValue]
    public var tags: [String]
    public var deckID: UUID?
    /// Where the content came from. Absent for items authored from scratch.
    /// Ordinary edits that pass `nil` keep the stored source; clearing it is
    /// an explicit operation (`ItemStore.setItemSource`).
    public var source: ItemSource?

    public init(
        id: UUID = UUID(),
        itemTypeID: UUID,
        fields: [FieldValue],
        tags: [String] = [],
        deckID: UUID? = nil,
        source: ItemSource? = nil
    ) {
        self.id = id
        self.itemTypeID = itemTypeID
        self.fields = fields
        self.tags = tags
        self.deckID = deckID
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case id, itemTypeID, fields, tags, deckID, source
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        itemTypeID = try container.decode(UUID.self, forKey: .itemTypeID)
        fields = try container.decode([FieldValue].self, forKey: .fields)
        tags = try container.decode([String].self, forKey: .tags)
        deckID = try container.decodeIfPresent(UUID.self, forKey: .deckID)
        source = try container.decodeIfPresent(ItemSource.self, forKey: .source)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(itemTypeID, forKey: .itemTypeID)
        try container.encode(fields, forKey: .fields)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(deckID, forKey: .deckID)
        try container.encodeIfPresent(source, forKey: .source)
    }

    public func value(for fieldID: UUID) -> ContentValue? {
        fields.first { $0.fieldID == fieldID }?.value
    }

    public func isFieldEmpty(_ fieldID: UUID) -> Bool {
        value(for: fieldID)?.isEmpty ?? true
    }

    /// Whether a caller's expected snapshot still describes this stored item.
    /// Snapshots that omit the source (older clients, field-only editors)
    /// match regardless of the stored source, as ordinary edits keep it.
    func matchesExpectedSnapshot(_ expected: Item) -> Bool {
        guard expected.source == nil else { return self == expected }
        var stored = self
        stored.source = nil
        return stored == expected
    }
}

/// One field's content on an item. Stored as an array (not a dictionary) so it
/// serializes to clean, stable JSON keyed by the field's UUID.
public struct FieldValue: Codable, Equatable, Sendable {
    public var fieldID: UUID
    public var value: ContentValue

    public init(fieldID: UUID, value: ContentValue) {
        self.fieldID = fieldID
        self.value = value
    }
}

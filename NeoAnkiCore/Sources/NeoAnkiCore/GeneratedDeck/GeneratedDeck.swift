import CryptoKit
import Foundation

/// Bounds for generated content. Records are measured in their canonical
/// encoding, which is also the input of the prepared deck's content hash.
public struct GeneratedDeckLimits: Sendable, Equatable {
    public var maximumRecordBytes: Int
    public var maximumTotalBytes: Int
    public var portable: PortableDeckLimits

    public init(
        maximumRecordBytes: Int = 1_048_576,
        maximumTotalBytes: Int = 64_000_000,
        portable: PortableDeckLimits = .default
    ) {
        self.maximumRecordBytes = max(0, maximumRecordBytes)
        self.maximumTotalBytes = max(0, maximumTotalBytes)
        self.portable = portable
    }

    public static let `default` = GeneratedDeckLimits()
}

public struct GeneratedDeckError: Error, Sendable, Equatable, LocalizedError {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { "\(code): \(message)" }
}

/// A root deck of text-field item types created in app by a deck builder or a
/// fixture. It is compiled straight into library records; no file is written.
public struct GeneratedDeckDraft: Sendable, Encodable {
    public struct Field: Encodable, Sendable {
        public let id: String
        public let name: String
        public let required: Bool
        public init(id: String, name: String, required: Bool = true) {
            self.id = id; self.name = name; self.required = required
        }
    }

    public struct Component: Encodable, Sendable {
        public let region: ComponentRegion
        public let purpose: ComponentPurpose
        public let field: String
        public let reveal: RevealMode
        public init(region: ComponentRegion, purpose: ComponentPurpose, field: String,
                    reveal: RevealMode = .always) {
            self.region = region; self.purpose = purpose; self.field = field; self.reveal = reveal
        }
    }

    public struct CardTemplate: Encodable, Sendable {
        public let name: String
        public let layout: CardLayoutID
        public let components: [Component]
        public let interaction: Interaction
        public let skill: Skill
        public let fitStudyArea: Bool
        public init(name: String, layout: CardLayoutID, components: [Component],
                    interaction: Interaction, skill: Skill, fitStudyArea: Bool = false) {
            self.name = name; self.layout = layout; self.components = components
            self.interaction = interaction; self.skill = skill; self.fitStudyArea = fitStudyArea
        }
    }

    public struct Definition: Encodable, Sendable {
        public let id: String
        public let name: String
        public let fields: [Field]
        public let templates: [CardTemplate]
        public init(id: String, name: String, fields: [Field], templates: [CardTemplate]) {
            self.id = id; self.name = name; self.fields = fields; self.templates = templates
        }

        /// Two required text fields studied with one reveal-to-recall card.
        public static func recall(id: String, name: String, prompt: Field, answer: Field,
                                  templateName: String = "Recall") -> Definition {
            Definition(id: id, name: name, fields: [prompt, answer], templates: [CardTemplate(
                name: templateName, layout: .focus,
                components: [
                    Component(region: .primary, purpose: .question, field: prompt.id),
                    Component(region: .secondary, purpose: .expectedAnswer, field: answer.id,
                              reveal: .hiddenUntilAnswer),
                ],
                interaction: .reveal, skill: Skill(input: .text, output: .text, operation: .recall)
            )])
        }
    }

    public struct TextItem: Encodable, Sendable {
        /// The definition identifier; `nil` selects the first definition.
        public let type: String?
        public let fields: [String: String]
        public let tags: [String]
        public init(type: String? = nil, fields: [String: String], tags: [String] = []) {
            self.type = type; self.fields = fields; self.tags = tags
        }
    }

    public let key: String
    public let title: String
    /// Item types included by the root deck, in deck policy order.
    public let definitions: [Definition]
    public let defaultType: String?
    public let items: [TextItem]

    public init(key: String, title: String, definitions: [Definition], defaultType: String?,
                items: [TextItem]) {
        self.key = key; self.title = title; self.definitions = definitions
        self.defaultType = defaultType; self.items = items
    }

    public init(key: String, title: String, definition: Definition, items: [TextItem]) {
        self.init(key: key, title: title, definitions: [definition], defaultType: definition.id, items: items)
    }

    public var definition: Definition { definitions[0] }

    /// One canonical record at a time keeps validation bounded and gives a
    /// stable identity for retrying the same creation.
    fileprivate func writeRecords(_ emit: (Data) throws -> Void) throws {
        struct Root: Encodable { let key: String; let title: String; let defaultType: String? }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        func line<T: Encodable>(_ value: T) throws {
            try Task.checkCancellation()
            var data = try encoder.encode(value)
            data.append(0x0a)
            try emit(data)
        }
        try line(Root(key: key, title: title, defaultType: defaultType))
        for definition in definitions { try line(definition) }
        for item in items { try line(item) }
    }
}

/// Compiler-validated, immutable native input. Construction is confined to
/// `GeneratedDeck.prepare`; callers cannot create an unchecked package.
public struct PreparedGeneratedDeck: Sendable {
    let package: GeneratedDeckPackage
    let limits: GeneratedDeckLimits
    public let draft: GeneratedDeckDraft
    public let contentHash: String
    public var itemCount: Int { package.items.count }
}

struct GeneratedDeckPackage: Sendable {
    let rootDeck: Deck
    let itemTypes: [ItemType]
    let items: [Item]
    let itemTypePolicies: [DeckItemTypePolicyEntry]
}

public enum GeneratedDeck {
    public static func prepare(
        _ draft: GeneratedDeckDraft,
        limits: GeneratedDeckLimits = .default
    ) throws -> PreparedGeneratedDeck {
        var total = 0
        var digest = SHA256()
        try draft.writeRecords { data in
            guard data.count - 1 <= limits.maximumRecordBytes else {
                throw failure("GD001", "A generated record exceeds the configured size limit.")
            }
            total += data.count
            guard total <= limits.maximumTotalBytes else {
                throw failure("GD002", "The generated deck exceeds the configured total size limit.")
            }
            digest.update(data: data)
        }
        let package = try compile(draft, limits: limits.portable)
        return PreparedGeneratedDeck(
            package: package,
            limits: limits,
            draft: draft,
            contentHash: digest.finalize().map { String(format: "%02x", $0) }.joined()
        )
    }

    /// Creates the generated root deck, under `parentDeckID` when supplied, in
    /// one transaction. Each call allocates fresh deck and item identities.
    public static func importPrepared(
        _ prepared: PreparedGeneratedDeck,
        into store: ItemStore,
        parentDeckID: UUID?,
        now: Date = .now
    ) async throws -> PortableDeckImportResult {
        try await store.importGeneratedDeck(
            prepared.package,
            limits: prepared.limits.portable,
            now: now,
            parentDeckID: parentDeckID
        )
    }

    private static func compile(
        _ draft: GeneratedDeckDraft,
        limits: PortableDeckLimits
    ) throws -> GeneratedDeckPackage {
        try requireIdentifier(draft.key)
        try requireName(draft.title)
        guard limits.maximumDecks >= 1 else {
            throw failure("GD010", "The generated deck exceeds the deck limit.")
        }
        guard !draft.definitions.isEmpty, draft.definitions.count <= limits.maximumItemTypes else {
            throw failure("GD011", "The generated deck needs between one and \(limits.maximumItemTypes) item types.")
        }
        guard draft.items.count <= limits.maximumItems else {
            throw failure("GD012", "The generated deck contains too many items.")
        }

        var compiled: [String: (type: ItemType, fields: CompiledFields)] = [:]
        for definition in draft.definitions {
            try requireIdentifier(definition.id)
            guard compiled[definition.id] == nil else {
                throw failure("GD013", "Item type identifier \"\(definition.id)\" is duplicated.")
            }
            compiled[definition.id] = try compileType(definition, limits: limits)
        }
        if let defaultType = draft.defaultType, compiled[defaultType] == nil {
            throw failure("GD014", "The default item type \"\(defaultType)\" is not declared.")
        }

        let rootDeck = Deck(id: UUID(), name: draft.title, parentID: nil)
        let items = try draft.items.map { record -> Item in
            let typeKey = record.type ?? draft.definitions[0].id
            guard let (type, fields) = compiled[typeKey] else {
                throw failure("GD020", "Item references unknown type \"\(typeKey)\".")
            }
            if let unknown = Set(record.fields.keys).subtracting(fields.keys).sorted().first {
                throw failure("GD021", "Item contains unknown field \"\(unknown)\".")
            }
            let values = try zip(fields.keys, fields.definitions).map { key, definition -> FieldValue in
                let value: ContentValue
                if let text = record.fields[key] {
                    guard text.utf8.count <= 256 * 1_024 else {
                        throw failure("GD022", "A text value exceeds the 256 KiB limit.")
                    }
                    value = .text(text, lang: nil)
                } else {
                    value = .empty
                }
                if definition.isRequired, value.isEmpty {
                    throw failure("GD023", "Required field \"\(key)\" is empty.")
                }
                return FieldValue(fieldID: definition.id, value: value)
            }
            guard record.tags.count <= limits.maximumTagsPerItem,
                  record.tags.allSatisfy({
                      !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1_024
                  }) else {
                throw failure("GD024", "Item tags are empty, too long, or too numerous.")
            }
            return Item(itemTypeID: type.id, fields: values, tags: record.tags, deckID: rootDeck.id)
        }

        let itemTypes = draft.definitions.map { compiled[$0.id]!.type }
        let policies = draft.definitions.enumerated().map { ordinal, definition in
            DeckItemTypePolicyEntry(
                deckID: rootDeck.id,
                itemTypeID: compiled[definition.id]!.type.id,
                ordinal: ordinal,
                isDefault: draft.defaultType == definition.id
            )
        }
        return GeneratedDeckPackage(rootDeck: rootDeck, itemTypes: itemTypes, items: items,
                                    itemTypePolicies: policies)
    }

    private static func compileType(
        _ definition: GeneratedDeckDraft.Definition,
        limits: PortableDeckLimits
    ) throws -> (type: ItemType, fields: CompiledFields) {
        try requireName(definition.name)
        guard definition.fields.count <= limits.maximumFieldsPerType,
              definition.templates.count <= limits.maximumTemplatesPerType else {
            throw failure("GD030", "Item type \"\(definition.id)\" exceeds field or template limits.")
        }
        var fieldsByKey: [String: FieldDef] = [:]
        let fields = try definition.fields.map { field -> FieldDef in
            try requireIdentifier(field.id)
            try requireName(field.name)
            guard fieldsByKey[field.id] == nil else {
                throw failure("GD031", "Field identifier \"\(field.id)\" is duplicated.")
            }
            let compiled = FieldDef(name: field.name, type: .text, isRequired: field.required)
            fieldsByKey[field.id] = compiled
            return compiled
        }
        let templates = try definition.templates.map { template -> Template in
            try requireName(template.name)
            guard template.components.count <= 512 else {
                throw failure("GD032", "A template exceeds the component limit.")
            }
            return Template(
                name: template.name,
                layout: template.layout,
                components: try template.components.map { component in
                    guard let field = fieldsByKey[component.field] else {
                        throw failure("GD033", "Template references unknown field \"\(component.field)\".")
                    }
                    return TemplateComponent(
                        region: component.region,
                        purpose: component.purpose,
                        source: .field(field.id),
                        presentation: Presentation(reveal: component.reveal, media: .default)
                    )
                },
                interaction: template.interaction,
                skill: template.skill,
                generateWhen: nil,
                fitStudyArea: template.fitStudyArea,
                cardCreation: nil,
                responseOverride: nil
            )
        }
        let itemType = ItemType(name: definition.name, fields: fields, templates: templates)
        do {
            try ItemTypeValidation.validate(itemType)
        } catch {
            throw failure("GD034", "Invalid item type \"\(definition.id)\": \(error.localizedDescription)")
        }
        return (itemType, CompiledFields(keys: definition.fields.map(\.id), definitions: fields))
    }

    private static func requireIdentifier(_ value: String) throws {
        guard let first = value.utf8.first,
              (first >= 65 && first <= 90) || (first >= 97 && first <= 122),
              value.utf8.count <= 64,
              value.utf8.dropFirst().allSatisfy({
                  ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122)
                      || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95
              }) else {
            throw failure("GD003", "Identifier \"\(value)\" must match [A-Za-z][A-Za-z0-9_-]{0,63}.")
        }
    }

    private static func requireName(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 1_024 else {
            throw failure("GD004", "Names must be non-empty and at most 1024 bytes.")
        }
    }
}

/// Draft field keys paired, in declaration order, with their compiled fields.
private struct CompiledFields {
    let keys: [String]
    let definitions: [FieldDef]
}

private func failure(_ code: String, _ message: String) -> GeneratedDeckError {
    GeneratedDeckError(code: code, message: message)
}

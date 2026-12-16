import CryptoKit
import Foundation

/// UUID-independent, ordered representation of an item type for portable-deck
/// identity. Names are preserved verbatim because they are part of the schema.
public struct CanonicalItemType: Codable, Equatable, Sendable {
    public let name: String
    public let fields: [CanonicalField]
    public let templates: [CanonicalTemplate]
    public let lists: [CanonicalList]?

    public init(name: String, fields: [CanonicalField], templates: [CanonicalTemplate], lists: [CanonicalList]? = nil) {
        self.name = name
        self.fields = fields
        self.templates = templates
        self.lists = lists
    }
}

public struct CanonicalField: Codable, Equatable, Sendable {
    public let name: String
    public let type: FieldType
    public let isRequired: Bool

    public init(name: String, type: FieldType, isRequired: Bool) {
        self.name = name
        self.type = type
        self.isRequired = isRequired
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case type = "kind"
        case isRequired = "required"
    }
}

public struct CanonicalList: Codable, Equatable, Sendable {
    public let name: String
    public let columns: [CanonicalField]
    public let sharedRows: [[String?]]?
}

public struct CanonicalCardCreation: Codable, Equatable, Sendable {
    public let lists: [Int]
    public let checkedColumns: [Int]
    public let startSuspended: Bool
    /// Present only when set, so schemas without practice progression keep
    /// their earlier digests.
    public var progression: CanonicalPracticeProgression? = nil
    public var newCardsFromOneItem: ItemIntroductionLimit? = nil
}

/// Practice progression with list ordinals in place of list UUIDs.
public struct CanonicalPracticeProgression: Codable, Equatable, Sendable {
    public let list: Int
    /// Sorted, because membership rather than order is meaningful.
    public let sharedProgressLists: [Int]
    public let cleanAttempt: String?
}

public struct CanonicalTemplate: Codable, Equatable, Sendable {
    public let name: String
    public let layout: CardLayoutID
    public let components: [CanonicalComponent]
    public let interaction: Interaction
    public let skill: Skill
    public let generateWhen: CanonicalSlotCondition?
    public let fitStudyArea: Bool
    public let cardCreation: CanonicalCardCreation?
    public let responseOverride: ResponseMode?

    public init(
        name: String,
        layout: CardLayoutID,
        components: [CanonicalComponent],
        interaction: Interaction,
        skill: Skill,
        generateWhen: CanonicalSlotCondition?,
        fitStudyArea: Bool = false,
        cardCreation: CanonicalCardCreation? = nil,
        responseOverride: ResponseMode? = nil
    ) {
        self.name = name
        self.layout = layout
        self.components = components
        self.interaction = interaction
        self.skill = skill
        self.generateWhen = generateWhen
        self.fitStudyArea = fitStudyArea
        self.cardCreation = cardCreation
        self.responseOverride = responseOverride
    }
}

public struct CanonicalComponent: Codable, Equatable, Sendable {
    public let region: ComponentRegion
    public let purpose: ComponentPurpose
    public let source: CanonicalSlotSource
    public let presentation: Presentation

    public init(
        region: ComponentRegion,
        purpose: ComponentPurpose,
        source: CanonicalSlotSource,
        presentation: Presentation
    ) {
        self.region = region
        self.purpose = purpose
        self.source = source
        self.presentation = presentation
    }
}

public struct CanonicalSide: Codable, Equatable, Sendable {
    public let slots: [CanonicalSlot]

    public init(slots: [CanonicalSlot]) {
        self.slots = slots
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        slots = try container.decode([CanonicalSlot].self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(slots)
    }
}

public struct CanonicalSlot: Codable, Equatable, Sendable {
    public let source: CanonicalSlotSource
    public let presentation: Presentation

    public init(source: CanonicalSlotSource, presentation: Presentation) {
        self.source = source
        self.presentation = presentation
    }
}

public enum CanonicalSlotSource: Codable, Equatable, Sendable {
    case field(ordinal: Int)
    case literal(String)

    private enum CodingKeys: String, CodingKey {
        case field
        case literal
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let ordinal = try container.decodeIfPresent(Int.self, forKey: .field) {
            self = .field(ordinal: ordinal)
        } else {
            self = .literal(try container.decode(String.self, forKey: .literal))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .field(ordinal):
            try container.encode(ordinal, forKey: .field)
        case let .literal(value):
            try container.encode(value, forKey: .literal)
        }
    }
}

public indirect enum CanonicalSlotCondition: Codable, Equatable, Sendable {
    case fieldNotEmpty(ordinal: Int)
    case fieldEmpty(ordinal: Int)
    case all([CanonicalSlotCondition])
    case any([CanonicalSlotCondition])

    private enum CodingKeys: String, CodingKey {
        case fieldNotEmpty
        case fieldEmpty
        case all
        case any
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let ordinal = try container.decodeIfPresent(Int.self, forKey: .fieldNotEmpty) {
            self = .fieldNotEmpty(ordinal: ordinal)
        } else if let ordinal = try container.decodeIfPresent(Int.self, forKey: .fieldEmpty) {
            self = .fieldEmpty(ordinal: ordinal)
        } else if let conditions = try container.decodeIfPresent([Self].self, forKey: .all) {
            self = .all(conditions)
        } else {
            self = .any(try container.decode([Self].self, forKey: .any))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .fieldNotEmpty(ordinal):
            try container.encode(ordinal, forKey: .fieldNotEmpty)
        case let .fieldEmpty(ordinal):
            try container.encode(ordinal, forKey: .fieldEmpty)
        case let .all(conditions):
            try container.encode(conditions, forKey: .all)
        case let .any(conditions):
            try container.encode(conditions, forKey: .any)
        }
    }
}

public enum PortableItemTypeIdentityError: Error, Equatable, Sendable {
    case duplicateFieldID(UUID)
    case unknownFieldReference(UUID)
}

/// Builds and hashes the canonical item-type schema used by Portable Deck
/// Format v1. SHA-256 here is an integrity/identity digest, not authentication.
public enum PortableItemTypeIdentity {
    public static func canonicalRepresentation(
        of itemType: ItemType
    ) throws -> CanonicalItemType {
        var ordinals: [UUID: Int] = [:]
        for (ordinal, field) in (itemType.fields + itemType.lists.flatMap(\.columns)).enumerated() {
            guard ordinals.updateValue(ordinal, forKey: field.id) == nil else {
                throw PortableItemTypeIdentityError.duplicateFieldID(field.id)
            }
        }

        let listOrdinals = Dictionary(uniqueKeysWithValues: itemType.lists.enumerated().map { ($0.element.id, $0.offset) })
        return CanonicalItemType(
            name: normalized(itemType.name),
            fields: itemType.fields.map {
                CanonicalField(
                    name: normalized($0.name),
                    type: $0.type,
                    isRequired: $0.isRequired
                )
            },
            templates: try itemType.templates.map { template in
                CanonicalTemplate(
                    name: normalized(template.name),
                    layout: template.layout,
                    components: try template.components.map { component in
                        CanonicalComponent(
                            region: component.region,
                            purpose: component.purpose,
                            source: try canonicalSource(component.source, ordinals: ordinals),
                            presentation: component.presentation
                        )
                    },
                    interaction: template.interaction,
                    skill: template.skill,
                    generateWhen: try template.generateWhen.map {
                        try canonicalCondition($0, ordinals: ordinals)
                    },
                    fitStudyArea: template.fitStudyArea,
                    cardCreation: try template.cardCreation.map { creation in
                        CanonicalCardCreation(
                            lists: try creation.listIDs.map { try ordinal(for: $0, in: listOrdinals) },
                            checkedColumns: try (creation.checkedFieldIDs ?? []).map { try ordinal(for: $0, in: ordinals) }.sorted(),
                            startSuspended: creation.startSuspended,
                            progression: try creation.progression.map { progression in
                                CanonicalPracticeProgression(
                                    list: try ordinal(for: progression.listID, in: listOrdinals),
                                    sharedProgressLists: try progression.sharedProgressListIDs
                                        .map { try ordinal(for: $0, in: listOrdinals) }.sorted(),
                                    cleanAttempt: progression.cleanAttempt.map(normalized)
                                )
                            },
                            newCardsFromOneItem: creation.introductionLimit == .onePerStudyDay
                                ? nil : creation.introductionLimit
                        )
                    },
                    responseOverride: template.responseOverride
                )
            },
            lists: itemType.lists.isEmpty ? nil : try itemType.lists.map { list in
                CanonicalList(
                    name: normalized(list.name),
                    columns: list.columns.map { CanonicalField(name: normalized($0.name), type: $0.type, isRequired: $0.isRequired) },
                    sharedRows: try list.sharedRows?.map { row in
                        try list.columns.map { column in
                            try row.values.first { $0.fieldID == column.id }.map { try PortableJSON.encodeContent($0.value) }
                        }
                    }
                )
            }
        )
    }

    /// Deterministic JSON with sorted object keys. Arrays retain schema order,
    /// and the canonical model contains no dictionaries.
    public static func canonicalData(of itemType: ItemType) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(canonicalRepresentation(of: itemType))
    }

    public static func schemaDigest(of itemType: ItemType) throws -> String {
        SHA256.hash(data: try canonicalData(of: itemType))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The prompt and answer sides a template stored before format 5.
    public struct StoredTemplateSides: Sendable, Equatable {
        public let prompt: Side
        public let answer: Side

        public init(prompt: Side, answer: Side) {
            self.prompt = prompt
            self.answer = answer
        }
    }

    /// Before format 5 (adaptive compositions), templates were canonicalized
    /// as prompt and answer sides without a layout.
    private struct CanonicalTemplateV1: Encodable {
        let name: String
        let prompt: CanonicalSide
        let answer: CanonicalSide
        let interaction: Interaction
        let skill: Skill
        let generateWhen: CanonicalSlotCondition?
    }

    /// Formats 5 through 7 canonicalized compositions, but had no
    /// `fitStudyArea`, card creation, response override, or lists.
    private struct CanonicalTemplateV5: Encodable {
        let name: String
        let layout: CardLayoutID
        let components: [CanonicalComponent]
        let interaction: Interaction
        let skill: Skill
        let generateWhen: CanonicalSlotCondition?
    }

    private struct LegacyCanonicalItemType<Template: Encodable>: Encodable {
        let name: String
        let fields: [CanonicalField]
        let templates: [Template]
    }

    /// The digest an exporter of `formatVersion` wrote for `itemType`, when
    /// that exporter canonicalized schemas differently from this one.
    ///
    /// Format 8 added `fitStudyArea` to the canonical template, which changed
    /// the digest of every earlier schema. Returns nil for format 8 and later,
    /// whose digest is `schemaDigest(of:)`. A schema using anything an earlier
    /// format could not express has no legacy digest, so it cannot verify.
    public static func legacySchemaDigest(
        of itemType: ItemType,
        formatVersion: Int,
        storedSides: [StoredTemplateSides]? = nil
    ) throws -> String? {
        guard formatVersion < 8 else { return nil }
        guard itemType.lists.isEmpty, itemType.templates.allSatisfy({
            !$0.fitStudyArea && $0.cardCreation == nil && $0.responseOverride == nil
        }) else {
            return ""
        }
        let current = try canonicalRepresentation(of: itemType)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data
        if formatVersion < 5 {
            guard let storedSides, storedSides.count == itemType.templates.count else { return "" }
            var ordinals: [UUID: Int] = [:]
            for (ordinal, field) in itemType.fields.enumerated() { ordinals[field.id] = ordinal }
            let templates = try zip(current.templates, storedSides).map { template, sides in
                CanonicalTemplateV1(
                    name: template.name,
                    prompt: try canonicalSide(sides.prompt, ordinals: ordinals),
                    answer: try canonicalSide(sides.answer, ordinals: ordinals),
                    interaction: template.interaction,
                    skill: template.skill,
                    generateWhen: template.generateWhen
                )
            }
            data = try encoder.encode(LegacyCanonicalItemType(name: current.name, fields: current.fields, templates: templates))
        } else {
            let templates = current.templates.map {
                CanonicalTemplateV5(name: $0.name, layout: $0.layout, components: $0.components,
                                    interaction: $0.interaction, skill: $0.skill, generateWhen: $0.generateWhen)
            }
            data = try encoder.encode(LegacyCanonicalItemType(name: current.name, fields: current.fields, templates: templates))
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func canonicalSide(
        _ side: Side,
        ordinals: [UUID: Int]
    ) throws -> CanonicalSide {
        try CanonicalSide(slots: side.slots.map { slot in
            let source: CanonicalSlotSource
            switch slot.source {
            case let .field(id):
                source = .field(ordinal: try ordinal(for: id, in: ordinals))
            case let .literal(value):
                source = .literal(normalized(value))
            }
            return CanonicalSlot(source: source, presentation: slot.presentation)
        })
    }

    private static func canonicalSource(
        _ source: SlotSource,
        ordinals: [UUID: Int]
    ) throws -> CanonicalSlotSource {
        switch source {
        case let .field(id):
            .field(ordinal: try ordinal(for: id, in: ordinals))
        case let .literal(value):
            .literal(normalized(value))
        }
    }

    private static func canonicalCondition(
        _ condition: SlotCondition,
        ordinals: [UUID: Int]
    ) throws -> CanonicalSlotCondition {
        switch condition {
        case let .fieldNotEmpty(id):
            return .fieldNotEmpty(ordinal: try ordinal(for: id, in: ordinals))
        case let .fieldEmpty(id):
            return .fieldEmpty(ordinal: try ordinal(for: id, in: ordinals))
        case let .all(conditions):
            return .all(try conditions.map { try canonicalCondition($0, ordinals: ordinals) })
        case let .any(conditions):
            return .any(try conditions.map { try canonicalCondition($0, ordinals: ordinals) })
        }
    }

    private static func ordinal(for id: UUID, in ordinals: [UUID: Int]) throws -> Int {
        guard let ordinal = ordinals[id] else {
            throw PortableItemTypeIdentityError.unknownFieldReference(id)
        }
        return ordinal
    }

    private static func normalized(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
    }
}

public extension ItemType {
    func portableSchemaDigest() throws -> String {
        try PortableItemTypeIdentity.schemaDigest(of: self)
    }
}

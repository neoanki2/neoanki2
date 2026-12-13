import Foundation
import NeoAnkiCore

public struct PoemSequenceMismatch: Sendable, Equatable, Identifiable {
    public let itemID: UUID
    public let expectedPrompt: String
    public let actualPrompt: String

    public var id: UUID { itemID }
}

public struct PoemDeckSnapshot: Sendable, Equatable {
    public let openingRecord: PoemDeckItemRecord?
    /// Continuation records only; the opening answer is not a transition.
    public let orderedRecords: [PoemDeckItemRecord]
    public let sourceText: String
    public let mismatches: [PoemSequenceMismatch]
}

public struct PoemDeckReconciliationChange: Sendable, Equatable, Identifiable {
    public let itemID: UUID
    public let oldPrompt: String
    public let newPrompt: String
    public let oldAnswer: String
    public let newAnswer: String
    public let addsStanzaBreak: Bool
    public let removesStanzaBreak: Bool

    public var id: UUID { itemID }
}

public struct PoemDeckReconciliationPreview: Sendable, Equatable {
    public let poem: ParsedPoem
    public let originalItemType: ItemType
    public let updatedItemType: ItemType
    public let replacements: [Item]
    public let changes: [PoemDeckReconciliationChange]
    public let repairedMismatchCount: Int
    public let operations: [ItemBulkOperation]
    public let order: OrderedDeckItemReconciliation?
    public let openingCard: Item?
    public let retiredOpeningCard: Item?
    public let addedCount: Int
    public let retiredCount: Int

    public var changesItemType: Bool { originalItemType != updatedItemType }
    public var hasChanges: Bool { changesItemType || !operations.isEmpty }
}

public enum PoemDeckReconciler {
    public static let stanzaBreakFieldName = "Stanza Break"

    public static func snapshot(records: [PoemDeckItemRecord]) throws -> PoemDeckSnapshot {
        let sequence = try PoemSequenceResolver.resolve(records: records)
        let sourceLines = sequence.sourceLines
        let ordered = sequence.orderedRecords
        let itemType = ordered[0].itemType
        let front = try PoemText.requiredTextField(named: "Front", in: itemType)
        var sourceParts: [String] = []
        for index in sourceLines.indices {
            if index > 0, sequence.startsStanza[index - 1] {
                sourceParts.append("")
            }
            sourceParts.append(sourceLines[index])
        }
        let sourceText = sourceParts.joined(separator: "\n")
        let expectedPrompts = PoemPromptPlanner.prompts(for: PoemDeckGenerator.parse(sourceText))
        let mismatches = try ordered.enumerated().compactMap { index, candidate -> PoemSequenceMismatch? in
            let expected = expectedPrompts[index]
            let actual = try PoemText.text(candidate.item.value(for: front.id), fieldName: front.name)
            guard PoemText.normalizeMultiline(actual) != PoemText.normalizeMultiline(expected) else { return nil }
            return .init(itemID: candidate.item.id, expectedPrompt: expected, actualPrompt: actual)
        }
        return PoemDeckSnapshot(
            openingRecord: sequence.openingRecord,
            orderedRecords: ordered,
            sourceText: sourceText,
            mismatches: mismatches
        )
    }

    public static func preview(
        sourceText: String,
        records: [PoemDeckItemRecord],
        title: String? = nil,
        deckID: UUID? = nil
    ) throws -> PoemDeckReconciliationPreview {
        let snapshot = try snapshot(records: records)
        let poem = PoemDeckGenerator.parse(sourceText)
        let proposedLines = poem.lines
        let existingLineCount = snapshot.orderedRecords.count + 1
        guard proposedLines.count == existingLineCount else {
            throw PoemDeckReconciliationError.lineCountChanged(
                existing: existingLineCount,
                proposed: proposedLines.count
            )
        }

        let originalType = snapshot.orderedRecords[0].itemType
        // Legacy stanza components remain in the schema so learned card identities
        // survive reconciliation. An empty marker value is not rendered.
        let updatedType = originalType
        let front = try PoemText.requiredTextField(named: "Front", in: updatedType)
        let back = try PoemText.requiredTextField(named: "Back", in: updatedType)
        let marker = PoemText.field(named: stanzaBreakFieldName, in: updatedType)
        let plannedPrompts = PoemPromptPlanner.prompts(for: poem)

        var replacements: [Item] = []
        var changes: [PoemDeckReconciliationChange] = []
        for (index, record) in snapshot.orderedRecords.enumerated() {
            let answerIndex = index + 1
            let newPrompt = plannedPrompts[index]
            let stanzaStarts = proposedLines[answerIndex].startsStanza
            let newAnswer = (stanzaStarts ? "\n" : "") + proposedLines[answerIndex].text
            let needsStanzaSpacing = proposedLines[answerIndex].startsStanza
            let oldPrompt = try PoemText.text(record.item.value(for: front.id), fieldName: front.name)
            let oldAnswer = try PoemText.text(record.item.value(for: back.id), fieldName: back.name)
            let hadLegacyMarker = try marker.map {
                !(try PoemText.text(
                    record.item.value(for: $0.id),
                    fieldName: $0.name,
                    permitsMissing: true
                )).isEmpty
            } ?? false
            let hadStanzaBreak = hadLegacyMarker || oldAnswer.hasPrefix("\n")

            var replacement = record.item
            replacement.setText(newPrompt, for: front)
            replacement.setText(newAnswer, for: back)
            if let marker {
                replacement.setText("", for: marker)
            }
            replacements.append(replacement)

            if oldPrompt != newPrompt || oldAnswer != newAnswer || hadLegacyMarker {
                changes.append(.init(
                    itemID: record.item.id,
                    oldPrompt: oldPrompt,
                    newPrompt: newPrompt,
                    oldAnswer: oldAnswer,
                    newAnswer: newAnswer,
                    addsStanzaBreak: !hadStanzaBreak && needsStanzaSpacing,
                    removesStanzaBreak: hadStanzaBreak && !needsStanzaSpacing
                ))
            }
        }

        let changedIDs = Set(changes.map(\.itemID))
        var operations = replacements.filter { changedIDs.contains($0.id) }.map {
            ItemBulkOperation(operationID: "replace-\($0.id)", action: .replace($0))
        }
        let needsOpening = title.map {
            PoemCardPlanner.needsOpeningCard(title: $0, firstLine: proposedLines[0].text)
        } ?? (snapshot.openingRecord != nil)
        var openingCard: Item?
        var retiredOpeningCard: Item?
        var addedCount = 0
        var retiredCount = 0
        if needsOpening {
            var opening = snapshot.openingRecord?.item ?? Item(
                itemTypeID: originalType.id,
                fields: snapshot.orderedRecords[0].item.fields,
                tags: snapshot.orderedRecords[0].item.tags + [PoemCardPlanner.openingTag],
                deckID: deckID ?? snapshot.orderedRecords[0].item.deckID
            )
            opening.setText(PoemCardPlanner.openingPrompt, for: front)
            opening.setText(proposedLines[0].text, for: back)
            if let marker { opening.setText("", for: marker) }
            openingCard = opening
            if let old = snapshot.openingRecord?.item {
                if old != opening {
                    operations.append(.init(operationID: "opening-replace", action: .replace(opening)))
                    changes.append(.init(
                        itemID: old.id,
                        oldPrompt: try PoemText.text(old.value(for: front.id), fieldName: front.name),
                        newPrompt: PoemCardPlanner.openingPrompt,
                        oldAnswer: try PoemText.text(old.value(for: back.id), fieldName: back.name),
                        newAnswer: proposedLines[0].text,
                        addsStanzaBreak: false, removesStanzaBreak: false
                    ))
                }
            } else {
                operations.append(.init(operationID: "opening-create", action: .create(opening)))
                addedCount = 1
            }
        } else if let old = snapshot.openingRecord?.item {
            retiredOpeningCard = old
            operations.append(.init(operationID: "opening-delete", action: .delete(old.id)))
            retiredCount = 1
        }
        let finalItems = openingCard.map { [$0] } ?? []
        try validateGeneratedChain(items: finalItems + replacements, itemType: updatedType)
        let order = deckID.map {
            OrderedDeckItemReconciliation(
                deckID: $0, expectedItems: records.map(\.item),
                orderedItemIDs: (finalItems + replacements).map(\.id)
            )
        }
        return PoemDeckReconciliationPreview(
            poem: poem,
            originalItemType: originalType,
            updatedItemType: updatedType,
            replacements: replacements,
            changes: changes,
            repairedMismatchCount: snapshot.mismatches.count,
            operations: operations,
            order: order,
            openingCard: openingCard,
            retiredOpeningCard: retiredOpeningCard,
            addedCount: addedCount,
            retiredCount: retiredCount
        )
    }

    public static func validateGeneratedChain(items: [Item], itemType: ItemType) throws {
        let openings = items.filter { $0.tags.contains(PoemCardPlanner.openingTag) }
        guard openings.count <= 1 else { throw PoemDeckReconciliationError.invalidOpeningCard }
        let items = items.filter { !$0.tags.contains(PoemCardPlanner.openingTag) }
        let front = try PoemText.requiredTextField(named: "Front", in: itemType)
        let back = try PoemText.requiredTextField(named: "Back", in: itemType)
        guard !items.isEmpty else { throw PoemDeckReconciliationError.emptyDeck }
        var source = [PoemText.normalize(try PoemText.text(items[0].value(for: front.id), fieldName: front.name))]
        guard !source[0].contains("\n") else { throw PoemDeckReconciliationError.brokenChain }
        if let opening = openings.first {
            guard try PoemText.text(opening.value(for: front.id), fieldName: front.name) == PoemCardPlanner.openingPrompt,
                  try PoemText.text(opening.value(for: back.id), fieldName: back.name) == source[0] else {
                throw PoemDeckReconciliationError.invalidOpeningCard
            }
        }
        var stanzaStarts = [false]
        for item in items {
            let rawAnswer = try PoemText.text(item.value(for: back.id), fieldName: back.name)
            let answer = PoemText.normalizeAnswer(rawAnswer)
            guard !answer.isEmpty, !answer.contains("\n") else {
                throw PoemDeckReconciliationError.brokenChain
            }
            source.append(answer)
            stanzaStarts.append(rawAnswer.hasPrefix("\n"))
        }
        var sourceParts: [String] = []
        for index in source.indices {
            if stanzaStarts[index] { sourceParts.append("") }
            sourceParts.append(source[index])
        }
        let expected = PoemPromptPlanner.prompts(
            for: PoemDeckGenerator.parse(sourceParts.joined(separator: "\n"))
        )
        for (index, item) in items.enumerated() {
            let actual = try PoemText.text(item.value(for: front.id), fieldName: front.name)
            guard PoemText.normalizeMultiline(actual) == PoemText.normalizeMultiline(expected[index]) else {
                throw PoemDeckReconciliationError.brokenChain
            }
        }
    }
}

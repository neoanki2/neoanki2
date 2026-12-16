import Foundation
import NeoAnkiCore

/// The role of one list selected under **Create cards from**.
public enum CardCreationListRole: String, CaseIterable, Identifiable, Sendable {
    case variation
    case progression

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .variation: "Variation"
        case .progression: "Progression"
        }
    }

    public var detail: String {
        switch self {
        case .variation: "Available from the start"
        case .progression: "Stages unlock through practice"
        }
    }
}

/// How a variation list's rows advance when the setup has a Progression list.
public enum CardCreationProgressSharing: String, CaseIterable, Identifiable, Sendable {
    case advancesSeparately
    case sharesProgress

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .advancesSeparately: "Advances separately"
        case .sharesProgress: "Shares progress"
        }
    }
}

/// The three **New cards from one item** options, without the per-day count.
public enum ItemIntroductionLimitChoice: String, CaseIterable, Identifiable, Sendable {
    case onePerStudyDay
    case perStudyDay
    case deckLimitOnly

    public var id: String { rawValue }

    public init(_ limit: ItemIntroductionLimit) {
        switch limit {
        case .onePerStudyDay: self = .onePerStudyDay
        case .perStudyDay: self = .perStudyDay
        case .deckLimitOnly: self = .deckLimitOnly
        }
    }

    /// The option title; the per-day option shows the current count.
    public func title(count: Int) -> String {
        switch self {
        case .onePerStudyDay: "One per study day"
        case .perStudyDay: "Up to \(count) per study day"
        case .deckLimitOnly: "Deck limit only"
        }
    }
}

/// Card Setup edits for list roles, shared progress, the clean-attempt
/// description, and the introduction allowance. Every shell binds its
/// controls to these so Mac, iPhone, and iPad apply identical rules.
public enum PracticeProgressionAuthoring {
    public static let unlockRuleLine = "Unlock next stage: Easy or two clean performances in a row"
    public static let cleanAttemptTitle = "Clean attempt"
    public static let cleanAttemptPlaceholder = "Correct notes, even rhythm, steady pulse at the shown tempo"
    public static let cleanAttemptHint = "Shown with Good during Study."
    public static let newCardsTitle = "New cards from one item"

    /// The result of an edit, with a short explanation when the edit also
    /// changed a setting the author did not touch.
    public struct Edit: Equatable, Sendable {
        public var creation: CardCreation
        public var note: String?

        public init(creation: CardCreation, note: String? = nil) {
            self.creation = creation
            self.note = note
        }
    }

    public static func role(of listID: UUID, in creation: CardCreation) -> CardCreationListRole {
        creation.progression?.listID == listID ? .progression : .variation
    }

    public static func sharing(of listID: UUID, in creation: CardCreation) -> CardCreationProgressSharing {
        creation.progression?.sharedProgressListIDs.contains(listID) == true ? .sharesProgress : .advancesSeparately
    }

    /// Adds or removes a selected list, clearing any role, sharing, or filter
    /// that referenced it.
    public static func setSelected(_ selected: Bool, list: ItemList, in creation: CardCreation) -> CardCreation {
        var next = creation
        if selected {
            if !next.listIDs.contains(list.id) { next.listIDs.append(list.id) }
            return next
        }
        next.listIDs.removeAll { $0 == list.id }
        next.checkedFieldIDs?.removeAll { id in list.columns.contains { $0.id == id } }
        if next.checkedFieldIDs?.isEmpty == true { next.checkedFieldIDs = nil }
        if next.progression?.listID == list.id {
            next.progression = nil
        } else {
            next.progression?.sharedProgressListIDs.removeAll { $0 == list.id }
        }
        return next
    }

    /// Cards come from the item alone: no lists, filters, or progression.
    public static func useItemOnly(_ creation: CardCreation) -> CardCreation {
        var next = creation
        next.listIDs = []
        next.checkedFieldIDs = nil
        next.progression = nil
        return next
    }

    /// Makes a selected list the setup's only Progression list, or returns it
    /// to Variation. Enabling Progression on a One per study day setup
    /// switches it to Up to 6 per study day and explains why.
    public static func setRole(
        _ role: CardCreationListRole,
        for listID: UUID,
        in creation: CardCreation,
        lists: [ItemList]
    ) -> Edit {
        var next = creation
        guard next.listIDs.contains(listID) else { return Edit(creation: creation) }
        switch role {
        case .variation:
            if next.progression?.listID == listID { next.progression = nil }
            return Edit(creation: next)
        case .progression:
            guard next.progression?.listID != listID else { return Edit(creation: creation) }
            next.progression = PracticeProgressionSettings(
                listID: listID,
                sharedProgressListIDs: (next.progression?.sharedProgressListIDs ?? []).filter { $0 != listID },
                cleanAttempt: next.progression?.cleanAttempt
            )
            guard next.introductionLimit == .onePerStudyDay else { return Edit(creation: next) }
            next.newCardsFromOneItem = .progressionDefault
            return Edit(creation: next, note: switchedLimitNote(progressionListID: listID, creation: next, lists: lists))
        }
    }

    public static func setSharing(
        _ sharing: CardCreationProgressSharing,
        for listID: UUID,
        in creation: CardCreation
    ) -> CardCreation {
        guard var progression = creation.progression, progression.listID != listID,
              creation.listIDs.contains(listID) else { return creation }
        var next = creation
        progression.sharedProgressListIDs.removeAll { $0 == listID }
        // Keep the authored list order so equal edits produce equal settings.
        if sharing == .sharesProgress {
            progression.sharedProgressListIDs = creation.listIDs.filter {
                $0 == listID || progression.sharedProgressListIDs.contains($0)
            }
        }
        next.progression = progression
        return next
    }

    /// Stores the trimmed description; blank text removes it.
    public static func setCleanAttempt(_ text: String, in creation: CardCreation) -> CardCreation {
        guard creation.progression != nil else { return creation }
        var next = creation
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        next.progression?.cleanAttempt = trimmed.isEmpty ? nil : text
        return next
    }

    /// The per-day count shown by the Up to N option.
    public static func perDayCount(in creation: CardCreation) -> Int {
        if case let .perStudyDay(count) = creation.introductionLimit { return count }
        return ItemIntroductionLimit.progressionDefault.dailyCap ?? 6
    }

    public static func setLimit(_ choice: ItemIntroductionLimitChoice, count: Int? = nil,
                                in creation: CardCreation) -> CardCreation {
        var next = creation
        let limit: ItemIntroductionLimit
        switch choice {
        case .onePerStudyDay: limit = .onePerStudyDay
        case .perStudyDay:
            let value = count ?? perDayCount(in: creation)
            limit = .perStudyDay(min(max(value, 1), ItemIntroductionLimit.maximumPerStudyDay))
        case .deckLimitOnly: limit = .deckLimitOnly
        }
        // Stored only when it differs from the default.
        next.newCardsFromOneItem = limit == .onePerStudyDay ? nil : limit
        return next
    }

    /// Shown while a Progression setup still uses One per study day.
    public static let onePerDayProgressionCaution =
        "Earned stages unlock normally but enter Study on a later study day."

    private static func switchedLimitNote(progressionListID: UUID, creation: CardCreation, lists: [ItemList]) -> String {
        let names = Dictionary(lists.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let variations = creation.variationListIDs.compactMap { names[$0] }
        let stage = names[progressionListID].map { "an earned \($0) stage" } ?? "an earned stage"
        let start = variations.isEmpty
            ? "one card would start each day"
            : "only one \(variations.joined(separator: " and ")) combination would start each day"
        return "Switched to Up to 6 per study day. With One per study day, \(start), and \(stage) could not join the same session."
    }
}

public extension ItemTypeStudioDraft {
    /// Removes a list and drops it from every Card Setup's **Create cards
    /// from**, including its role, shared progress, and filters.
    mutating func removeList(id: UUID) {
        guard let list = lists.first(where: { $0.id == id }) else { return }
        lists.removeAll { $0.id == id }
        for index in cardSetups.indices {
            guard let creation = cardSetups[index].cardCreation, creation.listIDs.contains(id) else { continue }
            cardSetups[index].cardCreation = PracticeProgressionAuthoring.setSelected(false, list: list, in: creation)
        }
    }
}

/// What the author sees under **Create cards from** before saving: card,
/// track, available, and locked counts, the stage order, and sample cards.
public struct CardCreationPreviewSummary: Equatable, Sendable {
    /// "252 cards · 36 tracks · 36 available · 216 locked", or "36 cards"
    /// without a Progression list.
    public let headline: String
    /// "60 → 63 → 66 → 69 → 72 → 76 → 80 BPM"; nil without a Progression list.
    public let stageOrder: String?
    /// "C major · Right hand · 60 BPM · Available".
    public let samples: [String]
    /// Why counts are approximate or missing, such as rows supplied per item.
    public let note: String?
    public let state: PracticeSetupState?

    public static let sampleLimit = 3

    /// Previews `setup` from the draft. Shared rows need no item; when a
    /// selected list takes its rows from each item, pass `item` or the
    /// summary explains that the counts come from each item.
    public static func make(setup: CardSetupDraft, draft: ItemTypeStudioDraft, item: Item? = nil) -> Self? {
        guard let creation = setup.cardCreation, !creation.listIDs.isEmpty else { return nil }
        let selected = creation.listIDs.compactMap { id in draft.lists.first { $0.id == id } }
        guard selected.count == creation.listIDs.count else { return nil }
        let perItem = selected.filter { $0.sharedRows == nil }
        if item == nil, !perItem.isEmpty {
            let names = perItem.map(\.name).joined(separator: " and ")
            return Self(headline: "Cards depend on each item", stageOrder: nil, samples: [],
                        note: "\(names) rows come from each item.", state: nil)
        }
        // Lists alone decide the combinations here. Item fields, cloze blanks,
        // and availability rules are evaluated when an item is added.
        let columnIDs = Set(selected.flatMap(\.columns).map(\.id))
        var creationForPreview = creation
        creationForPreview.checkedFieldIDs = item == nil ? creation.checkedFieldIDs?.filter(columnIDs.contains) : creation.checkedFieldIDs
        if creationForPreview.checkedFieldIDs?.isEmpty == true { creationForPreview.checkedFieldIDs = nil }
        let template = Template(
            id: setup.id, name: setup.name, layout: setup.layout, components: [],
            interaction: .reveal, skill: setup.learningRoute,
            generateWhen: item == nil ? nil : (try? setup.template())?.generateWhen,
            cardCreation: creationForPreview
        )
        let type = ItemType(id: draft.id, name: draft.name, fields: draft.fields.map(\.fieldDefinition),
                            templates: [template], lists: draft.lists)
        let previewItem = item ?? Item(id: draft.id, itemTypeID: draft.id, fields: [])
        return make(template: template, type: type, item: previewItem)
    }

    public static func make(template: Template, type: ItemType, item: Item) -> Self {
        let creation = template.cardCreation ?? CardCreation()
        let state = PracticeProgression.preview(template: template, type: type, item: item)
        var single = type
        single.templates = [template]
        let cards = CardGenerator.cards(for: item, type: single, deterministicIDs: true)
        let lists = Dictionary(type.lists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func label(_ card: Card) -> String {
            creation.listIDs.compactMap { id -> String? in
                guard let list = lists[id],
                      let rowID = card.rowSelections.first(where: { $0.listID == id })?.rowID,
                      let row = list.rows(in: item).first(where: { $0.id == rowID }) else { return nil }
                return PracticeProgression.rowLabel(row, in: list)
            }.joined(separator: " · ")
        }

        let headline: String
        var samples: [String] = []
        var stageOrder: String?
        if state.hasProgression, let progression = creation.progression, let list = lists[progression.listID] {
            headline = [
                count(state.cardCount, "card"),
                count(state.tracks.count, "track"),
                "\(state.availableCount) available",
                "\(state.lockedCount) locked",
            ].joined(separator: " · ")
            stageOrder = Self.stageOrder(list.rows(in: item).map { PracticeProgression.rowLabel($0, in: list) })
            let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // The first track's first two stages, then the next track's start.
            var picks: [(UUID, Bool)] = []
            if let first = state.tracks.first {
                for stage in first.stages.prefix(2) {
                    if let id = stage.cardIDs.first { picks.append((id, stage.status == .available)) }
                }
            }
            if state.tracks.count > 1, let stage = state.tracks[1].stages.first, let id = stage.cardIDs.first {
                picks.append((id, stage.status == .available))
            }
            samples = picks.prefix(sampleLimit).compactMap { id, available in
                byID[id].map { "\(label($0)) · \(available ? "Available" : "Locked")" }
            }
        } else {
            headline = count(cards.count, "card")
            samples = cards.prefix(sampleLimit).map(label)
        }
        return Self(headline: headline, stageOrder: stageOrder, samples: samples, note: nil, state: state)
    }

    /// Joins stage labels with arrows. A unit shared by every label, such as
    /// "BPM", is written once at the end. Long ladders keep the first three
    /// and the last stage.
    public static func stageOrder(_ labels: [String]) -> String? {
        guard !labels.isEmpty else { return nil }
        var values = labels
        var unit = ""
        if let last = labels.first?.split(separator: " ").last, labels.first?.contains(" ") == true {
            let suffix = " " + last
            if labels.allSatisfy({ $0.hasSuffix(suffix) && $0.count > suffix.count }) {
                unit = suffix
                values = labels.map { String($0.dropLast(suffix.count)) }
            }
        }
        guard values.count > 8 else { return values.joined(separator: " → ") + unit }
        return values.prefix(3).joined(separator: " → ") + " … " + values[values.count - 1] + unit
    }

    private static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }
}

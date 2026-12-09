import Foundation

/// Folds text for search and duplicate comparison: case, diacritic, and
/// width-insensitive, with every run of whitespace collapsed to one space.
///
/// The fold uses no locale on purpose. Its output is persisted in the search
/// index and compared across devices, so it must not change with the
/// learner's region settings.
public enum LibrarySearchNormalization {
    public static func normalize(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// A scheduling state an `is:` filter can select.
public enum LibraryItemState: String, Sendable, Hashable, CaseIterable, Codable {
    /// At least one started, unsuspended card is due now.
    case due
    /// At least one unsuspended card has never been studied.
    case new
    /// At least one unsuspended card is in learning or relearning.
    case learning
    /// At least one card is suspended.
    case suspended

    public var title: String {
        switch self {
        case .due: "Due"
        case .new: "New"
        case .learning: "Learning"
        case .suspended: "Suspended"
        }
    }
}

/// A parsed library search.
///
/// Syntax (terms combine with AND):
/// - `word` or `"quoted phrase"` — matches any field's content, the item type
///   name included, ignoring case and diacritics.
/// - `tag:name` — the tag, or any tag beneath it when tags use `::` as a
///   hierarchy separator (`tag:lang` matches `lang::spanish`).
/// - `type:"Item Type"` — the item type with that name.
/// - `deck:"Deck"` — items in the deck or any of its subdecks. A `::` path
///   (`deck:"Spanish::Verbs"`) selects one nested deck by its full path.
/// - `is:due`, `is:new`, `is:learning`, `is:suspended` — scheduling state.
/// - A leading `-` negates any term: `-tag:hard`, `-"false friend"`.
///
/// Unknown `key:value` tokens are searched as ordinary text, so pasting a
/// URL or a time like `10:30` still finds it.
public struct LibrarySearchQuery: Sendable, Hashable {
    public enum Term: Sendable, Hashable {
        case text(String)
        case tag(String)
        case itemType(String)
        case deck(String)
        case state(LibraryItemState)
    }

    public struct Clause: Sendable, Hashable {
        public var term: Term
        public var isNegated: Bool

        public init(_ term: Term, isNegated: Bool = false) {
            self.term = term
            self.isNegated = isNegated
        }
    }

    /// The hierarchy separator recognized in tag and deck paths.
    public static let pathSeparator = "::"

    public private(set) var clauses: [Clause]

    public init(clauses: [Clause] = []) {
        self.clauses = []
        for clause in clauses { append(clause) }
    }

    public init(parsing source: String) {
        self.init(clauses: Self.parse(source))
    }

    public var isEmpty: Bool { clauses.isEmpty }

    /// Free-text clauses, answered by the content index.
    public var textClauses: [Clause] {
        clauses.filter { if case .text = $0.term { true } else { false } }
    }

    /// Tag, type, deck, and state clauses, shown as filter chips.
    public var filterClauses: [Clause] {
        clauses.filter { if case .text = $0.term { false } else { true } }
    }

    public var states: Set<LibraryItemState> {
        Set(clauses.compactMap { if case let .state(state) = $0.term { state } else { nil } })
    }

    public var deckNames: [String] {
        clauses.compactMap { if case let .deck(name) = $0.term { name } else { nil } }
    }

    /// The canonical text form. Parsing it yields the same query.
    public var text: String {
        clauses.map(Self.serialize).joined(separator: " ")
    }

    /// Adds a clause, replacing the same term with the opposite polarity
    /// rather than keeping a contradiction.
    public func adding(_ clause: Clause) -> Self {
        var copy = self
        copy.append(clause)
        return copy
    }

    public func removing(_ clause: Clause) -> Self {
        Self(clauses: clauses.filter { $0 != clause })
    }

    private mutating func append(_ clause: Clause) {
        if case let .text(value) = clause.term, value.isEmpty { return }
        let key = Self.identity(clause.term)
        if let index = clauses.firstIndex(where: { Self.identity($0.term) == key }) {
            clauses[index] = clause
        } else {
            clauses.append(clause)
        }
    }

    /// Clauses compare by normalized value so `tag:Verb` and `tag:verb` are
    /// one chip.
    private static func identity(_ term: Term) -> String {
        let normalize = LibrarySearchNormalization.normalize
        switch term {
        case let .text(value): return "text\u{1F}" + normalize(value)
        case let .tag(value): return "tag\u{1F}" + normalize(value)
        case let .itemType(value): return "type\u{1F}" + normalize(value)
        case let .deck(value): return "deck\u{1F}" + normalize(value)
        case let .state(state): return "is\u{1F}" + state.rawValue
        }
    }

    // MARK: - Parsing

    private static func parse(_ source: String) -> [Clause] {
        var clauses: [Clause] = []
        var index = source.startIndex
        while index < source.endIndex {
            while index < source.endIndex, source[index].isWhitespace { index = source.index(after: index) }
            guard index < source.endIndex else { break }
            var negated = false
            if source[index] == "-" {
                let next = source.index(after: index)
                if next < source.endIndex, !source[next].isWhitespace {
                    negated = true
                    index = next
                } else {
                    index = next
                    continue
                }
            }
            var token = ""
            var inQuote = false
            var wasQuoted = false
            while index < source.endIndex {
                let character = source[index]
                if character == "\"" {
                    inQuote.toggle()
                    wasQuoted = true
                } else if character.isWhitespace, !inQuote {
                    break
                }
                token.append(character)
                index = source.index(after: index)
            }
            if let clause = clause(from: token, wasQuoted: wasQuoted, negated: negated) {
                clauses.append(clause)
            }
        }
        return clauses
    }

    private static func clause(from token: String, wasQuoted: Bool, negated: Bool) -> Clause? {
        if !token.hasPrefix("\""), let colon = token.firstIndex(of: ":") {
            let key = token[..<colon].lowercased()
            let value = unquote(String(token[token.index(after: colon)...]))
            if !value.isEmpty {
                switch key {
                case "tag": return Clause(.tag(value), isNegated: negated)
                case "type": return Clause(.itemType(value), isNegated: negated)
                case "deck": return Clause(.deck(value), isNegated: negated)
                case "is":
                    if let state = LibraryItemState(rawValue: value.lowercased()) {
                        return Clause(.state(state), isNegated: negated)
                    }
                default: break
                }
            }
        }
        let text = wasQuoted ? unquote(token) : token
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Clause(.text(trimmed), isNegated: negated)
    }

    private static func unquote(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Serialization

    private static func serialize(_ clause: Clause) -> String {
        let prefix = clause.isNegated ? "-" : ""
        switch clause.term {
        case let .text(value):
            let needsQuotes = value.contains(where: \.isWhitespace) || value.contains(":") || value.hasPrefix("-")
            return prefix + (needsQuotes ? quoted(value) : value.replacingOccurrences(of: "\"", with: ""))
        case let .tag(value): return prefix + "tag:" + valueText(value)
        case let .itemType(value): return prefix + "type:" + valueText(value)
        case let .deck(value): return prefix + "deck:" + valueText(value)
        case let .state(state): return prefix + "is:" + state.rawValue
        }
    }

    private static func valueText(_ value: String) -> String {
        value.contains(where: \.isWhitespace) ? quoted(value) : value.replacingOccurrences(of: "\"", with: "")
    }

    private static func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "") + "\""
    }
}

/// Library facts a query needs beyond the browse rows, resolved by the store.
///
/// `textMatches` is nil when the query has no free text or the library cannot
/// answer it from the content index; matching then falls back to the visible
/// prompt, answer, and type name. `deckIDs` is keyed by normalized deck
/// clause value and already includes subdecks. `stateMatches` is nil when the
/// store did not resolve states; matching then uses each row's soonest card.
public struct LibrarySearchResolution: Sendable, Equatable {
    public var textMatches: Set<UUID>?
    public var deckIDs: [String: Set<UUID>]
    public var stateMatches: [LibraryItemState: Set<UUID>]?

    public init(
        textMatches: Set<UUID>? = nil,
        deckIDs: [String: Set<UUID>] = [:],
        stateMatches: [LibraryItemState: Set<UUID>]? = nil
    ) {
        self.textMatches = textMatches
        self.deckIDs = deckIDs
        self.stateMatches = stateMatches
    }

    public static let unresolved = LibrarySearchResolution()
}

public extension ItemBrowsing {
    static func filter(
        _ items: [SavedItemSummary],
        query: LibrarySearchQuery,
        resolution: LibrarySearchResolution,
        asOf now: Date = .now
    ) -> [SavedItemSummary] {
        guard !query.isEmpty else { return items }
        let matcher = LibrarySearchMatcher(query: query, resolution: resolution, now: now)
        return items.filter(matcher.matches)
    }
}

/// Evaluates a query against browse rows. Prepared once per search so each
/// row compares against already-normalized clause values.
public struct LibrarySearchMatcher: Sendable {
    private enum Test: Sendable {
        case text(String)
        case tag(String)
        case itemType(String)
        case deck(Set<UUID>)
        case state(LibraryItemState)
    }

    private let tests: [(test: Test, negated: Bool)]
    private let textMatches: Set<UUID>?
    private let stateMatches: [LibraryItemState: Set<UUID>]?
    private let now: Date

    public init(query: LibrarySearchQuery, resolution: LibrarySearchResolution, now: Date) {
        let normalize = LibrarySearchNormalization.normalize
        textMatches = query.textClauses.isEmpty ? nil : resolution.textMatches
        stateMatches = resolution.stateMatches
        self.now = now
        tests = query.clauses.compactMap { clause in
            switch clause.term {
            case let .text(value):
                // The resolved set already applies every text clause.
                if resolution.textMatches != nil { return nil }
                return (.text(normalize(value)), clause.isNegated)
            case let .tag(value): return (.tag(normalize(value)), clause.isNegated)
            case let .itemType(value): return (.itemType(normalize(value)), clause.isNegated)
            case let .deck(value): return (.deck(resolution.deckIDs[normalize(value)] ?? []), clause.isNegated)
            case let .state(state): return (.state(state), clause.isNegated)
            }
        }
    }

    public func matches(_ item: SavedItemSummary) -> Bool {
        if let textMatches, !textMatches.contains(item.id) { return false }
        for (test, negated) in tests where passes(test, item) == negated {
            return false
        }
        return true
    }

    private func passes(_ test: Test, _ item: SavedItemSummary) -> Bool {
        switch test {
        case let .text(value):
            return [item.title, item.subtitle, item.itemTypeName].contains {
                LibrarySearchNormalization.normalize($0).contains(value)
            }
        case let .tag(value):
            let prefix = value + LibrarySearchQuery.pathSeparator
            return item.tags.contains {
                let tag = LibrarySearchNormalization.normalize($0)
                return tag == value || tag.hasPrefix(prefix)
            }
        case let .itemType(value):
            return LibrarySearchNormalization.normalize(item.itemTypeName) == value
        case let .deck(ids):
            guard let deckID = item.deckID else { return false }
            return ids.contains(deckID)
        case let .state(state):
            if let stateMatches { return stateMatches[state]?.contains(item.id) == true }
            return Self.approximateState(state, item, now: now)
        }
    }

    /// Row-level fallback when the store did not resolve card states. It
    /// describes the soonest unsuspended card, which is what the row shows.
    private static func approximateState(_ state: LibraryItemState, _ item: SavedItemSummary, now: Date) -> Bool {
        let schedule = item.schedule
        switch state {
        case .due: return schedule?.phase != .new && schedule?.isDue(asOf: now) == true
        case .new: return schedule?.phase == .new
        case .learning: return schedule?.phase == .learning || schedule?.phase == .relearning
        case .suspended: return (schedule?.suspendedCardCount ?? 0) > 0
        }
    }
}

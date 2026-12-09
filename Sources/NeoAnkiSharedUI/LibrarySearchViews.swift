import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// Adds tag, item type, deck, and state filters to the search text, and
/// applies or saves named searches. Every choice writes ordinary query
/// syntax, so the search field always shows what is being filtered.
public struct LibraryFilterMenu: View {
    @Binding private var query: String
    private let options: LibraryFilterOptions
    @Bindable private var savedFilters: SavedLibraryFiltersModel
    @State private var isNamingFilter = false
    @State private var filterName = ""

    public init(query: Binding<String>, options: LibraryFilterOptions, savedFilters: SavedLibraryFiltersModel) {
        _query = query
        self.options = options
        self.savedFilters = savedFilters
    }

    public var body: some View {
        Menu {
            if !options.tags.isEmpty {
                Menu("Tag", systemImage: "tag") {
                    ForEach(options.tags, id: \.self) { tag in Button(tag) { add(.tag(tag)) } }
                }
            }
            if !options.itemTypes.isEmpty {
                Menu("Item Type", systemImage: "square.stack.3d.up") {
                    ForEach(options.itemTypes, id: \.self) { name in Button(name) { add(.itemType(name)) } }
                }
            }
            if !options.decks.isEmpty {
                Menu("Deck", systemImage: "folder") {
                    ForEach(options.decks, id: \.self) { path in Button(path) { add(.deck(path)) } }
                }
            }
            Menu("State", systemImage: "clock") {
                ForEach(LibraryItemState.allCases, id: \.self) { state in
                    Button(state.title) { add(.state(state)) }
                }
            }
            Divider()
            Section("Saved Filters") {
                ForEach(savedFilters.filters) { filter in
                    Button(filter.name) { query = filter.query }
                        .accessibilityIdentifier("savedFilter-\(filter.name)")
                }
                Button("Save Current Search…", systemImage: "bookmark") {
                    filterName = ""
                    isNamingFilter = true
                }
                .disabled(LibrarySearchQuery(parsing: query).isEmpty)
                .accessibilityIdentifier("saveLibraryFilter")
                if !savedFilters.filters.isEmpty {
                    Menu("Delete Saved Filter", systemImage: "trash") {
                        ForEach(savedFilters.filters) { filter in
                            Button(filter.name, role: .destructive) { savedFilters.delete(filter.id) }
                        }
                    }
                }
            }
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("Filter by tag, item type, deck, or state, or use a saved filter")
        .accessibilityIdentifier("libraryFilterMenu")
        .alert("Save Filter", isPresented: $isNamingFilter) {
            TextField("Name", text: $filterName)
                .accessibilityIdentifier("libraryFilterName")
            Button("Save") { savedFilters.save(name: filterName, query: query) }
                .disabled(filterName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saved filters stay on this device.")
        }
    }

    private func add(_ term: LibrarySearchQuery.Term) {
        query = LibrarySearchQuery(parsing: query).adding(.init(term)).text
    }
}

/// One removable chip per tag, type, deck, or state filter in the search.
/// Tapping a chip's label flips it between including and excluding.
public struct LibraryFilterChips: View {
    @Binding private var query: String

    public init(query: Binding<String>) {
        _query = query
    }

    public static func hasChips(_ query: String) -> Bool {
        !LibrarySearchQuery(parsing: query).filterClauses.isEmpty
    }

    public var body: some View {
        let parsed = LibrarySearchQuery(parsing: query)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SharedDesignSystem.compactSpacing) {
                ForEach(parsed.filterClauses, id: \.self) { clause in
                    chip(clause, in: parsed)
                }
                Button("Clear Filters") {
                    query = LibrarySearchQuery(clauses: parsed.textClauses).text
                }
                .buttonStyle(.borderless)
                .font(.callout)
                .accessibilityIdentifier("clearLibraryFilters")
            }
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
        .accessibilityIdentifier("libraryFilterChips")
    }

    private func chip(_ clause: LibrarySearchQuery.Clause, in parsed: LibrarySearchQuery) -> some View {
        HStack(spacing: 4) {
            Button {
                var flipped = clause
                flipped.isNegated.toggle()
                query = parsed.adding(flipped).text
            } label: {
                Label(Self.title(clause), systemImage: Self.symbol(clause))
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .accessibilityHint(clause.isNegated ? "Includes these items instead" : "Excludes these items instead")
            Button {
                query = parsed.removing(clause).text
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Remove \(Self.title(clause))")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .background(SharedDesignSystem.surface, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryFilterChip-\(Self.title(clause))")
    }

    static func title(_ clause: LibrarySearchQuery.Clause) -> String {
        let prefix = clause.isNegated ? "Not " : ""
        switch clause.term {
        case let .tag(value): return prefix + "Tag: " + value
        case let .itemType(value): return prefix + "Type: " + value
        case let .deck(value): return prefix + "Deck: " + value
        case let .state(state): return prefix + state.title
        case let .text(value): return prefix + value
        }
    }

    static func symbol(_ clause: LibrarySearchQuery.Clause) -> String {
        switch clause.term {
        case .tag: "tag"
        case .itemType: "square.stack.3d.up"
        case .deck: "folder"
        case .state: "clock"
        case .text: "text.magnifyingglass"
        }
    }
}

/// A quiet, non-blocking notice that the item being created may already
/// exist. Saving stays available; the link opens the existing item.
public struct PossibleDuplicateNotice<Destination: View>: View {
    private let matches: [ItemDuplicateMatch]
    private let destination: (ItemDuplicateMatch) -> Destination

    public init(matches: [ItemDuplicateMatch], @ViewBuilder destination: @escaping (ItemDuplicateMatch) -> Destination) {
        self.matches = matches
        self.destination = destination
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SharedDesignSystem.compactSpacing) {
            Label(Self.headline(matches), systemImage: "doc.on.doc")
                .font(.callout.weight(.medium))
            ForEach(matches) { match in
                NavigationLink {
                    destination(match)
                } label: {
                    Text(match.title.isEmpty ? "Untitled Item" : match.title)
                        .lineLimit(2)
                }
                .accessibilityIdentifier("possibleDuplicate-\(match.title)")
            }
            Text("You can still save this item.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("possibleDuplicateNotice")
    }

    static func headline(_ matches: [ItemDuplicateMatch]) -> String {
        if matches.contains(where: \.hasSameContent) {
            return matches.count == 1 ? "An item with the same content exists" : "Items with the same content exist"
        }
        return matches.count == 1 ? "Possible duplicate" : "Possible duplicates"
    }
}

/// Rows an import left out because the library already has them, in the
/// same row-level layout as `ImportIssueList`.
public struct ImportSkippedRowList: View {
    private let report: ImportReport

    public init(report: ImportReport) {
        self.report = report
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SharedDesignSystem.compactSpacing) {
            Text(report.summary)
                .font(.callout)
                .accessibilityIdentifier("importSkipSummary")
            ForEach(report.skippedRows.prefix(50), id: \.self) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Row \(row.row)").font(.caption.weight(.semibold))
                    Text(ImportSkipPresentation.reason).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("importSkippedRow-\(row.row)")
            }
            if report.skippedRows.count > 50 {
                Text("\((report.skippedRows.count - 50).formatted()) more skipped rows are not shown.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

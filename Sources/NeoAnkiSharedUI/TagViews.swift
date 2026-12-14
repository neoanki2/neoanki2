import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Editable tags for one item: removable tokens, a text field that accepts
/// comma-separated input, and suggestions from tags already in the library.
public struct ItemTagsEditor: View {
    @Binding var tags: [String]
    let usage: [TagUsage]
    @State private var input = ""
    @FocusState private var isFocused: Bool

    public init(tags: Binding<[String]>, usage: [TagUsage]) {
        _tags = tags
        self.usage = usage
    }

    private var suggestions: [String] {
        guard isFocused || !input.isEmpty else { return [] }
        return TagSuggestions.matches(for: input, in: usage, excluding: tags, limit: 6)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tags.isEmpty {
                TagTokenList(tags: tags) { tag in tags.removeAll { $0 == tag } }
            }
            TextField("Add tags", text: $input, prompt: Text("Add a tag, or several separated by commas"))
                .focused($isFocused)
                .onSubmit(commit)
                .onChange(of: input) { _, value in
                    // Typing a comma completes the tags before it.
                    guard value.contains(",") else { return }
                    let parts = value.split(separator: ",", omittingEmptySubsequences: false)
                    tags = TagSuggestions.adding(parts.dropLast().joined(separator: ","), to: tags)
                    input = String(parts.last ?? "")
                }
                .accessibilityIdentifier("itemTagsField")
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button(suggestion) {
                                tags = TagSuggestions.adding(suggestion, to: tags)
                                input = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Add tag \(suggestion)")
                            .accessibilityIdentifier("itemTagSuggestion-\(suggestion)")
                        }
                    }
                }
            }
        }
        .onChange(of: isFocused) { _, focused in if !focused { commit() } }
    }

    private func commit() {
        guard !TagSuggestions.parse(input).isEmpty else { input = ""; return }
        tags = TagSuggestions.adding(input, to: tags)
        input = ""
    }
}

/// Wrapping removable tag tokens.
struct TagTokenList: View {
    let tags: [String]
    let onRemove: (String) -> Void

    var body: some View {
        TagFlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                Button { onRemove(tag) } label: {
                    HStack(spacing: 4) {
                        Text(tag).lineLimit(1)
                        Image(systemName: "xmark.circle.fill").imageScale(.small).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Remove tag \(tag)")
                .accessibilityIdentifier("itemTag-\(tag)")
            }
        }
    }
}

/// A read-only, compact tag line for browse rows.
public struct ItemTagsLine: View {
    let tags: [String]
    public init(tags: [String]) { self.tags = tags }

    public var body: some View {
        if !tags.isEmpty {
            Label(tags.joined(separator: ", "), systemImage: "tag")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
                .accessibilityLabel("Tags: \(tags.joined(separator: ", "))")
        }
    }
}

private struct TagFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            var row = rows[rows.count - 1]
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                let y = row.y + row.height + spacing
                rows.append(Row(y: y))
                row = rows[rows.count - 1]
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}

/// Asks for one tag to add to, or remove from, a selection. Removal offers
/// only tags the selection actually carries.
public struct BulkTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    let adding: Bool
    let selectionCount: Int
    let usage: [TagUsage]
    let selectedTags: [String]
    let onCommit: (String) async -> Void
    @State private var input = ""

    public init(adding: Bool, selectionCount: Int, usage: [TagUsage], selectedTags: [String],
                onCommit: @escaping (String) async -> Void) {
        self.adding = adding
        self.selectionCount = selectionCount
        self.usage = usage
        self.selectedTags = selectedTags
        self.onCommit = onCommit
    }

    private var candidates: [String] {
        if adding { return TagSuggestions.matches(for: input, in: usage, excluding: [], limit: 12) }
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return selectedTags.filter {
            query.isEmpty || $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private var typedTag: String? { TagSuggestions.parse(input.replacingOccurrences(of: ",", with: " ")).first }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Tag", text: $input, prompt: Text(adding ? "New or existing tag" : "Filter tags"))
                        .onSubmit { if let typedTag { commit(typedTag) } }
                        .accessibilityIdentifier("bulkTagField")
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                } footer: {
                    Text(adding
                         ? "Adds the tag to \(ItemBatchPresentation.count(selectionCount, "selected item")). You can undo this afterward."
                         : "Removes the tag from the selected items that have it. You can undo this afterward.")
                }
                if !candidates.isEmpty {
                    Section(adding ? "Existing Tags" : "Tags on the Selection") {
                        ForEach(candidates, id: \.self) { tag in
                            Button(tag) { commit(tag) }
                                .accessibilityIdentifier("bulkTagChoice-\(tag)")
                        }
                    }
                } else if !adding {
                    Text("The selected items have no tags.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(adding ? "Add Tag" : "Remove Tag")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if adding {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") { if let typedTag { commit(typedTag) } }
                            .disabled(typedTag == nil)
                            .accessibilityIdentifier("bulkTagAdd")
                    }
                }
            }
        }
        .frame(minWidth: 360, minHeight: 320)
    }

    private func commit(_ tag: String) {
        Task {
            await onCommit(tag)
            dismiss()
        }
    }
}

/// Library-wide tag management: rename (or merge onto an existing tag) and
/// remove, each with its item count, and undo of the latest change.
public struct TagManagementView: View {
    let load: () async throws -> [TagUsage]
    let rename: (String, String) async throws -> String
    let remove: (String) async throws -> String
    let undo: () async throws -> String
    let filterByTag: ((String) -> Void)?

    @State private var usage: [TagUsage] = []
    @State private var isLoaded = false
    @State private var renaming: TagUsage?
    @State private var newName = ""
    @State private var removing: TagUsage?
    @State private var message: String?
    @State private var canUndo = false
    @State private var errorMessage: String?

    /// Each action returns the message to show; `undo` reverses the most recent action.
    public init(load: @escaping () async throws -> [TagUsage],
                rename: @escaping (String, String) async throws -> String,
                remove: @escaping (String) async throws -> String,
                undo: @escaping () async throws -> String,
                filterByTag: ((String) -> Void)? = nil) {
        self.load = load
        self.rename = rename
        self.remove = remove
        self.undo = undo
        self.filterByTag = filterByTag
    }

    private var mergeTarget: TagUsage? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        return usage.first { $0.name == name && $0.name != renaming?.name }
    }

    public var body: some View {
        List {
            if let message {
                Section {
                    HStack {
                        Text(message).foregroundStyle(.secondary)
                        Spacer()
                        if canUndo {
                            Button("Undo") { Task { await perform { try await undo() }; canUndo = false } }
                                .accessibilityIdentifier("tagManagementUndo")
                        }
                    }
                }
            }
            Section {
                if usage.isEmpty, isLoaded {
                    Text("No tags yet. Add tags while editing an item, or to a selection in the library.")
                        .foregroundStyle(.secondary)
                }
                ForEach(usage) { tag in
                    HStack {
                        Label(tag.name, systemImage: "tag")
                        Spacer()
                        Text(ItemBatchPresentation.count(tag.itemCount, "item"))
                            .foregroundStyle(.secondary).monospacedDigit()
                        Menu {
                            if let filterByTag {
                                Button("Show Items", systemImage: "line.3.horizontal.decrease") { filterByTag(tag.name) }
                            }
                            Button("Rename or Merge…", systemImage: "pencil") { newName = tag.name; renaming = tag }
                            Button("Remove…", systemImage: "trash", role: .destructive) { removing = tag }
                        } label: {
                            Label("Actions for \(tag.name)", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .fixedSize()
                        .accessibilityIdentifier("tagActions-\(tag.name)")
                    }
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                Text("Tags organize items. They never change cards or schedules.")
            }
        }
        .navigationTitle("Tags")
        .task { await reload() }
        .sheet(item: $renaming) { tag in
            NavigationStack {
                Form {
                    TextField("Name", text: $newName).accessibilityIdentifier("renameTagField")
                    if let mergeTarget {
                        Text("“\(mergeTarget.name)” already exists. Its \(ItemBatchPresentation.count(mergeTarget.itemCount, "item")) and the \(ItemBatchPresentation.count(tag.itemCount, "item")) tagged “\(tag.name)” will share one tag.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Renames the tag on \(ItemBatchPresentation.count(tag.itemCount, "item")).")
                            .foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Rename “\(tag.name)”")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { renaming = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(mergeTarget == nil ? "Rename" : "Merge") {
                            let source = tag.name, destination = newName
                            renaming = nil
                            Task { await perform { try await rename(source, destination) } }
                        }
                        .disabled(TagSuggestions.parse(newName).count != 1 || newName.trimmingCharacters(in: .whitespacesAndNewlines) == tag.name)
                        .accessibilityIdentifier("confirmRenameTag")
                    }
                }
            }
            .frame(minWidth: 360, minHeight: 220)
        }
        .confirmationDialog(
            removing.map { "Remove “\($0.name)”?" } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove Tag", role: .destructive) {
                guard let tag = removing?.name else { return }
                removing = nil
                Task { await perform { try await remove(tag) } }
            }
            .accessibilityIdentifier("confirmRemoveTag")
        } message: {
            if let removing {
                Text("Removes the tag from \(ItemBatchPresentation.count(removing.itemCount, "item")). The items and their cards are kept.")
            }
        }
        .alert("Could Not Update Tags", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    private func reload() async {
        do { usage = try await load(); isLoaded = true }
        catch { errorMessage = UserFacingErrorMessages.message(from: error) }
    }

    private func perform(_ action: () async throws -> String) async {
        do {
            message = try await action()
            canUndo = true
        } catch { errorMessage = UserFacingErrorMessages.message(from: error) }
        await reload()
    }
}

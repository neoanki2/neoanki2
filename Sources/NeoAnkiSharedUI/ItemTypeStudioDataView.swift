import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI

/// The schema workspace joins single values and repeated rows under Fields.
/// Compatibility and persistence still belong to the typed draft and store.
public struct ItemTypeStudioDataView: View {
    private enum Removal: Equatable {
        case field(UUID)
        case list(UUID)
        case column(listID: UUID, columnID: UUID)
        case ownership(listID: UUID, shared: Bool)
    }

    private struct RemovedRow {
        let listID: UUID
        let index: Int
        let row: ItemListRow
    }

    @Binding private var draft: ItemTypeStudioDraft
    private let validationTarget: ItemTypeStudioValidationTarget?
    private let isLocked: Bool
    private let focusedFieldID: UUID?
    private let sampleItem: Item?
    private let onChangeSampleItem: ((Item) -> Void)?
    private let richTextEditor: (FieldDef, Binding<[Span]>) -> AnyView
    @State private var selectedID: UUID?
    @State private var pendingRemoval: Removal?
    @State private var removedRow: RemovedRow?
    @State private var notice: String?
    @FocusState private var activeFieldName: UUID?

    public init(
        draft: Binding<ItemTypeStudioDraft>,
        validationTarget: ItemTypeStudioValidationTarget? = nil,
        isLocked: Bool = false,
        focusedFieldID: UUID? = nil,
        sampleItem: Item? = nil,
        onChangeSampleItem: ((Item) -> Void)? = nil,
        richTextEditor: @escaping (FieldDef, Binding<[Span]>) -> AnyView = { field, spans in
            AnyView(TextField(field.name, text: Binding(
                get: { spans.wrappedValue.map(\.text).joined() },
                set: { spans.wrappedValue = [Span($0)] }
            )))
        }
    ) {
        _draft = draft
        self.validationTarget = validationTarget
        self.isLocked = isLocked
        self.focusedFieldID = focusedFieldID
        self.sampleItem = sampleItem
        self.onChangeSampleItem = onChangeSampleItem
        self.richTextEditor = richTextEditor
    }

    public var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        if let notice {
                            Label(notice, systemImage: "link.badge.plus")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if geometry.size.width >= 690 {
                            HStack(alignment: .top, spacing: 24) {
                                navigator.frame(width: 235, alignment: .leading)
                                Divider()
                                detail
                            }
                        } else {
                            navigator
                            Divider()
                            detail.id("studioFieldDetail")
                        }
                    }
                    .frame(maxWidth: 1020, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .onChange(of: selectedID) { _, selected in
                    if geometry.size.width < 690, selected != nil {
                        reader.scrollTo("studioFieldDetail", anchor: .top)
                    }
                }
            }
        }
        .onChange(of: focusedFieldID, initial: true) { _, id in if let id { selectSource(id) } }
        .onChange(of: validationTarget, initial: true) { _, target in
            if case let .field(id) = target { selectSource(id); activeFieldName = id }
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { action in
            Button(confirmationAction, role: .destructive) { apply(action) }
                .accessibilityIdentifier("confirmRemoveStudioField")
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: { action in
            Text(confirmationMessage(for: action))
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Fields").font(.title2.weight(.semibold))
                Text("Define the values your items and Card setups can use.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !isLocked {
                Menu("Add Field", systemImage: "plus") {
                    Button("Single Value") {
                        let id = draft.appendNewField()
                        selectedID = id
                        activeFieldName = id
                    }
                    Button("Repeatable Field") { addList(shared: false) }
                    Button("Shared List") { addList(shared: true) }
                }
                .accessibilityIdentifier("addStudioField")
            }
        }
    }

    private var navigator: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Item values").font(.headline)
                ForEach(draft.fields) { field in
                    entry(
                        field.name.isEmpty ? "Untitled Field" : field.name,
                        detail: field.type.displayName,
                        id: field.id
                    )
                    .accessibilityIdentifier("item-type-studio.field.\(field.id.uuidString).summary")
                }
                ForEach(draft.lists.filter { $0.sharedRows == nil }) { list in
                    entry(listTitle(list), detail: "Repeatable · Each item", id: list.id)
                }
            }
            let shared = draft.lists.filter { $0.sharedRows != nil }
            if !shared.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shared rows").font(.headline)
                    ForEach(shared) { list in
                        entry(listTitle(list), detail: "\(list.sharedRows?.count ?? 0) rows", id: list.id)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entry(_ title: String, detail: String, id: UUID) -> some View {
        Button { selectedID = id } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if resolvedSelection == id {
                    Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .background {
                if resolvedSelection == id {
                    RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.13))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(resolvedSelection == id ? .isSelected : [])
    }

    private var resolvedSelection: UUID? {
        if let selectedID,
           draft.fields.contains(where: { $0.id == selectedID }) || draft.lists.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return draft.fields.first?.id ?? draft.lists.first?.id
    }

    @ViewBuilder
    private var detail: some View {
        if let selected = resolvedSelection, let field = draft.field(id: selected) {
            fieldDetail(field).id(selected)
        } else if let selected = resolvedSelection, let list = draft.lists.first(where: { $0.id == selected }) {
            listDetail(list).id(selected)
        } else {
            ContentUnavailableView("No Fields", systemImage: "list.bullet.rectangle")
        }
    }

    private func fieldDetail(_ field: ItemTypeFieldDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(field.name.isEmpty ? "Untitled Field" : field.name).font(.headline)
            Group {
                TextField("Field name", text: ItemTypeStudioFieldBindings.name(field.id, in: $draft))
                    .textFieldStyle(.roundedBorder)
                    .focused($activeFieldName, equals: field.id)
                    .accessibilityIdentifier("studioFieldName-\(field.id.uuidString)")
                Picker("Type", selection: ItemTypeStudioFieldBindings.type(field.id, in: $draft)) {
                    ForEach(FieldType.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .accessibilityIdentifier("studioFieldType-\(field.id.uuidString)")
                Toggle("Required", isOn: ItemTypeStudioFieldBindings.isRequired(field.id, in: $draft))
                    .accessibilityIdentifier("studioFieldRequired-\(field.id.uuidString)")
            }
            .disabled(isLocked)
            usedBy(ids: [field.id])
            sampleValue(for: field)
            if !isLocked {
                ViewThatFits(in: .horizontal) {
                    HStack { fieldActions(field) }
                    VStack(alignment: .leading) { fieldActions(field) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("studioFieldRow-\(field.id.uuidString)")
    }

    @ViewBuilder
    private func fieldActions(_ field: ItemTypeFieldDraft) -> some View {
        Button("Move Up", systemImage: "arrow.up") { draft.moveField(id: field.id, .up) }
            .disabled(!draft.canMoveField(field.id, .up))
            .accessibilityIdentifier("moveStudioFieldUp-\(field.id.uuidString)")
        Button("Move Down", systemImage: "arrow.down") { draft.moveField(id: field.id, .down) }
            .disabled(!draft.canMoveField(field.id, .down))
            .accessibilityIdentifier("moveStudioFieldDown-\(field.id.uuidString)")
        Button("Remove Field", role: .destructive) { pendingRemoval = .field(field.id) }
            .disabled(draft.fields.count <= 1)
            .accessibilityIdentifier("removeStudioField-\(field.id.uuidString)")
    }

    private func listDetail(_ list: ItemList) -> some View {
        let listBinding = ItemListEditingBindings.element(list, in: $draft.lists)
        return VStack(alignment: .leading, spacing: 14) {
            Text(listTitle(list)).font(.headline)
            TextField("Name", text: listBinding.name)
                .textFieldStyle(.roundedBorder)
                .focused($activeFieldName, equals: list.id)
                .disabled(isLocked)
            Picker("Rows", selection: Binding(
                get: { listBinding.wrappedValue.sharedRows != nil },
                set: { if $0 != (listBinding.wrappedValue.sharedRows != nil) {
                    pendingRemoval = .ownership(listID: list.id, shared: $0)
                } }
            )) {
                Text("Each Item").tag(false)
                Text("Shared Across Items").tag(true)
            }
            .disabled(isLocked)
            Text(list.sharedRows == nil
                 ? "Each item supplies its own rows."
                 : "Every item uses the rows defined here.")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Columns").font(.headline)
                ForEach(list.columns) { column in
                    columnEditor(column, list: list, binding: listBinding)
                }
                if !isLocked {
                    Button("Add Column", systemImage: "plus") {
                        let name = nextName("Column", used: listBinding.wrappedValue.columns.map(\.name))
                        listBinding.wrappedValue.columns.append(FieldDef(name: name, type: .text))
                    }
                }
            }
            Divider()
            if let sharedRows = list.sharedRows {
                HStack {
                    Text("Shared Rows").font(.headline)
                    Spacer()
                    if removedRow?.listID == list.id {
                        Button("Undo Remove") { restoreRow(in: listBinding) }
                    }
                }
                if isLocked {
                    rowSummary(sharedRows, in: list)
                } else {
                    ItemListRowsEditor(list: list, rows: rowsBinding(in: listBinding), richTextEditor: richTextEditor)
                }
            } else if let sampleItem {
                Text("Rows on the Sample Item").font(.headline)
                rowSummary(list.rows(in: sampleItem), in: list)
            }
            usedBy(ids: Set(list.columns.map(\.id)).union([list.id]))
            if !isLocked {
                Button("Remove \(list.sharedRows == nil ? "Repeatable Field" : "Shared List")", role: .destructive) {
                    pendingRemoval = .list(list.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func columnEditor(_ column: FieldDef, list: ItemList, binding: Binding<ItemList>) -> some View {
        let columnBinding = ItemListEditingBindings.element(column, in: binding.columns)
        return VStack(alignment: .leading, spacing: 5) {
            TextField("Column name", text: columnBinding.name)
                .textFieldStyle(.roundedBorder)
                .focused($activeFieldName, equals: column.id)
            Picker("Column type", selection: Binding(
                get: { columnBinding.wrappedValue.type },
                set: { type in
                    guard type != columnBinding.wrappedValue.type else { return }
                    var current = binding.wrappedValue
                    guard let index = current.columns.firstIndex(where: { $0.id == column.id }) else { return }
                    current.columns[index].type = type
                    if var rows = current.sharedRows {
                        for i in rows.indices { rows[i].values.removeAll { $0.fieldID == column.id } }
                        current.sharedRows = rows
                    }
                    binding.wrappedValue = current
                }
            )) {
                ForEach([FieldType.text, .richText, .number, .checkbox, .cloze], id: \.self) { type in
                    Text(type.displayName).tag(type)
                }
            }
            Toggle("Required", isOn: columnBinding.isRequired)
            Button("Remove Column", role: .destructive) {
                pendingRemoval = .column(listID: list.id, columnID: column.id)
            }
            .disabled(list.columns.count <= 1)
        }
        .padding(.bottom, 8)
        .disabled(isLocked)
    }

    @ViewBuilder
    private func rowSummary(_ rows: [ItemListRow], in list: ItemList) -> some View {
        if rows.isEmpty {
            Text("No rows").foregroundStyle(.secondary)
        } else {
            ForEach(rows.prefix(8)) { row in
                Text(PracticeProgression.rowLabel(row, in: list))
            }
            if rows.count > 8 { Text("\(rows.count) rows total").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private func sampleValue(for field: ItemTypeFieldDraft) -> some View {
        if let sampleItem {
            Divider()
            Text("Sample Value").font(.headline)
            switch field.type {
            case .text, .richText:
                TextField(field.name, text: Binding(
                    get: { sampleItem.value(for: field.id).map { ItemDisplay.plainText(from: $0) } ?? "" },
                    set: { setSample(field.id, to: field.type == .richText ? .rich([Span($0)]) : .text($0)) }
                ))
                .textFieldStyle(.roundedBorder)
                .disabled(onChangeSampleItem == nil)
            case .number:
                TextField(
                    field.name,
                    value: Binding(
                        get: { if case let .number(value) = sampleItem.value(for: field.id) { value } else { nil } },
                        set: { setSample(field.id, to: $0.map(ContentValue.number)) }
                    ),
                    format: .number
                )
                .textFieldStyle(.roundedBorder)
                .disabled(onChangeSampleItem == nil)
            case .checkbox:
                Toggle(field.name, isOn: Binding(
                    get: { sampleItem.value(for: field.id) == .checkbox(true) },
                    set: { setSample(field.id, to: .checkbox($0)) }
                ))
                .disabled(onChangeSampleItem == nil)
            default:
                Text(sampleItem.value(for: field.id).map { ItemDisplay.plainText(from: $0) }?.nonEmpty ?? "No text value to edit")
                    .foregroundStyle(.secondary)
            }
            Text("Changes here are only used in Studio previews.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func setSample(_ fieldID: UUID, to value: ContentValue?) {
        guard var sampleItem else { return }
        sampleItem.fields.removeAll { $0.fieldID == fieldID }
        if let value { sampleItem.fields.append(FieldValue(fieldID: fieldID, value: value)) }
        onChangeSampleItem?(sampleItem)
    }

    private func usedBy(ids: Set<UUID>) -> some View {
        let names = draft.cardSetups.filter { setup in
            setup.components.contains { $0.source.fieldID.map(ids.contains) == true }
                || !(setup.availability?.referencedFieldIDs.isDisjoint(with: ids) ?? true)
                || setup.cardCreation?.listIDs.contains(where: ids.contains) == true
        }.map(\.name)
        return VStack(alignment: .leading, spacing: 4) {
            Text("Used in").font(.headline)
            Text(names.isEmpty ? "No Card setup uses this yet." : names.joined(separator: ", "))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func rowsBinding(in list: Binding<ItemList>) -> Binding<[ItemListRow]> {
        Binding(
            get: { list.wrappedValue.sharedRows ?? [] },
            set: { rows in
                guard let existing = list.wrappedValue.sharedRows else { return }
                if rows.count == existing.count - 1 {
                    let retained = Set(rows.map(\.id))
                    if let removed = existing.enumerated().first(where: { !retained.contains($0.element.id) }) {
                        removedRow = RemovedRow(listID: list.wrappedValue.id, index: removed.offset, row: removed.element)
                    }
                }
                list.wrappedValue.sharedRows = rows
            }
        )
    }

    private func restoreRow(in list: Binding<ItemList>) {
        guard let removedRow, var rows = list.wrappedValue.sharedRows,
              removedRow.listID == list.wrappedValue.id else { return }
        let columnIDs = Set(list.wrappedValue.columns.map(\.id))
        let restored = ItemListRow(id: removedRow.row.id, values: removedRow.row.values.filter { columnIDs.contains($0.fieldID) })
        rows.insert(restored, at: min(rows.count, removedRow.index))
        list.wrappedValue.sharedRows = rows
        self.removedRow = nil
    }

    private func listTitle(_ list: ItemList) -> String {
        list.name.isEmpty ? "Untitled List" : list.name
    }

    private func selectSource(_ id: UUID) {
        if let list = draft.lists.first(where: { $0.id == id || $0.columns.contains { $0.id == id } }) {
            selectedID = list.id
        } else if draft.field(id: id) != nil {
            selectedID = id
        }
    }

    private func addList(shared: Bool) {
        let name = nextName(shared ? "Shared List" : "Repeatable Field", used: draft.lists.map(\.name))
        let list = ItemList(name: name, columns: [FieldDef(name: "Value", type: .text)], sharedRows: shared ? [] : nil)
        draft.lists.append(list)
        selectedID = list.id
        activeFieldName = list.id
    }

    private func nextName(_ stem: String, used: [String]) -> String {
        let names = Set(used.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var index = 1
        while names.contains("\(stem.lowercased()) \(index)") { index += 1 }
        return "\(stem) \(index)"
    }

    private var confirmationTitle: String {
        if case .ownership = pendingRemoval { return "Change Who Supplies Rows?" }
        return "Remove This Field?"
    }

    private var confirmationAction: String {
        if case .ownership = pendingRemoval { return "Change Row Ownership" }
        return "Remove"
    }

    private func confirmationMessage(for action: Removal) -> String {
        switch action {
        case let .field(id):
            ItemTypeStudioShellRules.fieldRemovalMessage(affectedSetupNames: draft.cardSetupNamesAffected(byRemovingField: id))
        case .list:
            "Card setups using this list will stop generating cards from its rows. Review the impact before saving."
        case .column:
            "Values in this column may be lost when you save. Check any Card setups that use the column."
        case let .ownership(_, shared):
            shared
                ? "Existing item rows are replaced by shared rows when this change is saved."
                : "Shared rows are removed. Enter rows on each item after saving."
        }
    }

    private func apply(_ action: Removal) {
        pendingRemoval = nil
        removedRow = nil
        switch action {
        case let .field(id):
            let change = draft.removeField(id: id)
            if !change.affectedCardSetupIDs.isEmpty {
                notice = ItemTypeStudioShellRules.fieldMappingsClearedNotice
            }
        case let .list(id):
            draft.removeList(id: id)
        case let .column(listID, columnID):
            draft.removeListColumn(id: columnID, in: listID)
        case let .ownership(listID, shared):
            guard let index = draft.lists.firstIndex(where: { $0.id == listID }) else { return }
            draft.lists[index].sharedRows = shared ? [] : nil
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

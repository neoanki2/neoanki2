import CryptoKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI
import UniformTypeIdentifiers

func languageName(_ code: String) -> String {
    Locale.current.localizedString(forIdentifier: code) ?? code
}

func languagesByName(_ lhs: String, _ rhs: String) -> Bool {
    let order = languageName(lhs).localizedStandardCompare(languageName(rhs))
    return order == .orderedSame ? lhs < rhs : order == .orderedAscending
}

struct VocabularyLanguagePicker: View {
    let title: LocalizedStringKey
    @Binding var selection: String
    /// Languages to offer, in order. Empty offers every language.
    var choices: [String] = []
    /// When set, the menu ends with Edit Language Pairs…, which calls this instead of selecting.
    var editLanguages: (() -> Void)?

    /// The tag of Edit Language Pairs…; never a language code.
    private static let editTag = "\u{0}edit-language-pairs"

    var body: some View {
        Picker(title, selection: Binding(get: { selection }, set: { selected in
            if selected == Self.editTag { editLanguages?() } else { selection = selected }
        })) {
            if selection.isEmpty { Text("Choose Language").tag("") }
            ForEach(Self.options(choices: choices, selection: selection), id: \.self) { code in
                Text(languageName(code)).tag(code)
            }
            if editLanguages != nil {
                Divider()
                Text("Edit Language Pairs…").tag(Self.editTag)
            }
        }
    }

    /// The offered languages. A selection outside `choices` stays listed so it is never lost.
    nonisolated static func options(choices: [String], selection: String) -> [String] {
        guard !choices.isEmpty else {
            return Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier) + [selection])
                .subtracting([""]).sorted(by: languagesByName)
        }
        var seen = Set<String>()
        return (choices + [selection]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

private struct KnownWordsCSV: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private enum WordListFileError: LocalizedError {
    case tooLarge, unreadable
    var errorDescription: String? {
        switch self {
        case .tooLarge: "Choose a word list smaller than 20 MB."
        case .unreadable: "Save the word list as UTF-8 text, then try again."
        }
    }
}

/// Reads a chosen word list. Not isolated to the main actor, so a large file can be read in the background.
private func readWordListFile(at url: URL) throws -> String {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 20_000_000 {
        throw WordListFileError.tooLarge
    }
    let data = try Data(contentsOf: url)
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
       let text = String(data: data, encoding: .utf16) { return text }
    guard let text = String(data: data, encoding: .utf8) else { throw WordListFileError.unreadable }
    return text
}

public struct KnownWordsView: View {
    private static let filters: [VocabularyReadingState] = [.known, .learning, .unfamiliar, .ignored]
    private struct Undo { let batchID: UUID; let undoID = UUID(); let message: String }
    private struct ImportRequest: Identifiable { let id = UUID(); let language: String; let text: String; let fromFile: Bool }
    struct WordList {
        let statuses: [VocabularyStatus]
        let rowsByState: [VocabularyReadingState: [KnownWordGroup]]
        let counts: [VocabularyReadingState: Int]

        init?(statuses: [VocabularyStatus], rows: [KnownWordGroup]) {
            let rowsByState = Dictionary(grouping: rows, by: \.state)
            let counts = rowsByState.mapValues(\.count)
            guard counts[.known] != nil || counts[.learning] != nil || counts[.unfamiliar] != nil else { return nil }
            self.statuses = statuses
            self.rowsByState = rowsByState
            self.counts = counts
        }
    }

    struct WordCatalog {
        enum LoadedList {
            case resolving(WordList?)
            case ready(WordList)

            var list: WordList? {
                switch self {
                case let .resolving(list): list
                case let .ready(list): list
                }
            }
        }

        let id = UUID()
        let statusesByLanguage: [String: [VocabularyStatus]]
        private(set) var languages: [String]
        private(set) var lists: [String: LoadedList] = [:]

        init(statuses: [VocabularyStatus]) {
            let byLanguage = Dictionary(grouping: statuses, by: \.term.language)
            statusesByLanguage = byLanguage
            languages = VocabularyComposerView.knownWordLanguages(statuses)
        }

        func language(preferred: String) -> String {
            languages.contains(preferred) ? preferred : languages.first ?? ""
        }

        mutating func store(_ rows: [KnownWordGroup], for language: String, needsLookup: Bool = false) {
            let list = WordList(statuses: statusesByLanguage[language, default: []], rows: rows)
            if needsLookup {
                lists[language] = .resolving(list)
            } else if let list {
                lists[language] = .ready(list)
            } else {
                lists[language] = nil
                languages.removeAll { $0 == language }
            }
        }
    }

    private struct ListRequest: Equatable {
        let catalogID: UUID
        let language: String
    }

    private let vocabulary: any PersonalVocabulary
    private let decks: any LibraryDeckManaging
    private let onCreated: @MainActor () async -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.vocabularyPackRootURL) private var packRoot
#if !os(macOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
#endif
    @AppStorage("vocabularyLearningLanguage") private var preferredLanguage = ""
    @State private var catalog: WordCatalog?
    @State private var index = KnownWordsIndex()
    @State private var filter = VocabularyReadingState.known
    @State private var query = ""
    @State private var isAdding = false
    @State private var isSettingLanguages = false
    @State private var error: String?
    @State private var undo: Undo?
    @State private var isChangingWord = false
    @State private var lastImport: VocabularyBatchReceipt?
    @State private var pendingRefresh: Task<Void, Never>?
    /// Identifies `pendingRefresh`, so a superseded debounce task cannot clear a newer one.
    @State private var pendingRefreshID: UUID?
    /// Incremented by every refresh; only the latest one may apply its results.
    @State private var refreshGeneration = 0
    @State private var isUndoingImport = false
    @State private var isChoosingFile = false
    @State private var importRequest: ImportRequest?
    @State private var exportDocument: KnownWordsCSV?
    @State private var isExporting = false

    public init(vocabulary: any PersonalVocabulary, decks: any LibraryDeckManaging,
                onCreated: @escaping @MainActor () async -> Void = {}) {
        self.vocabulary = vocabulary; self.decks = decks; self.onCreated = onCreated
    }

    private func exportWordList() {
        let sorted = (wordList?.statuses ?? []).sorted {
            $0.term.expression.localizedStandardCompare($1.term.expression) == .orderedAscending
        }
        exportDocument = KnownWordsCSV(VocabularyListFormat.csv(sorted))
        isExporting = true
    }

    private var language: String { catalog?.language(preferred: preferredLanguage) ?? "" }
    private var wordList: WordList? { catalog?.lists[language]?.list }
    private var isResolvingDictionaryForms: Bool {
        if case .resolving = catalog?.lists[language] { return true }
        return false
    }
    private var listRequest: ListRequest? {
        guard let catalog, !language.isEmpty else { return nil }
        return .init(catalogID: catalog.id, language: language)
    }
    private var authoringLanguage: String { language.isEmpty ? preferredLanguage : language }
    private var languageSelection: Binding<String> {
        Binding(get: { language }, set: { selected in
            guard selected != language else { return }
            preferredLanguage = selected
            undo = nil
            lastImport = nil
        })
    }

    private var visible: [KnownWordGroup] {
        let rows = wordList?.rowsByState[filter] ?? []
        return query.isEmpty ? rows : rows.filter { $0.matches(query) }
    }

    public var body: some View {
        List {
            if !language.isEmpty {
                Section {
                    Picker("Learning language", selection: languageSelection) {
                        ForEach(catalog?.languages ?? [], id: \.self) { code in
                            Text(languageName(code)).tag(code)
                        }
                    }
                    .accessibilityIdentifier("known-words-language")
                    if wordList != nil { filterControl }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                Button("Retry") { Task { await refresh() } }
            }
            if let undo {
                HStack {
                    Text(undo.message).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { Task { await revert(undo) } }
                        .buttonStyle(.borderless)
                        .disabled(isChangingWord)
                        .accessibilityIdentifier("known-words-undo")
                }
            }
            if let lastImport {
                HStack {
                    if lastImport.recorded == 0 {
                        Label("Every word in the list was already recorded.", systemImage: "checkmark.circle")
                    } else {
                        Label("Imported \(lastImport.recorded.formatted()) \(lastImport.recorded == 1 ? "word" : "words")",
                              systemImage: "square.and.arrow.down")
                        Spacer()
                        Button("Undo") { Task { await undoImport(lastImport) } }
                            .buttonStyle(.borderless)
                            .disabled(isUndoingImport)
                            .accessibilityIdentifier("known-words-import-undo")
                    }
                }
            }
            let shown = visible
            if isResolvingDictionaryForms, wordList != nil {
                ProgressView("Grouping dictionary forms…")
            }
            if shown.isEmpty, error == nil {
                if catalog == nil || (!language.isEmpty && wordList == nil) {
                    ProgressView("Loading vocabulary…")
                } else if !language.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    let empty = emptyMessage
                    ContentUnavailableView(empty.title, systemImage: empty.image, description: Text(empty.detail))
                }
            }
            ForEach(shown) { row in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.term.expression)
                        if let sense = row.sense {
                            Text(sense).foregroundStyle(.secondary)
                        }
                        Text(caption(for: row)).font(.caption).foregroundStyle(.secondary)
                        if row.clozeMature {
                            Label("Cloze recall", systemImage: "checkmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu { actions(for: row) } label: {
                        Label("Actions for \(row.term.expression)", systemImage: "ellipsis.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isChangingWord || isResolvingDictionaryForms)
                }
            }
        }
        .navigationTitle("Known Words")
        .searchable(text: $query, prompt: "Find a word")
        .toolbar {
            Button("Add Word", systemImage: "plus") { isAdding = true }
                .accessibilityIdentifier("known-words-add")
            Menu {
                Button("Import Word List…", systemImage: "doc") { isChoosingFile = true }
                    .accessibilityIdentifier("known-words-import")
                Button("Paste Word List…", systemImage: "doc.on.clipboard") {
                    importRequest = .init(language: authoringLanguage, text: "", fromFile: false)
                }
                .accessibilityIdentifier("known-words-paste")
                Button("Export Word List…", systemImage: "square.and.arrow.up", action: exportWordList)
                .disabled(wordList == nil)
                .accessibilityIdentifier("known-words-export")
            } label: {
                Label("Word List", systemImage: "list.bullet.rectangle")
            }
            .accessibilityIdentifier("known-words-word-list")
            if let pairs = decks as? any LibraryLanguagePairs {
                Button("Languages", systemImage: "globe") { isSettingLanguages = true }
                    .accessibilityIdentifier("known-words-languages")
                    .sheet(isPresented: $isSettingLanguages) { LanguagePairsSheet(library: pairs) }
            }
        }
        .sheet(isPresented: $isAdding, onDismiss: { Task { await refresh() } }) {
            VocabularyComposerView(vocabulary: vocabulary, decks: decks, language: authoringLanguage, onSaved: onCreated)
        }
        .sheet(item: $importRequest) { request in
            KnownWordsImportView(vocabulary: vocabulary, language: request.language, text: request.text,
                                 reviewsImmediately: request.fromFile) { code, receipt in
                preferredLanguage = code
                undo = nil
                lastImport = receipt
                Task { await refresh() }
            }
        }
        .fileImporter(isPresented: $isChoosingFile,
                      allowedContentTypes: [.plainText, .commaSeparatedText, .tabSeparatedText]) { result in
            switch result {
            case let .success(url): Task { await loadWordList(at: url) }
            case let .failure(failure): error = failure.localizedDescription
            }
        }
        // Kept on a separate view: an importer and an exporter on the same view can block each other.
        .background {
            Color.clear.fileExporter(isPresented: $isExporting, document: exportDocument,
                                     contentType: .commaSeparatedText,
                                     defaultFilename: "Known Words – \(languageName(language))") { result in
                if case let .failure(failure) = result { error = failure.localizedDescription }
            }
        }
        .refreshable { await refresh() }
        .task { await refresh() }
        .task(id: listRequest) {
            if let request = listRequest { await loadLanguage(request) }
        }
        .task {
            if let source = vocabulary as? any LibraryChangePersisting {
                for await _ in await source.changeNotifications() {
                    guard !Task.isCancelled else { break }
                    refreshSoon()
                }
            }
        }
        .task {
            for await _ in await vocabulary.vocabularyNotifications() {
                guard !Task.isCancelled else { break }
                refreshSoon()
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await refresh() } } }
        .onDisappear { pendingRefresh?.cancel(); pendingRefresh = nil; pendingRefreshID = nil }
    }

    @ViewBuilder private var filterControl: some View {
#if os(macOS)
        // AppKit can query the enclosing List's accessibility children while
        // SwiftUI is updating a segmented picker, reentering the same view graph.
        filterPicker(counted: true).pickerStyle(.menu)
#else
        if dynamicTypeSize.isAccessibilitySize {
            filterPicker(counted: true).pickerStyle(.menu)
        } else {
            ViewThatFits(in: .horizontal) {
                filterPicker(counted: true).pickerStyle(.segmented)
                filterPicker(counted: false).pickerStyle(.segmented)
            }
        }
#endif
    }

    private func filterPicker(counted: Bool) -> some View {
        Picker("Show", selection: $filter) {
            ForEach(Self.filters, id: \.self) { state in
                Text(counted ? Self.filterLabel(state, in: wordList) : Self.title(of: state))
                    .tag(state)
            }
        }
        .labelsHidden()
        .accessibilityIdentifier("known-words-filter")
    }

    /// A filter choice with the number of words it shows, such as "Known (3)".
    static func filterLabel(_ state: VocabularyReadingState, in list: WordList?) -> String {
        "\(title(of: state)) (\((list?.counts[state] ?? 0).formatted()))"
    }

    static func title(of state: VocabularyReadingState) -> String {
        switch state {
        case .known: "Known"
        case .learning: "Learning"
        case .unfamiliar: "Not known"
        case .ignored: "Ignored"
        case .unassessed: "Not assessed"
        }
    }

    private var emptyMessage: (title: LocalizedStringKey, image: String, detail: LocalizedStringKey) {
        Self.emptyMessage(language: language, filter: filter)
    }

    /// What an empty list says for the opened language and filter.
    static func emptyMessage(language: String, filter: VocabularyReadingState)
        -> (title: LocalizedStringKey, image: String, detail: LocalizedStringKey) {
        if language.isEmpty {
            return ("No Vocabulary Words", "text.book.closed", "Add a word or import a word list to get started.")
        }
        switch filter {
        case .learning:
            return ("No Words in Progress", "text.book.closed", "Words appear here after you review a vocabulary card.")
        case .unfamiliar:
            return ("No Words in Not Known", "text.book.closed", "Words with unreviewed vocabulary cards and words you mark as not known appear here.")
        case .ignored:
            return ("No Ignored Words", "text.book.closed",
                    "Ignore names, brands, and loanwords to leave them out of reading highlights.")
        default:
            return ("No Known Words Yet", "text.book.closed",
                    "Mark words you understand, import a word list, or learn words by reviewing vocabulary cards.")
        }
    }

    private func caption(for row: KnownWordGroup) -> LocalizedStringKey {
        switch row.state {
        case .known:
            if row.knownOrigin == .archivedReviews { return "Kept from deleted cards" }
            return row.markedKnown ? "Marked by you" : "From reviews"
        case .learning: return "Learning"
        case .unfamiliar: return "Not known"
        case .ignored: return "Ignored"
        case .unassessed: return "Not assessed"
        }
    }

    @ViewBuilder private func actions(for row: KnownWordGroup) -> some View {
        if row.state == .known {
            Button("Remove from Known") { Task { await change(.unfamiliar, for: row) } }
        } else {
            Button("I Know This") { Task { await change(.known, for: row) } }
        }
        if row.state != .ignored {
            Button("Ignore") { Task { await change(.ignored, for: row) } }
        }
        if row.hasJudgment {
            Button("Use Review History") { Task { await change(.reviewHistory, for: row) } }
        }
    }

    /// Bursts of changes, such as a study session or a sync, refresh the list once.
    private func refreshSoon() {
        guard pendingRefresh == nil else { return }
        let token = UUID()
        pendingRefreshID = token
        pendingRefresh = Task {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            // Whoever cancelled this task already cleared it; a newer task may own the handle now.
            guard !Task.isCancelled, pendingRefreshID == token else { return }
            pendingRefresh = nil
            pendingRefreshID = nil
            await refresh()
        }
    }

    /// Loads personal vocabulary once. Dictionary grouping is driven by the language selection.
    /// A judgment also needs the exact updated rows for its confirmation message.
    @discardableResult
    private func refresh(returning requestedLanguage: String? = nil) async -> [KnownWordGroup]? {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            let statuses = try await vocabulary.vocabularyStatuses(language: nil)
            var updated = WordCatalog(statuses: statuses)
            var rows: [KnownWordGroup] = []
            if let requestedLanguage {
                rows = await index.groups(for: updated.statusesByLanguage[requestedLanguage, default: []],
                                          language: requestedLanguage, packRoot: packRoot)
                updated.store(rows, for: requestedLanguage)
            }
            if generation == refreshGeneration, !Task.isCancelled {
                catalog = updated
                error = nil
            }
            return rows
        } catch {
            if generation == refreshGeneration, !Task.isCancelled { self.error = error.localizedDescription }
            return nil
        }
    }

    private func loadLanguage(_ request: ListRequest) async {
        guard let catalog, catalog.id == request.catalogID else { return }
        let code = request.language
        if case .ready = catalog.lists[code] { return }
        let entries = catalog.statusesByLanguage[code, default: []]
        let packRoot = packRoot
        let cached = await index.cachedGroups(for: entries, language: code, packRoot: packRoot)
        guard !Task.isCancelled, listRequest == request else { return }
        self.catalog?.store(cached.rows, for: code, needsLookup: cached.needsLookup)
        guard cached.needsLookup else { return }
        let rows = await index.groups(for: entries, language: code, packRoot: packRoot)
        guard !Task.isCancelled, listRequest == request else { return }
        self.catalog?.store(rows, for: code)
    }

    private func change(_ judgment: VocabularyJudgment, for row: KnownWordGroup) async {
        guard !isChangingWord else { return }
        isChangingWord = true
        defer { isChangingWord = false }
        let term = row.term
        let previousPreference = preferredLanguage
        do {
            let receipt = try await vocabulary.setVocabularyJudgments(row.entries(for: judgment), batchID: UUID())
            lastImport = nil
            // Use this call's own rows: a newer refresh may still be running and `rows` may be stale.
            let message: String
            if let loaded = await refresh(returning: term.language) {
                message = loaded.first { $0.id == row.id }
                    .map { "Moved “\(term.expression)” to \(Self.title(of: $0.state))." }
                    ?? "Removed “\(term.expression)” from Known Words."
            } else {
                message = "Updated “\(term.expression)”."
            }
            if receipt.recorded > 0, preferredLanguage == previousPreference {
                undo = Undo(batchID: receipt.batchID, message: message)
            }
        } catch { self.error = error.localizedDescription }
    }

    private func revert(_ undo: Undo) async {
        guard !isChangingWord else { return }
        isChangingWord = true
        defer { isChangingWord = false }
        do {
            _ = try await vocabulary.undoVocabularyBatch(undo.batchID, undoID: undo.undoID)
            self.undo = nil
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    private func undoImport(_ receipt: VocabularyBatchReceipt) async {
        // Set before the first suspension, so a second tap sees it and sends no second request.
        guard !isUndoingImport else { return }
        isUndoingImport = true
        defer { isUndoingImport = false }
        do {
            _ = try await vocabulary.undoVocabularyBatch(receipt.batchID, undoID: UUID())
            lastImport = nil
            await refresh()
        } catch { self.error = error.localizedDescription }
    }

    /// Reads and decodes the file off the main actor before opening the import sheet.
    private func loadWordList(at url: URL) async {
        let code = authoringLanguage
        do {
            let text = try await Task.detached(priority: .userInitiated) {
                try readWordListFile(at: url)
            }.value
            importRequest = .init(language: code, text: text, fromFile: true)
        } catch { self.error = error.localizedDescription }
    }
}

/// Paste a list, or review one read from a file, then record every word in one undoable batch.
private struct KnownWordsImportView: View {
    let vocabulary: any PersonalVocabulary
    let reviewsImmediately: Bool
    let onImported: @MainActor (String, VocabularyBatchReceipt) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var language: String
    @State private var text: String
    @State private var preview: VocabularyListFormat.ParseResult?
    /// Stays the same while one preview is shown, so retrying an import cannot record it twice.
    @State private var batchID = UUID()
    @State private var busy = false
    @State private var error: String?

    init(vocabulary: any PersonalVocabulary, language: String, text: String, reviewsImmediately: Bool,
         onImported: @escaping @MainActor (String, VocabularyBatchReceipt) -> Void) {
        self.vocabulary = vocabulary
        self.reviewsImmediately = reviewsImmediately; self.onImported = onImported
        _language = State(initialValue: language)
        _text = State(initialValue: text)
    }

    private var languageSelection: Binding<String> {
        Binding(get: { language }, set: { selected in
            guard selected != language else { return }
            language = selected
            preview = nil
            error = nil
        })
    }

    var body: some View {
        NavigationStack {
            Form {
                if reviewsImmediately || preview == nil {
                    VocabularyLanguagePicker(title: "Learning language", selection: languageSelection)
                        .accessibilityIdentifier("known-words-import-language")
                }
                if let preview {
                    summary(of: preview)
                } else if reviewsImmediately {
                    if !language.isEmpty, error == nil { ProgressView("Reading word list…") }
                } else {
                    Section {
                        TextEditor(text: $text)
                            .frame(minHeight: 180)
                            .autocorrectionDisabled()
#if os(iOS)
                            .textInputAutocapitalization(.never)
#endif
                            .accessibilityIdentifier("known-words-paste-text")
                    } header: {
                        Text("Words")
                    } footer: {
                        Text("Put one word or phrase on each line. A CSV or TSV list with a header row can also set judgment, sense, and lemma columns.")
                    }
                }
                if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle(preview == nil && !reviewsImmediately ? "Paste Word List" : "Import Word List")
            .disabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let preview {
                        let count = preview.entries.count
                        Button("Import \(count.formatted()) \(count == 1 ? "Word" : "Words")") {
                            Task { await save(preview) }
                        }
                        .disabled(busy || count == 0)
                        .accessibilityIdentifier("known-words-import-confirm")
                    } else if !reviewsImmediately {
                        Button("Review") { Task { await makePreview() } }
                            .disabled(language.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("known-words-paste-review")
                    }
                }
            }
            .task(id: language) {
                if reviewsImmediately, !language.isEmpty, preview == nil { await makePreview() }
            }
        }
#if os(macOS)
        .frame(minWidth: 440, minHeight: 350)
#endif
    }

    @ViewBuilder private func summary(of preview: VocabularyListFormat.ParseResult) -> some View {
        let judgments = Dictionary(grouping: preview.entries, by: \.judgment).mapValues(\.count)
        Section {
            if !reviewsImmediately { LabeledContent("Language", value: languageName(language)) }
            LabeledContent("Words", value: preview.entries.count.formatted())
            if judgments.keys.contains(where: { $0 != .known }) {
                ForEach(VocabularyJudgment.recordable, id: \.self) { judgment in
                    if let count = judgments[judgment] {
                        LabeledContent(Self.title(of: judgment), value: count.formatted())
                    }
                }
            }
            if preview.duplicates > 0 {
                LabeledContent("Duplicates skipped", value: preview.duplicates.formatted())
            }
            if !preview.rejectedLines.isEmpty {
                LabeledContent("Unreadable lines", value: preview.rejectedLines.count.formatted())
                Text(Self.lines(preview.rejectedLines)).font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            Text(preview.entries.isEmpty ? "No words found. Put one word or phrase on each line."
                 : "Words are marked known unless the list sets another judgment. You can undo the import afterward.")
        }
        if !reviewsImmediately {
            Section { Button("Edit List") { self.preview = nil; error = nil } }
        }
    }

    private static func title(of judgment: VocabularyJudgment) -> LocalizedStringKey {
        switch judgment {
        case .known: "Known"
        case .unfamiliar: "Not known"
        case .ignored: "Ignored"
        default: "Use review history"
        }
    }

    private static func lines(_ numbers: [Int]) -> String {
        let shown = numbers.prefix(5).map { $0.formatted() }.joined(separator: ", ")
        let label = numbers.count == 1 ? "Line \(shown)" : "Lines \(shown)"
        return numbers.count > 5 ? "\(label) and \((numbers.count - 5).formatted()) more" : label
    }

    private func makePreview() async {
        let source = text, code = language
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try VocabularyListFormat.parse(source, language: code)
            }.value
            guard code == language, !Task.isCancelled else { return }
            batchID = UUID()
            preview = result
            error = nil
        } catch {
            if code == language, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func save(_ preview: VocabularyListFormat.ParseResult) async {
        busy = true
        defer { busy = false }
        do {
            let receipt = try await vocabulary.setVocabularyJudgments(preview.entries, batchID: batchID)
            onImported(language, receipt)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// Keep reading unfinished drafts left by the original context authoring flow.
private struct LegacyContextDraft: Decodable {
    let target: ContextTarget
    let sourceSentence: String
    let deckID: UUID?
    let examples: [ContextExample]
    let groupID: UUID
}

public struct VocabularyComposerView: View {
    private let vocabulary: any PersonalVocabulary
    private let deckManager: any LibraryDeckManaging
    private let onSaved: @MainActor () async -> Void
    private let selectingCard: Bool
    private let makeCustomCapture: (() -> WordCaptureModel)?
    private let lookup: VocabularyExampleLookup
    private let explicitPackRoot: URL?
    private let editorDraftSeed: VocabularySetDraft?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.vocabularyPackRootURL) private var packRoot
#if !os(macOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
#endif
    private enum FocusedField { case word, sentence, meaning }
    @FocusState private var focusedField: FocusedField?
    @AppStorage("vocabularyLearningLanguage") private var activeLanguage = ""
    @AppStorage("vocabularyMeaningLanguage") private var preferredMeaningLanguage = ""
    @State private var languagePairs: [LanguagePair] = []
    /// Languages with words in Known Words, offered when no pairs are set.
    @State private var knownWordLanguages: [String] = []
    @State private var isSettingLanguages = false
    @State private var draft: VocabularySetDraft
    @State private var word: String
    @State private var language: String
    @State private var deckOptions: [DeckSummary] = []
    @State private var makingCards: Bool
    @State private var exactForm = ""
    /// How the sentence writes the word or phrase, found as the learner types.
    @State private var placement: VocabularySentenceForms.Placement?
    /// The input `placement` was found for; saving waits until it is the current one.
    @State private var placedInput: PlacementInput?
    /// What installed packs resolve the sentence's words to, for inflected forms Apple's lemmatizer misses.
    @State private var packForms: [String: [String]] = [:]
    @State private var sourcedSentence: String?
    @State private var sourcedWord: String?
    @State private var meaningChoices: [VocabularyExampleLookup.Meaning] = []
    @State private var meaningID: String?
    @State private var exampleID: Int?
    @State private var generationCapability: ContextCapability?
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupStatus: String?
    @State private var lookupMessage: String?
    @State private var recoveredDraftID: UUID?
    @State private var busy = false
    @State private var error: String?
    @State private var saveID = UUID()
    @State private var showsCustomCapture = false
    @State private var addRecognition = true
    @State private var addCloze = true
    @State private var matchingSets: [VocabularySetMatch] = []
    @State private var matchingSetID: UUID?

    public init(vocabulary: any PersonalVocabulary, decks: any LibraryDeckManaging, language: String = "",
                preset: VocabularySetDraft? = nil, startsCreating: Bool = false, deckID: UUID? = nil,
                packRoot: URL? = nil, restoreEditorDraft: Bool = false, lookup: VocabularyExampleLookup = .shared,
                makeCustomCapture: (() -> WordCaptureModel)? = nil,
                onSaved: @escaping @MainActor () async -> Void = {}) {
        self.vocabulary = vocabulary; deckManager = decks; self.onSaved = onSaved
        self.lookup = lookup; explicitPackRoot = packRoot
        self.makeCustomCapture = makeCustomCapture
        editorDraftSeed = restoreEditorDraft ? preset : nil
        let initial = preset ?? .init(term: .init(language: language, expression: ""), meaning: "",
                                      meaningLanguage: "", sentence: "", deckID: deckID)
        _draft = State(initialValue: initial)
        _word = State(initialValue: initial.term.expression)
        _language = State(initialValue: initial.term.language)
        _makingCards = State(initialValue: startsCreating || preset != nil)
        _sourcedSentence = State(initialValue: initial.source == nil ? nil : initial.sentence)
        _sourcedWord = State(initialValue: initial.source == nil ? nil : initial.term.expression)
        selectingCard = preset != nil
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    VocabularyLanguagePicker(title: "Learning language", selection: $language,
                                             choices: learningLanguageChoices,
                                             editLanguages: pairsLibrary == nil ? nil : { isSettingLanguages = true })
                        .accessibilityIdentifier("vocabulary-set-language")
                    TextField("Word or phrase", text: $word).autocorrectionDisabled()
                        .focused($focusedField, equals: .word)
                        .accessibilityIdentifier("vocabulary-set-word")
                    if !selectingCard {
#if os(macOS)
                        intentionPicker.pickerStyle(.menu)
#else
                        if dynamicTypeSize.isAccessibilitySize {
                            intentionPicker.pickerStyle(.menu)
                        } else {
                            intentionPicker.pickerStyle(.segmented)
                        }
#endif
                    }
                    if makingCards {
                        Button("Find Examples", systemImage: "text.magnifyingglass", action: findExamples)
                            .accessibilityIdentifier("vocabulary-find-examples")
                            .disabled(!VocabularyExampleLookupPresentation.canFindExamples(
                                word: word, language: language, meaningLanguage: draft.meaningLanguage,
                                isSearching: lookupStatus != nil))
                    }
                }
                if makingCards {
                    if VocabularyExampleLookupPresentation.showsExamples(
                        isSearching: lookupStatus != nil, message: lookupMessage,
                        choiceCount: meaningChoices.count, capability: generationCapability) {
                        exampleLookup
                    }
                    Section("Context") {
                        TextField("Example sentence", text: $draft.sentence, axis: .vertical)
                            .focused($focusedField, equals: .sentence)
                            .accessibilityIdentifier("vocabulary-set-sentence")
                        // Set phrases are often whole sentences by themselves: ごちそうさまでした, Thank you.
                        let entered = word.trimmingCharacters(in: .whitespacesAndNewlines)
                        if draft.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !entered.isEmpty {
                            Button("Use “\(entered)” as the Sentence", systemImage: "text.quote") {
                                draft.sentence = entered
                            }
                            .accessibilityIdentifier("vocabulary-set-use-phrase")
                        }
                        TextField("Meaning", text: $draft.meaning, axis: .vertical)
                            .focused($focusedField, equals: .meaning)
                            .accessibilityIdentifier("vocabulary-set-meaning")
                        if !draft.sentence.isEmpty {
                            TextField("Form in sentence", text: $exactForm,
                                      prompt: Text(placement?.display ?? "As the sentence writes it"))
                                .autocorrectionDisabled()
                                .accessibilityIdentifier("vocabulary-set-form")
                            if exactForm.isEmpty, let placement,
                               VocabularyTerm.normalized(placement.display) != VocabularyTerm.normalized(word) {
                                LabeledContent("Found in sentence", value: placement.display)
                                    .accessibilityIdentifier("vocabulary-set-found-form")
                            }
                        }
                        if let source = draft.source, draft.sentence == sourcedSentence {
                            LabeledContent("Source", value: source)
                        }
                        VocabularyLanguagePicker(title: "Meaning language", selection: $draft.meaningLanguage)
                        Picker("Deck", selection: $draft.deckID) {
                            Text("Unassigned").tag(UUID?.none)
                            ForEach(deckOptions) { deck in Text(deck.name).tag(Optional(deck.id)) }
                        }
                        Toggle("Recognition card", isOn: $addRecognition)
                        Toggle("Cloze card", isOn: $addCloze)
                        if !matchingSets.isEmpty {
                            Picker("Vocabulary set", selection: $matchingSetID) {
                                Text("Create a new set").tag(UUID?.none)
                                ForEach(matchingSets) { set in
                                    Text(set.firstExample.isEmpty ? "\(set.exampleCount) examples" : set.firstExample)
                                        .tag(Optional(set.id))
                                }
                            }
                        }
                        switch previewResult {
                        case let .success(preview)?:
                            if addCloze { LabeledContent("Cloze", value: preview.cloze) }
                            if Self.isWholeSentence(preview) {
                                Text(addCloze
                                     ? "The phrase is the whole sentence. The recognition card shows it alone, and the cloze card asks for all of it from its meaning."
                                     : "The phrase is the whole sentence. The recognition card shows it alone.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("vocabulary-set-whole-sentence")
                            }
                        case let .failure(problem)?:
                            Text(problem.localizedDescription).font(.caption).foregroundStyle(.secondary)
                                .accessibilityIdentifier("vocabulary-set-sentence-problem")
                        case nil:
                            EmptyView()
                        }
                    }
                }
                if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                if makeCustomCapture != nil {
                    Section {
                        Button("Use Custom Item Type…") {
                            focusedField = nil
                            showsCustomCapture = true
                        }
                        .accessibilityIdentifier("vocabulary-use-custom-item-type")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Add Word")
            .disabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                        .accessibilityIdentifier("vocabulary-set-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(makingCards ? "Add Cards" : "I Know This") { Task { await save() } }
                        .accessibilityIdentifier("vocabulary-set-save")
                        .disabled(busy || word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || language.isEmpty || (makingCards && ((!addRecognition && !addCloze) || !previewIsValid || draft.meaning.isEmpty || draft.sentence.isEmpty)))
                }
#if os(iOS)
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Hide Keyboard") { focusedField = nil }
                }
#endif
            }
            .sheet(isPresented: $showsCustomCapture) {
                if let makeCustomCapture {
                    WordCaptureView(model: makeCustomCapture(), deckID: draft.deckID, word: word)
#if os(iOS)
                        .dynamicTypeSize(dynamicTypeSize)
#endif
                }
            }
            .sheet(isPresented: $isSettingLanguages, onDismiss: { Task { await loadLanguageChoices() } }) {
                if let pairsLibrary { LanguagePairsSheet(library: pairsLibrary) }
            }
            .task {
                await loadLanguageChoices()
                if language.isEmpty {
                    let paired = languagePairs.map(\.learningLanguage)
                    let offered = learningLanguageChoices
                    language = if !paired.isEmpty {
                        paired.contains(activeLanguage) ? activeLanguage : paired[0]
                    } else {
                        activeLanguage.isEmpty ? offered.first ?? "" : activeLanguage
                    }
                }
                // Known Words → Languages decides first; then the last meaning language used here.
                if draft.meaningLanguage.isEmpty {
                    draft.meaningLanguage = LanguagePair.meaningLanguage(for: language, in: languagePairs)
                        ?? (preferredMeaningLanguage.isEmpty
                            ? (language.isEmpty ? Locale.current.language.languageCode?.identifier ?? "en" : language)
                            : preferredMeaningLanguage)
                }
            }
            .task(id: makingCards) {
                guard makingCards else { return }
                do { deckOptions = try await deckManager.deckSummaries(asOf: .now) }
                catch { self.error = error.localizedDescription }
                await restoreLegacyDraft()
            }
            .onChange(of: word) { previous, next in
                saveID = UUID()
                resetLookup()
                if sourcedWord != next, !previous.isEmpty {
                    exactForm = ""
                    if draft.sentence == sourcedSentence {
                        draft.sentence = ""
                        draft.source = nil
                    }
                }
            }
            .onChange(of: draft) { _, _ in saveID = UUID() }
            .onChange(of: exactForm) { _, _ in saveID = UUID() }
            .onChange(of: draft.sentence) { _, sentence in
                if sentence != sourcedSentence {
                    draft.source = nil
                    exampleID = nil
                }
            }
            .onChange(of: language) { previous, next in
                saveID = UUID()
                resetLookup()
                if draft.meaning.isEmpty, let paired = LanguagePair.meaningLanguage(for: next, in: languagePairs) {
                    draft.meaningLanguage = paired
                } else if draft.meaning.isEmpty, preferredMeaningLanguage.isEmpty, !next.isEmpty,
                   previous.isEmpty || draft.meaningLanguage == previous {
                    draft.meaningLanguage = next
                }
            }
            .task(id: matchingInput) {
                matchingSets = []
                matchingSetID = nil
                guard let candidate = matchingInput else { return }
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    matchingSets = try await vocabulary.matchingVocabularySets(candidate)
                } catch {}
            }
            .task(id: placementInput) { await locateInSentence(placementInput) }
            .onChange(of: draft.meaningLanguage) { _, _ in resetLookup() }
            .onChange(of: makingCards) { _, value in if !value { resetLookup() } }
            .onDisappear { lookupTask?.cancel() }
        }
#if os(macOS)
        .frame(minWidth: 440, minHeight: 350)
#endif
    }

    private var selectedMeaning: VocabularyExampleLookup.Meaning? {
        meaningChoices.first { $0.id == meaningID }
    }

    private struct PlacementInput: Equatable {
        let word: String, sentence: String, language: String, exactForm: String, forms: [String]
    }

    private var placementInput: PlacementInput {
        PlacementInput(word: word, sentence: draft.sentence, language: language, exactForm: exactForm,
                       forms: selectedMeaning.map { [$0.lemma] + $0.forms } ?? [])
    }

    private static func placement(for input: PlacementInput, packForms: [String: [String]]) -> VocabularySentenceForms.Placement? {
        let typed = input.exactForm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            return VocabularySentenceForms.locate(input.word, in: input.sentence, language: input.language,
                                                  forms: input.forms, dictionaryForms: packForms)
        }
        // A typed form is what the sentence writes, even when it is also the word itself.
        guard let found = VocabularySentenceForms.locate(typed, in: input.sentence, language: input.language,
                                                         dictionaryForms: packForms) else { return nil }
        return .init(sentenceForm: found.sentenceForm ?? typed, occurrence: found.occurrence,
                     count: found.count, display: found.display)
    }

    /// Finds the word in the sentence at once, then again with what installed packs know about
    /// the sentence's words when Apple's lemmatizer alone does not find it.
    private func locateInSentence(_ input: PlacementInput) async {
        placement = Self.placement(for: input, packForms: packForms)
        placedInput = input
        guard makingCards, placement == nil, !input.sentence.isEmpty, !input.word.isEmpty,
              let root = explicitPackRoot ?? packRoot else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let words = VocabularySentenceForms.words(in: [input.sentence, input.word, input.exactForm])
            let resolved = try await lookup.dictionaryForms(of: words, language: input.language, root: root)
            try Task.checkCancellation()
            packForms = resolved
            placement = Self.placement(for: input, packForms: resolved)
        } catch {}
    }

    /// The draft the cards would be made from.
    private var candidate: VocabularySetDraft {
        var candidate = draft
        candidate.term = term
        candidate.sentenceForm = placement?.sentenceForm
        candidate.occurrence = placement?.occurrence ?? 0
        candidate.productionSentence = nil
        candidate.productionForm = nil
        candidate.productionOccurrence = nil
        return candidate
    }

    /// The cards' preview, or why the sentence cannot make them. Nothing until there is a sentence.
    private var previewResult: Result<VocabularySetPreview, Error>? {
        guard makingCards, !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !draft.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !language.isEmpty else { return nil }
        var checked = candidate
        // The meaning is checked once entered; until then, check only the sentence.
        if checked.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { checked.meaning = "…" }
        if !VocabularyTerm.isLanguageCode(checked.meaningLanguage) { checked.meaningLanguage = language }
        return Result { try VocabularySet.preview(checked, cloze: addCloze) }
    }

    /// Whether the term is all the sentence says, apart from punctuation.
    nonisolated static func isWholeSentence(_ preview: VocabularySetPreview) -> Bool {
        preview.reading.allSatisfy { $0.styles.contains(.bold) || !$0.text.contains { $0.isLetter || $0.isNumber } }
    }

    private var previewIsValid: Bool {
        guard placedInput == placementInput, case .success? = previewResult else { return false }
        return true
    }

    private var exampleLookup: some View {
        Section("Examples") {
            if let lookupStatus {
                ProgressView(lookupStatus)
                Button("Cancel Search") { cancelLookup() }
            }
            if meaningChoices.count > 1 {
                // Swift 6.3 crashes when adapting the isolated method as a Binding setter.
                Picker("Dictionary meaning", selection: Binding(get: { meaningID }, set: { selectMeaning($0) })) {
                    Text("Choose a meaning").tag(nil as String?)
                    ForEach(meaningChoices) { choice in
                        Text("\(choice.headword) — \(choice.text)").tag(Optional(choice.id))
                    }
                }
            } else if let selectedMeaning {
                LabeledContent("Headword", value: selectedMeaning.headword)
            }
            if let selectedMeaning {
                if VocabularyExampleLookupPresentation.showsMissingDictionaryExample(for: selectedMeaning) {
                    Text(VocabularyExampleLookupPresentation.noDictionaryExample)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("vocabulary-dictionary-example-unavailable")
                } else {
                    Picker("Dictionary example", selection: Binding(get: { exampleID }, set: { selectExample($0) })) {
                        Text("Enter a sentence").tag(nil as Int?)
                        ForEach(selectedMeaning.examples) { example in
                            Text(example.sentence).tag(Optional(example.id))
                        }
                    }
                }
            }
            if let lookupMessage { Text(lookupMessage).foregroundStyle(.secondary) }
            switch VocabularyExampleLookupPresentation.generation(
                hasUsableDictionaryExample: hasUsableDictionaryExample, choiceCount: meaningChoices.count,
                hasSelectedMeaning: selectedMeaning != nil, capability: generationCapability) {
            case .hidden: EmptyView()
            case .offer:
                Button("Generate Example", action: generateExample).disabled(lookupStatus != nil)
            case let .unavailable(explanation):
                Text(explanation).foregroundStyle(.secondary)
                    .accessibilityIdentifier("vocabulary-generation-unavailable")
            }
        }
    }

    private var hasUsableDictionaryExample: Bool {
        guard let selectedMeaning else { return false }
        return firstUsableExample(for: selectedMeaning) != nil
    }

    private func firstUsableExample(for choice: VocabularyExampleLookup.Meaning) -> VocabularyExampleLookup.Example? {
        choice.examples.first { example in
            let input = PlacementInput(word: word, sentence: example.sentence, language: language,
                                       exactForm: example.form ?? "", forms: [choice.lemma] + choice.forms)
            guard let found = Self.placement(for: input, packForms: packForms) else { return false }
            let candidate = VocabularySetDraft(term: .init(language: language, expression: word),
                meaning: choice.text, meaningLanguage: draft.meaningLanguage, sentence: example.sentence,
                occurrence: found.occurrence, sentenceForm: found.sentenceForm)
            return (try? VocabularySet.preview(candidate, cloze: addCloze)) != nil
        }
    }

    private func cancelLookup() {
        lookupTask?.cancel()
        lookupTask = nil
        lookupStatus = nil
    }

    private var pairsLibrary: (any LibraryLanguagePairs)? { deckManager as? any LibraryLanguagePairs }

    private var learningLanguageChoices: [String] {
        Self.learningLanguageChoices(pairs: languagePairs, knownWordLanguages: knownWordLanguages)
    }

    /// The learning languages Add Word offers: the paired ones from Known Words → Languages, or,
    /// with no pairs, the languages that already have words in Known Words. With neither, the
    /// picker offers every language.
    nonisolated static func learningLanguageChoices(pairs: [LanguagePair], knownWordLanguages: [String]) -> [String] {
        pairs.isEmpty ? knownWordLanguages : pairs.map(\.learningLanguage)
    }

    /// Languages with a known, learning, or unfamiliar word, by name.
    nonisolated static func knownWordLanguages(_ statuses: [VocabularyStatus]) -> [String] {
        Set(statuses.compactMap { status -> String? in
            switch status.state {
            case .known, .learning, .unfamiliar: status.term.language
            case .ignored, .unassessed: nil
            }
        }).sorted(by: languagesByName)
    }

    private func loadLanguageChoices() async {
        languagePairs = (try? await pairsLibrary?.languagePairs()) ?? []
        // Statuses are cached by the library, so this is cheap after Known Words or Reading Mode used them.
        if languagePairs.isEmpty, knownWordLanguages.isEmpty,
           let statuses = try? await vocabulary.vocabularyStatuses(language: nil) {
            knownWordLanguages = Self.knownWordLanguages(statuses)
        }
    }

    private func resetLookup() {
        cancelLookup()
        meaningChoices = []
        meaningID = nil
        exampleID = nil
        generationCapability = nil
        lookupMessage = nil
    }

    private func findExamples() {
        resetLookup()
        let root = explicitPackRoot ?? packRoot
        let expression = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLanguage = language
        let meaningLanguage = draft.meaningLanguage
        lookupStatus = "Finding local examples…"
        lookupTask = Task {
            do {
                let choices = if let root {
                    try await lookup.meanings(for: expression, language: targetLanguage, meaningLanguage: meaningLanguage, root: root)
                } else { [VocabularyExampleLookup.Meaning]() }
                let capability = await lookup.generationAvailability(language: targetLanguage)
                try Task.checkCancellation()
                meaningChoices = choices
                if let automatic = VocabularyExampleLookupPresentation.automaticMeaningID(in: choices) { selectMeaning(automatic) }
                else if let message = VocabularyExampleLookupPresentation.message(for: choices) { lookupMessage = message }
                generationCapability = capability
                lookupStatus = nil
            } catch {
                guard !Task.isCancelled else { return }
                lookupMessage = error.localizedDescription
                lookupStatus = nil
            }
        }
    }

    private func selectMeaning(_ id: String?) {
        meaningID = id
        exampleID = nil
        lookupMessage = nil
        if draft.sentence == sourcedSentence {
            draft.sentence = ""
            exactForm = ""
            draft.source = nil
        }
        guard let choice = selectedMeaning else { return }
        draft.meaning = choice.text
        if draft.sentence.isEmpty, let example = firstUsableExample(for: choice) {
            selectExample(example.id)
        }
    }

    private func selectExample(_ id: Int?) {
        exampleID = id
        lookupMessage = nil
        guard let example = selectedMeaning?.examples.first(where: { $0.id == id }) else {
            if draft.sentence == sourcedSentence {
                draft.sentence = ""
                exactForm = ""
                draft.source = nil
            }
            return
        }
        applyExample(sentence: example.sentence, form: example.form, source: example.citation)
        let input = PlacementInput(word: word, sentence: example.sentence, language: language, exactForm: example.form ?? "",
                                   forms: selectedMeaning.map { [$0.lemma] + $0.forms } ?? [])
        if Self.placement(for: input, packForms: packForms) == nil {
            lookupMessage = "Enter the form this sentence uses in Form in sentence."
        }
    }

    private func applyExample(sentence: String, form: String?, source: String?) {
        sourcedSentence = sentence
        sourcedWord = word
        draft.sentence = sentence
        exactForm = form ?? ""
        draft.source = source
    }

    private func generateExample() {
        let choice = selectedMeaning
        let target = ContextTarget(expression: word, language: language, meaning: draft.meaning,
                                   forms: choice.map { [$0.lemma] + $0.forms } ?? [])
        let originalSentence = draft.sentence
        lookupMessage = nil
        lookupStatus = "Generating example…"
        lookupTask = Task {
            do {
                guard let result = try await lookup.generate(target: target),
                      let found = VocabularySentenceForms.locate(target.expression, in: result.sentence,
                                                                 language: target.language, forms: target.forms),
                      found.count == 1 else {
                    try Task.checkCancellation()
                    lookupMessage = "No usable example was generated. Try again or enter a sentence."
                    lookupStatus = nil
                    return
                }
                try Task.checkCancellation()
                guard draft.sentence == originalSentence, draft.meaning == target.meaning else {
                    lookupStatus = nil
                    return
                }
                if draft.meaning.isEmpty, let meaning = result.meaning {
                    draft.meaning = meaning
                    if draft.meaningLanguage != language { draft.meaningLanguage = language }
                }
                applyExample(sentence: result.sentence, form: found.sentenceForm, source: "Generated by Apple Intelligence")
                lookupStatus = nil
            } catch {
                guard !Task.isCancelled else { return }
                lookupMessage = error.localizedDescription
                lookupStatus = nil
            }
        }
    }

    private func restoreLegacyDraft() async {
        let startedWith = word
        guard startedWith.isEmpty || startedWith == editorDraftSeed?.term.expression else { return }
        let name: String
        if let seed = editorDraftSeed, !startedWith.isEmpty {
            let key = "\(seed.term.expression)||\(seed.deckID?.uuidString ?? "")"
            let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            name = "draft-\(digest).json"
        } else {
            name = "draft.json"
        }
        guard let root = explicitPackRoot ?? packRoot,
              let browsing = deckManager as? any LibraryBrowsing,
              let libraryID = try? await browsing.libraryID(),
              let data = try? Data(contentsOf: root.appendingPathComponent(".learn-in-context/\(libraryID)/\(name)")),
              let saved = try? JSONDecoder().decode(LegacyContextDraft.self, from: data),
              !saved.target.expression.isEmpty, word == startedWith, !Task.isCancelled,
              !UserDefaults.standard.bool(forKey: "recovered-context-draft-\(saved.groupID)") else { return }
        recoveredDraftID = saved.groupID
        word = saved.target.expression
        language = saved.target.language
        if let deckID = saved.deckID, deckOptions.contains(where: { $0.id == deckID }) { draft.deckID = deckID }
        if let example = saved.examples.first(where: { $0.isSelected && !$0.needsMeaningCheck }) {
            let form = VocabularySentenceForms.locate(word, in: example.sentence, language: language,
                                                      forms: saved.target.forms)?.sentenceForm
            let source = [example.provenance.sourceName, example.provenance.attribution, example.provenance.sourceURL]
                .compactMap { $0 }.joined(separator: " · ")
            applyExample(sentence: example.sentence, form: form, source: source)
            draft.meaning = example.meaning ?? saved.target.meaning
        } else {
            draft.meaning = saved.target.meaning
            draft.sentence = saved.sourceSentence
        }
        if !draft.meaning.isEmpty { draft.meaningLanguage = language }
    }

    private var intentionPicker: some View {
        Picker("Add word", selection: $makingCards) {
            Text("Mark Known").tag(false)
            Text("Create Cards").tag(true)
        }
        .labelsHidden()
        .accessibilityIdentifier("vocabulary-set-mode")
    }

    /// The word or phrase as entered: the set is about *take off*, even when its sentence says "took … off".
    private var term: VocabularyTerm {
        let sameTerm = language == draft.term.language
            && VocabularyTerm.normalized(word) == VocabularyTerm.normalized(draft.term.expression)
        return .init(language: language, expression: word,
                     sense: selectedMeaning.flatMap { meaningChoices.count > 1 ? $0.text : nil }
                        ?? (sameTerm ? draft.term.sense : nil),
                     lemma: selectedMeaning?.lemma ?? (sameTerm ? draft.term.lemma : nil))
    }

    private var matchingInput: VocabularySetDraft? {
        guard makingCards, previewIsValid, !draft.meaning.isEmpty else { return nil }
        return candidate
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            if makingCards {
                guard previewIsValid else { return }
                let submitted = candidate
                if let matchingSetID {
                    try await vocabulary.appendVocabularyExample(submitted, to: matchingSetID, exampleID: saveID,
                                                                 recognition: addRecognition, cloze: addCloze)
                } else {
                    _ = try await vocabulary.createVocabularyExample(submitted, id: saveID,
                                                                     recognition: addRecognition, cloze: addCloze)
                }
                preferredMeaningLanguage = draft.meaningLanguage
                if let recoveredDraftID {
                    UserDefaults.standard.set(true, forKey: "recovered-context-draft-\(recoveredDraftID)")
                }
            } else {
                // A reading judgment applies to the word in every meaning.
                _ = try await vocabulary.setVocabularyJudgment(.known, for: term.withoutSense, changeID: saveID)
            }
            activeLanguage = language
            await onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

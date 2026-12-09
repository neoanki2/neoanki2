#if os(iOS)
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiDeckBuilderCore
import NeoAnkiFeatures
import PoemDeckBuilder
import ProseDeckBuilder
import NeoAnkiSharedUI
import SwiftUI
import UniformTypeIdentifiers

struct ItemTypesMobileView: View {
    @Environment(\.mobileUITestFixtures) private var fixtures
    @Bindable var model: MobileAppModel
    @State private var studioModel: ItemTypesFeatureModel?

    init(model: MobileAppModel) {
        self.model = model
        _studioModel = State(initialValue: model.features.makeItemTypesModel().map { studio in
            if case let .deck(deckID, _) = model.selectedScope { studio.creationDeckID = deckID }
            return studio
        })
    }

    var body: some View {
        if let studioModel {
            ItemTypeStudioCatalogMobileView(
                model: studioModel,
                reloadLibrary: { try await model.reload() },
                prepareCatalog: {
                    try? await fixtures?.prepareStudio()
                }
            )
        } else {
            ContentUnavailableView(
                "Item Type Studio Unavailable",
                systemImage: "square.stack.3d.up.slash",
                description: Text("This library does not support protected Item Type editing.")
            )
        }
    }
}

private struct MobileImportPreview: Identifiable {
    var id = UUID()
    let url: URL
    let sourceName: String
    let bytes: Int64
    let payload: ImportPayload?
    /// Row-level problems from the preview parse or a failed import attempt.
    var issues: ImportValidationFailure?
    /// Rows a completed import left out because they already exist.
    var skipped: ImportReport?
}

struct TransferToolsView: View {
    @Bindable var model: MobileAppModel
    @State private var isChoosingFile = false
    @State private var isWorking = false
    @State private var importDeckID: UUID?
    @State private var importTypeID: UUID?
    @State private var importTypes: [ItemType] = []
    @State private var skipsExistingItems = false
    @State private var showImportTypeChooser = false
    @State private var pendingImport: MobileImportPreview?
    @State private var stagedDirectory: URL?
    @State private var progressMessage: String?
    @State private var errorMessage: String?
    @State private var libraryBackup: LibraryBackupFeatureModel?

    private var backupTestingDirectory: URL? {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains("-NeoAnkiUITestingReset"),
              process.environment["NEOANKI_TEST_BACKUP_FIXTURE"] == "1" else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("ui-test-backups", isDirectory: true)
    }

    var body: some View {
        List {
            Section("Import") {
                Button { isChoosingFile = true } label: { Label("Choose File", systemImage: "square.and.arrow.down") }
                Text("JSON, CSV, and .neodeck").font(.footnote).foregroundStyle(.secondary)
                if isWorking { ProgressView("Preparing preview…") }
                if let progressMessage { Label(progressMessage, systemImage: "checkmark.circle") }
            }
            Section("Export") {
                if model.decks.isEmpty { Text("Create a deck to export its items.").foregroundStyle(.secondary) }
                ForEach(model.decks) { deck in
                    NavigationLink { ExportDeckView(model: model, deck: deck) } label: { Label(deck.name, systemImage: "square.and.arrow.up") }
                }
            }
            if let libraryBackup {
                Section("Library Backup") {
                    LibraryBackupControls(model: libraryBackup, testingDirectory: backupTestingDirectory)
                }
            }
        }
        .task { if libraryBackup == nil { libraryBackup = model.makeLibraryBackupModel() } }
        .disabled(isWorking)
        .navigationTitle("Transfer")
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.json, .commaSeparatedText, .neoDeck]) { result in
            Task { await preparePreview(result) }
        }
        .sheet(item: $pendingImport, onDismiss: cleanupPreview) { preview in
            NavigationStack {
                List {
                    Section("Source") {
                        LabeledContent("File", value: preview.sourceName)
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: preview.bytes, countStyle: .file))
                        LabeledContent("Format", value: preview.url.pathExtension.uppercased())
                    }
                    if let payload = preview.payload {
                        Section("Destination") {
                            Picker("Deck", selection: $importDeckID) {
                                Text("Unassigned").tag(UUID?.none)
                                ForEach(model.decks) { Text($0.name).tag(Optional($0.id)) }
                            }
                            if preview.url.pathExtension.lowercased() == "csv" {
                                Picker("Item type", selection: $importTypeID) {
                                    Text("Choose a type").tag(UUID?.none)
                                    ForEach(importTypes) { Text($0.name).tag(Optional($0.id)) }
                                }
                                Button("Use another type…") { showImportTypeChooser = true }
                            }
                        }
                        Section {
                            Toggle("Skip items that already exist", isOn: $skipsExistingItems)
                                .disabled(preview.skipped != nil)
                                .accessibilityIdentifier("mobileImportSkipExisting")
                        } header: {
                            Text("Duplicates")
                        } footer: {
                            Text(skipsExistingItems
                                 ? "Rows whose content matches an item of the same type are left out and listed after the import."
                                 : "Every row is added as a new item. Importing the same file again creates duplicates.")
                        }
                        if let skipped = preview.skipped {
                            Section("Skipped Rows") { ImportSkippedRowList(report: skipped) }
                        }
                        Section("Preview") {
                            LabeledContent("Item Type", value: payload.itemTypeName)
                            LabeledContent("Items", value: payload.rows.count.formatted())
                            ForEach(Array(payload.rows.prefix(5).enumerated()), id: \.offset) { index, row in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Item \(index + 1)").font(.caption).foregroundStyle(.secondary)
                                    ForEach(row.fieldValues.keys.sorted(), id: \.self) { key in
                                        Text(row.fieldValues[key] ?? "").lineLimit(3)
                                    }
                                }
                            }
                        }
                    } else {
                        Section { Text("This package includes its decks, item types, and media. It will be checked before importing into your library.") }
                    }
                    if let issues = preview.issues {
                        Section {
                            ImportIssueList(failure: issues)
                        } header: {
                            Text("Problems")
                        } footer: {
                            Text("Fix these rows in the file, then choose it again.")
                        }
                        if isRowErrorScenario {
                            Button("Use Fixed File") { Task { await loadRowErrorFixture(fixed: true) } }
                                .accessibilityIdentifier("use-fixed-import-fixture")
                        }
                    }
                    if isWorking { ProgressView("Importing…") }
                }
                .navigationTitle("Review Import").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let skipped = preview.skipped {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { progressMessage = skipped.summary; cleanupPreview(); pendingImport = nil }
                                .accessibilityIdentifier("finishMobileImport")
                        }
                    } else {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cleanupPreview(); pendingImport = nil }.disabled(isWorking) }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Import") { Task { await importPreview(preview) } }
                                .disabled(isWorking || preview.issues != nil)
                                .accessibilityIdentifier("confirmMobileImport")
                        }
                    }
                }
                .interactiveDismissDisabled(isWorking)
                .task(id: importDeckID) {
                    let deckID = importDeckID
                    do {
                        let choices = try await model.authoringChoices(for: deckID)
                        guard deckID == importDeckID else { return }
                        importTypes = choices.itemTypes
                        if !importTypes.contains(where: { $0.id == importTypeID }) { importTypeID = choices.automaticItemTypeID }
                    } catch { errorMessage = error.localizedDescription }
                }
                .sheet(isPresented: $showImportTypeChooser) {
                    ItemTypeChooserView(model: model.features.makeTypeChooser(deckID: importDeckID)) { type in
                        importTypes = (try? await model.authoringChoices(for: importDeckID).itemTypes) ?? []
                        importTypeID = type.id
                    }
                }
            }
        }
        .alert("Import Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "Please verify the file and try again.") }
        .task {
            let process = ProcessInfo.processInfo
            let scenario = process.environment["NEOANKI_TEST_SCENARIO"] ?? ""
            if process.arguments.contains("-NeoAnkiUITestingReset"), ["mobile-transfer", "mobile-transfer-error"].contains(scenario) {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("Sample.json")
                do {
                    let source = scenario == "mobile-transfer-error" ? "invalid JSON" : #"{"itemType":"Basic","rows":[{"Front":"Imported question","Back":"Imported answer"}]}"#
                    try Data(source.utf8).write(to: file)
                    await preparePreview(.success(file))
                    try? FileManager.default.removeItem(at: file)
                } catch { errorMessage = MobileAppModel.message(for: error) }
            }
            if isRowErrorScenario { await loadRowErrorFixture(fixed: false) }
        }
    }

    private var isRowErrorScenario: Bool {
        let process = ProcessInfo.processInfo
        return process.arguments.contains("-NeoAnkiUITestingReset")
            && process.environment["NEOANKI_TEST_SCENARIO"] == "mobile-transfer-row-errors"
    }

    /// Reset-only fixture for the import failure, fix, and retry journey. The
    /// fixed file stands in for choosing a corrected copy in the Files app.
    private func loadRowErrorFixture(fixed: Bool) async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Rows.json")
        let rows = fixed
            ? #"[{"Front":"Row one","Back":"One"},{"Front":"Row two","Back":"Two"},{"Front":"Row three","Back":"Three"}]"#
            : #"[{"Front":"Row one","Back":"One"},{"Front":"Row two"},{"Front":"Row three","Back":"Three","Notes":"Not a field"}]"#
        do {
            try Data(#"{"itemType":"Basic","rows":"#.utf8 + Data(rows.utf8) + Data("}".utf8)).write(to: file)
            // Replacing the reviewed file keeps the same sheet on screen.
            cleanupPreview()
            await preparePreview(.success(file))
            try? FileManager.default.removeItem(at: file)
        } catch { errorMessage = MobileAppModel.message(for: error) }
    }

    private func preparePreview(_ result: Result<URL, Error>) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let source = try result.get()
            let accessed = source.startAccessingSecurityScopedResource()
            defer { if accessed { source.stopAccessingSecurityScopedResource() } }
            let fileExtension = source.pathExtension.lowercased()
            guard ["json", "csv", PortableDeck.fileExtension].contains(fileExtension),
                  try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw PortableDeckError.invalidPackage("Choose a .neodeck, .json, or .csv file.")
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staged = folder.appendingPathComponent(source.lastPathComponent)
            do {
                try FileManager.default.copyItem(at: source, to: staged)
                let payload: ImportPayload?
                switch staged.pathExtension.lowercased() {
                case "json": payload = try JSONImportAdapter().parseCollectingRowIssues(Data(contentsOf: staged))
                case "csv": payload = try CSVImportAdapter(itemTypeName: "Imported").parseCollectingRowIssues(Data(contentsOf: staged))
                default: payload = nil
                }
                let size = Int64((try staged.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                stagedDirectory = folder
                let issues = payload.flatMap { payload in
                    payload.rowIssues.isEmpty ? nil
                        : ImportValidationFailure(issues: payload.rowIssues, rowCount: payload.rows.count + payload.rowIssues.count)
                }
                pendingImport = MobileImportPreview(id: pendingImport?.id ?? UUID(), url: staged,
                                                    sourceName: source.lastPathComponent, bytes: size,
                                                    payload: payload, issues: issues)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } catch { errorMessage = MobileAppModel.message(for: error) }
    }

    private func importPreview(_ preview: MobileImportPreview) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let url = preview.url
            let report: ImportReport
            switch url.pathExtension.lowercased() {
            case "json":
                report = try await model.importItems(Data(contentsOf: url), format: .json, itemTypeID: nil,
                                                     deckID: importDeckID, skipsExistingItems: skipsExistingItems)
            case "csv":
                guard let type = importTypes.first(where: { $0.id == importTypeID }) else { throw DatabaseError.invalidItemType("Choose an item type for this CSV file.") }
                report = try await model.importItems(Data(contentsOf: url), format: .csv(itemTypeName: type.name),
                                                     itemTypeID: type.id, deckID: importDeckID,
                                                     skipsExistingItems: skipsExistingItems)
            case PortableDeck.fileExtension:
                report = ImportReport(importedCount: try await model.importPortableDeck(from: url, conflict: .useMatchingSchema).itemCount)
            default: throw PortableDeckError.invalidPackage("Choose a .neodeck, .json, or .csv file.")
            }
            if !report.skippedRows.isEmpty {
                // Keep the review open so the skipped rows can be checked.
                pendingImport?.skipped = report
                return
            }
            progressMessage = report.summary
            cleanupPreview(); pendingImport = nil
        } catch let failure as ImportValidationFailure {
            // Keep the review open so every row-level problem stays visible.
            pendingImport?.issues = failure
        } catch { cleanupPreview(); pendingImport = nil; errorMessage = MobileAppModel.message(for: error) }
    }

    private func cleanupPreview() {
        if let stagedDirectory { try? FileManager.default.removeItem(at: stagedDirectory) }
        stagedDirectory = nil
    }
}

private struct ExportDeckView: View {
    @Bindable var model: MobileAppModel
    let deck: DeckSummary
    @State private var document: PortableDeckDocument?
    @State private var isExporting = false
    @State private var isPreparing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Deck") { LabeledContent("Name", value: deck.name); LabeledContent("Items", value: deck.itemCount.formatted()) }
            Section {
                Button("Prepare Export", systemImage: "square.and.arrow.up") { Task { await prepare() } }.disabled(isPreparing)
                if isPreparing { ProgressView("Preparing export…") }
            } footer: { Text("A .neodeck file includes study content, item types, and media. Review history and personal recordings stay in your library.") }
        }
        .navigationTitle("Export Deck")
        .fileExporter(isPresented: $isExporting, document: document, contentType: .neoDeck, defaultFilename: "\(deck.name).neodeck") { result in
            if case let .failure(error) = result { errorMessage = MobileAppModel.message(for: error) }
            document = nil
        }
        .alert("Export Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "Please try again.") }
    }

    private func prepare() async {
        isPreparing = true
        defer { isPreparing = false }
        do {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("neodeck")
            try await model.exportDeck(id: deck.id, to: temporary)
            document = PortableDeckDocument(data: try Data(contentsOf: temporary))
            try? FileManager.default.removeItem(at: temporary)
            isExporting = true
        } catch { errorMessage = MobileAppModel.message(for: error) }
    }
}

private struct PortableDeckDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.neoDeck] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct SyncIssuesMobileView: View {
    @Bindable var model: MobileAppModel
    var body: some View {
        SyncIssuesView(issues: model.syncIssues, actions: SyncIssueActions(
            retry: { await model.retrySyncIssue(id: $0) },
            dismiss: { await model.dismissSyncIssue(id: $0) },
            restore: { try await model.restoreSyncConflict(id: $0) }
        ))
    }
}

struct MissingMediaMobileView: View {
    let model: MobileAppModel
    @State private var check: MissingMediaCheckModel?
    var body: some View {
        Group {
            if let check { MissingMediaCheckView(model: check) }
            else { ProgressView() }
        }
        .task {
            guard check == nil else { return }
            let created = model.makeMissingMediaCheck()
            check = created
            await created.check()
        }
    }
}

struct PoemBuilderMobileHost: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    @State private var errorMessage: String?
    @State private var isImporting = false

    var body: some View {
        PoemDeckBuilderView(
            rootDecks: model.decks.filter { $0.parentID == nil }.map {
                DeckBuilderDeckOption(id: $0.id, name: $0.name)
            },
            onPrepared: { creation in
                guard !isImporting else { return }
                isImporting = true
                Task {
                    defer { isImporting = false }
                    do {
                        _ = try await model.createGeneratedDeck(creation.prepared,
                            parentDeckID: creation.parentDeckID, context: creation.command)
                        dismiss()
                    } catch { errorMessage = MobileAppModel.message(for: error) }
                }
            },
            onCancel: { dismiss() }
        )
        .disabled(isImporting)
        .navigationBarBackButtonHidden(isImporting)
        .interactiveDismissDisabled(isImporting)
        .overlay {
            if isImporting {
                ProgressView("Importing deck…")
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("builderImportProgress")
            }
        }
        .alert("Could Not Add Deck", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "Please try again.") }
    }
}

struct ProseBuilderMobileHost: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    @State private var errorMessage: String?
    @State private var isImporting = false

    var body: some View {
        ProseDeckBuilderView(
            rootDecks: model.decks.filter { $0.parentID == nil }.map {
                DeckBuilderDeckOption(id: $0.id, name: $0.name)
            },
            onPrepared: { creation in
                guard !isImporting else { return }
                isImporting = true
                Task {
                    defer { isImporting = false }
                    do {
                        _ = try await model.createGeneratedDeck(creation.prepared,
                            parentDeckID: creation.parentDeckID, context: creation.command)
                        dismiss()
                    } catch { errorMessage = MobileAppModel.message(for: error) }
                }
            },
            onCancel: { dismiss() }
        )
        .disabled(isImporting)
        .navigationBarBackButtonHidden(isImporting)
        .interactiveDismissDisabled(isImporting)
        .overlay {
            if isImporting {
                ProgressView("Importing deck…")
                    .padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityIdentifier("builderImportProgress")
            }
        }
        .alert("Could Not Add Deck", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }
}

struct VocabularyToolsView: View {
    @Bindable var model: MobileVocabularyLibraryModel
    @State private var isImporting = false

    private var hasPacks: Bool { !model.installedPacks.isEmpty || !model.sync.catalog.isEmpty }

    var body: some View {
        Group {
            if model.isLoading {
                ProgressView("Loading installed packs…")
            } else if !hasPacks {
                ContentUnavailableView {
                    Label("No Vocabulary Packs", systemImage: "books.vertical")
                } description: {
                    Text(model.sync.isEnabled ? "Install a .neovocab package. Packs from your other devices appear here after their upload finishes." : "Install a .neovocab package, or enable iCloud sync in Settings to download packs from your other devices.")
                    if let error = model.sync.catalogError { Text(error).foregroundStyle(.red) }
                    if model.sync.isRefreshing { ProgressView("Refreshing dictionary catalog…") }
                } actions: {
                    VStack(spacing: 12) {
                        Button {
                            isImporting = true
                        } label: {
                            Text("Install Pack…").frame(minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .neoAnkiMobilePrimaryActionTint()
                        .disabled(model.isImporting)

                        if model.sync.isEnabled {
                            Button {
                                Task { await model.sync.refresh() }
                            } label: {
                                Text(model.sync.catalogError == nil ? "Refresh from iCloud" : "Retry iCloud Sync")
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .disabled(model.sync.isRefreshing)
                        }
                    }
                }
            } else {
                VocabularyPackCloudList(model: model.sync) { await model.load() }
            }
        }
        .navigationTitle("Vocabulary Packs")
        .toolbar {
            if !model.isLoading && hasPacks {
                if model.sync.isEnabled {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.sync.refresh() } }
                            .disabled(model.sync.isRefreshing)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Install Pack", systemImage: "plus") { isImporting = true }
                        .disabled(model.isImporting)
                }
            }
        }
        .overlay { if model.isImporting { ProgressView("Copying and validating…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .task { await model.load() }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.neoVocabularyPack],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first { Task { await model.install(from: url) } }
        }
        .alert("Could Not Update Vocabulary Packs", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.errorMessage ?? "Please try again.") }
    }
}

private extension UTType {
    static let neoDeck = UTType(exportedAs: "com.neoanki2.portable-deck", conformingTo: .data)
    static let neoVocabularyPack = UTType(exportedAs: "com.neoanki2.neovocab", conformingTo: .package)
}
#endif

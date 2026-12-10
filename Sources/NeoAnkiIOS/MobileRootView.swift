import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiVocabularyKit
import SwiftUI

#if os(iOS)
import UIKit
private struct OpenWordCaptureKey: EnvironmentKey {
    static let defaultValue: @MainActor (UUID?) -> Void = { _ in }
}
private extension EnvironmentValues {
    var openWordCapture: @MainActor (UUID?) -> Void {
        get { self[OpenWordCaptureKey.self] }
        set { self[OpenWordCaptureKey.self] = newValue }
    }
}
public struct MobileRootView: View {
    @Bindable var model: MobileAppModel
    @State private var fixtureError: String?
    @State private var showsWordCapture = false
    @State private var wordCaptureDeckID: UUID?
    @State private var fixturesReady = false
    @State private var retriedFailureFixture = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.mobileUITestFixtures) private var fixtures
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("mobile-conceals-answers") private var concealsAnswers = true
    @State private var vocabularyLibrary: MobileVocabularyLibraryModel
    @State private var navigation: MobileNavigationState
    private let vocabularyRootURL: URL

    public init(model: LibraryFeatureModel, vocabularyRootURL: URL, packCloudTransport: (any VocabularyPackCloudTransport)? = nil) {
        self.model = model
        self.vocabularyRootURL = vocabularyRootURL
        _vocabularyLibrary = State(initialValue: MobileVocabularyLibraryModel(rootURL: vocabularyRootURL, cloudTransport: packCloudTransport))
        _navigation = State(initialValue: MobileNavigationState(library: model))
    }

    public var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("-NeoAnkiUITestingReset"),
               ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "mobile-load-error",
               !retriedFailureFixture {
                libraryRecovery(message: "Your library could not be opened. Try again to reconnect to your saved items.")
            } else {
            switch model.loadState {
            case .loading:
                ProgressView("Opening your library…")
            case .ready:
                if ["mobile-redesign", "mobile-vocabulary", "mobile-item-lookup"].contains(ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] ?? ""), !fixturesReady {
                    ProgressView("Preparing visual fixtures…")
                } else {
                    MobileTabView(model: model, navigation: navigation, vocabularyLibrary: vocabularyLibrary)
                }
            case let .failed(error):
                libraryRecovery(message: error.message)
            }
            }
        }
        .safeAreaInset(edge: .top) {
            if let message = model.recoveryMessage {
                HStack {
                    Text(message).font(.footnote)
                    Button("Refresh") { Task { await model.refresh() } }
                }.padding().background(.regularMaterial)
            }
        }
        .tint(SharedDesignSystem.mobileTint(for: colorScheme))
        .environment(\.vocabularyPackRootURL, vocabularyRootURL)
        .environment(\.mediaRecovery, MediaRecoveryActions(
            availability: { [model] in await model.syncMediaAvailability(hashes: $0) },
            request: { [model] in await model.requestSyncMedia(hashes: $0) }
        ))
        .environment(\.openWordCapture, { deckID in
            wordCaptureDeckID = deckID
            showsWordCapture = true
        })
        .sheet(isPresented: $showsWordCapture, onDismiss: { Task { await vocabularyLibrary.load() } }) {
            if let vocabulary = model.features.personalVocabulary {
                let refresh: @MainActor () async -> Void = { await model.authoringDidCommit() }
                VocabularyComposerView(vocabulary: vocabulary, decks: model.features.vocabularyDecks, startsCreating: true,
                                       deckID: wordCaptureDeckID, packRoot: vocabularyRootURL,
                                       makeCustomCapture: {
                                           model.features.makeWordCapture(rootURL: vocabularyRootURL, onSaved: refresh)
                                       }, onSaved: refresh)
                    .dynamicTypeSize(dynamicTypeSize)
            }
        }
        .alert("Visual Fixture Failed", isPresented: Binding(get: { fixtureError != nil }, set: { if !$0 { fixtureError = nil } })) {
            Button("OK") { fixtureError = nil }
        } message: { Text(fixtureError ?? "") }
        .onAppear { model.concealsAnswers = concealsAnswers }
        .onChange(of: model.concealsAnswers) { _, value in concealsAnswers = value }
        .task(id: model.syncEnabled) { vocabularyLibrary.sync.setEnabled(model.syncEnabled) }
        .task(id: model.activeStudy?.sessionScope ?? model.dueCounts.activeScope) {
            await model.prioritizeSyncMedia(in: model.activeStudy?.sessionScope ?? model.dueCounts.activeScope)
        }
        .task(id: model.syncEnabled && scenePhase == .active) {
            guard model.syncEnabled, scenePhase == .active else { return }
            // SyncService currently exposes status as a query. Preserve its
            // status indicator without coupling it to full-library polling.
            while !Task.isCancelled {
                await model.refreshSyncStatus()
                do { try await Task.sleep(for: .seconds(10)) }
                catch { return }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await vocabularyLibrary.sync.refresh() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.dueCounts.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.dueCounts.invalidate()
        }
        .task {
            await model.bootstrap()
            #if DEBUG
            do { try MobileImageAttachmentUITestFixture.seedIfRequested() }
            catch { fixtureError = MobileAppModel.message(for: error) }
            #endif
            if ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "fit-study-area" {
                do {
                    try await fixtures?.prepareFitStudyArea()
                    await model.refresh()
                    await model.beginStudy(scope: .allDecks, title: "All Decks")
                } catch {
                    fixtureError = MobileAppModel.message(for: error)
                    await model.refresh()
                }
            } else if ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "grammar-exercise" {
                do {
                    try await fixtures?.prepareGrammarExercise()
                    await model.refresh()
                    await model.beginStudy(scope: .allDecks, title: "All Decks")
                } catch {
                    fixtureError = MobileAppModel.message(for: error)
                }
            } else if ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] == "mobile-redesign" {
                do { try await fixtures?.prepareRedesign(); await model.refresh() }
                catch { fixtureError = MobileAppModel.message(for: error); await model.refresh() }
                fixturesReady = true
            } else if ["mobile-vocabulary", "mobile-item-lookup"].contains(ProcessInfo.processInfo.environment["NEOANKI_TEST_SCENARIO"] ?? "") {
                do { try await fixtures?.prepareVocabulary(vocabularyLibrary); await model.refresh() }
                catch { fixtureError = MobileAppModel.message(for: error) }
                fixturesReady = true
            }
            // Availability owns a foreground-only timer for the next due time
            // or study-day boundary; no full-library polling is needed.
        }
    }

    private func libraryRecovery(message: String) -> some View {
        ContentUnavailableView {
            Label("Could Not Open NeoAnki2", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button {
                retriedFailureFixture = true
                Task { await model.bootstrap() }
            } label: { Text("Try Again").frame(minHeight: 44) }
            .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint()
            .controlSize(.large)
        }
    }
}

private struct MobileTabView: View {
    @Bindable var model: MobileAppModel
    @Bindable var navigation: MobileNavigationState
    @Bindable var vocabularyLibrary: MobileVocabularyLibraryModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.neoAnkiAccessibilityReduceMotionOverride) private var reduceMotionOverride

    private var usesSidebar: Bool {
        MobileShellLayout(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                          isRegularWidth: horizontalSizeClass == .regular) == .sidebar
    }

    private func updateLayout() {
        navigation.updateLayout(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                                isRegularWidth: horizontalSizeClass == .regular)
    }

    var body: some View {
        // Keep one TabView and its stacks mounted as the sidebar appears or
        // disappears. A nested split view merges the stacks' navigation bars.
        HStack(spacing: 0) {
            if usesSidebar {
            VStack(alignment: .leading, spacing: 0) {
                Text("NeoAnki2").font(.title2.weight(.semibold)).padding(20)
                List(AppSection.allCases) { section in
                    Button { navigation.selection = section } label: {
                        Label(section.title, systemImage: section.symbol)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("top-level-\(section.title.lowercased())")
                    .listRowBackground(navigation.selection == section ? Color.accentColor.opacity(0.14) : Color.clear)
                    .accessibilityAddTraits(navigation.selection == section ? .isSelected : [])
                }
                .listStyle(.sidebar)
            }
            .frame(width: dynamicTypeSize.isAccessibilitySize ? 320 : 260)
            }
            TabView(selection: $navigation.selection) {
                ForEach(AppSection.allCases) { section in
                    destination(section)
                        .dynamicTypeSize(dynamicTypeSize)
                        .frame(maxWidth: usesSidebar ? 900 : .infinity)
                        .frame(maxWidth: .infinity)
                        .tabItem { Label(section.title, systemImage: section.symbol) }
                        .tag(section)
                }
            }
            .toolbar(usesSidebar ? .hidden : .visible, for: .tabBar)
        }
        .onAppear(perform: updateLayout)
        .onChange(of: horizontalSizeClass) { _, _ in updateLayout() }
        .tint(SharedDesignSystem.mobileTint(for: colorScheme))
        .fullScreenCover(isPresented: Binding(
            get: { model.activeStudy != nil },
            set: { if !$0 { model.activeStudy = nil } }
        )) {
            ActiveStudyPresentation(model: model)
                .dynamicTypeSize(dynamicTypeSize)
                .environment(\.neoAnkiAccessibilityReduceMotionOverride, reduceMotionOverride)
        }
        .onChange(of: model.activeStudy == nil) { _, isDismissed in
            if isDismissed {
                Task { await model.endStudy() }
            }
        }
    }

    @ViewBuilder
    private func destination(_ section: AppSection) -> some View {
        switch section {
        case .home: HomeView(model: model, path: navigation.binding(for: .home))
        case .library: LibraryView(model: model, navigationPath: navigation.binding(for: .library))
        case .create: CreateHubView(model: model, path: navigation.binding(for: .create))
        case .statistics:
            NavigationStack(path: navigation.binding(for: .statistics)) {
                StatisticsView(model: model.features.makeStatistics(
                    scope: model.statisticsScope, sessionID: model.statisticsSessionID, section: model.statisticsSection))
                    .id(model.statisticsNavigationID)
            }
        case .settings: SettingsView(model: model, vocabularyLibrary: vocabularyLibrary, path: navigation.binding(for: .settings))
        }
    }
}

struct MobileTabBarVisibility: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.toolbar(UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular ? .hidden : .visible, for: .tabBar)
    }
}

private extension AppSection {
    var title: String { mobileTitle }
    var symbol: String { mobileSymbol }
}

private struct CreateHubView: View {
    @Environment(\.openWordCapture) private var openWordCapture
    @Bindable var model: MobileAppModel
    @Binding var path: NavigationPath
    @State private var isAddingItem = false
    @State private var isAddingDeck = false

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("Add") {
                    Button("Add Word", systemImage: "character.book.closed") { openWordCapture(nil) }
                        .accessibilityIdentifier("create-add-word")
                    Button { isAddingItem = true } label: { Label("New Item", systemImage: "rectangle.stack.badge.plus") }
                    Button { isAddingDeck = true } label: { Label("New Deck", systemImage: "folder.badge.plus") }
                    NavigationLink {
                        List {
                            NavigationLink { PoemBuilderMobileHost(model: model) } label: { Label("Poem Deck", systemImage: "text.quote") }
                            NavigationLink { ProseBuilderMobileHost(model: model) } label: { Label("Prose Deck", systemImage: "text.book.closed") }
                        }
                        .navigationTitle("Build Deck")
                        .modifier(MobileTabBarVisibility())
                    } label: {
                        Label("Build Deck", systemImage: "text.book.closed")
                    }
                }
                Section("Design") {
                    NavigationLink { ItemTypesMobileView(model: model) } label: { Label("Item Types & Card Setups", systemImage: "square.stack.3d.up") }
                }
            }
            .navigationTitle("Create")
            .modifier(MobileTabBarVisibility())
            .sheet(isPresented: $isAddingItem) { AddItemView(model: model) }
            .sheet(isPresented: $isAddingDeck) { NewDeckView(model: model) }
        }
    }
}

private struct SettingsView: View {
    @Bindable var model: MobileAppModel
    let vocabularyLibrary: MobileVocabularyLibraryModel
    @Binding var path: NavigationPath
    @AppStorage(StudyPreferences.usesPassFailGrades) private var usesPassFailGrades = false
    @State private var showsSyncConsent = false
    @State private var errorMessage: String?
    @State private var rolloverMinutes: Int?
    @State private var isSavingRollover = false

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("iCloud Sync") {
                    if model.syncEnabled {
                        Toggle("Sync this device", isOn: Binding(
                            get: { true },
                            set: { value in
                                if !value { Task { await model.setSyncEnabled(false) } }
                            }
                        ))
                    } else {
                        Button("Enable iCloud Sync…") { showsSyncConsent = true }
                    }
                    if SyncStatusView.hasDetail(status: model.syncStatus, media: model.syncMediaProgress) {
                        SyncStatusView(status: model.syncStatus, media: model.syncMediaProgress)
                    } else {
                        LabeledContent("Status", value: syncLabel)
                    }
                    if !model.syncIssues.isEmpty {
                        NavigationLink("Sync Issues (\(model.syncIssues.count))") { SyncIssuesMobileView(model: model) }
                    }
                    Button("Sync Now") { Task { await model.synchronize(); await vocabularyLibrary.sync.refresh() } }
                        .disabled(!model.syncEnabled)
                    if model.syncEnabled {
                        SyncDetailsCopyButton { await model.syncDiagnosticsReport() }
                    }
                }
                Section("Library") {
                    NavigationLink { TransferToolsView(model: model) } label: { Label("Import or Export", systemImage: "arrow.up.arrow.down.square") }
                    NavigationLink { MissingMediaMobileView(model: model) } label: {
                        Label("Check Missing Media", systemImage: "photo.badge.exclamationmark")
                    }
                    .accessibilityIdentifier("mobile-missing-media")
                    NavigationLink { VocabularyToolsView(model: vocabularyLibrary) } label: { Label("Vocabulary Packs", systemImage: "books.vertical") }
                }
                Section("Daily Reminder") {
                    Toggle("Remind me", isOn: reminderEnabled)
                    DatePicker("Time", selection: reminderTime, displayedComponents: .hourAndMinute)
                        .disabled(!model.reminderSettings.isEnabled)
                    Picker("Scope", selection: reminderScope) {
                        Text("All Decks").tag(ReminderScope.allDecks)
                        ForEach(model.decks) { deck in Text(deck.name).tag(ReminderScope.deck(deck.id)) }
                    }
                    .disabled(!model.reminderSettings.isEnabled)
                }
                Section("Study") {
                    Toggle("Use Fail / Pass grades", isOn: $usesPassFailGrades)
                        .accessibilityIdentifier("usesPassFailGrades")
                    Text("Fail schedules as Again; Pass schedules as Good.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Toggle("Conceal answers while browsing", isOn: $model.concealsAnswers)
                    DatePicker("New day begins", selection: rolloverTime, displayedComponents: .hourAndMinute)
                        .disabled(rolloverMinutes == nil || isSavingRollover)
                        .accessibilityIdentifier("study-day-rollover")
                }
                Section("About") {
                    Link("Privacy Policy", destination: URL(string: "https://neoanki2.github.io/user/privacy/")!)
                        .accessibilityIdentifier("mobilePrivacyPolicy")
                    Link("Help & Support", destination: URL(string: "https://neoanki2.github.io/user/support/")!)
                        .accessibilityIdentifier("mobileSupport")
                }
            }
            .navigationTitle("Settings")
            .modifier(MobileTabBarVisibility())
            .task {
                do { rolloverMinutes = try await model.studyDayRolloverMinutes() }
                catch { errorMessage = MobileAppModel.message(for: error) }
            }
            .alert("Enable iCloud Sync?", isPresented: $showsSyncConsent) {
                Button("Create Backup & Enable") { Task { await model.setSyncEnabled(true) } }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("NeoAnki2 will create a verified local backup, then merge this library with your private iCloud library. Imported dictionaries upload automatically; other devices download them when you choose. Existing content is never replaced wholesale.")
            }
            .alert("Could Not Update Settings", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "Please try again.") }
        }
    }

    private var syncLabel: String {
        switch model.syncStatus {
        case .offline: "Offline"
        case let .waitingForCloud(date): "iCloud busy · retries at \(date.formatted(date: .omitted, time: .shortened))"
        case .syncing: "Syncing"
        case .current, .reconcilingCardUpdates: "Current"
        case .accountUnavailable: "Account unavailable"
        case .needsAttention: "Needs attention"
        }
    }

    private var rolloverTime: Binding<Date> {
        Binding(
            get: {
                let minutes = rolloverMinutes ?? 240
                return Calendar.current.date(from: DateComponents(hour: minutes / 60, minute: minutes % 60)) ?? .now
            },
            set: { value in
                guard rolloverMinutes != nil, !isSavingRollover else { return }
                let parts = Calendar.current.dateComponents([.hour, .minute], from: value)
                let minutes = (parts.hour ?? 4) * 60 + (parts.minute ?? 0)
                guard minutes != rolloverMinutes else { return }
                isSavingRollover = true
                Task {
                    defer { isSavingRollover = false }
                    do {
                        try await model.setStudyDayRolloverMinutes(minutes)
                        rolloverMinutes = minutes
                    } catch { errorMessage = MobileAppModel.message(for: error) }
                }
            }
        )
    }

    private var reminderEnabled: Binding<Bool> { Binding(
        get: { model.reminderSettings.isEnabled },
        set: { value in var settings = model.reminderSettings; settings.isEnabled = value; updateReminder(settings) }
    ) }
    private var reminderScope: Binding<ReminderScope> { Binding(
        get: { model.reminderSettings.scope },
        set: { value in var settings = model.reminderSettings; settings.scope = value; updateReminder(settings) }
    ) }
    private var reminderTime: Binding<Date> { Binding(
        get: {
            Calendar.current.date(from: DateComponents(hour: model.reminderSettings.hour, minute: model.reminderSettings.minute)) ?? .now
        },
        set: { value in
            let components = Calendar.current.dateComponents([.hour, .minute], from: value)
            var settings = model.reminderSettings
            settings.hour = components.hour ?? 19; settings.minute = components.minute ?? 0
            updateReminder(settings)
        }
    ) }
    private func updateReminder(_ settings: ReminderSettings) {
        Task { do { try await model.setReminderSettings(settings) } catch { errorMessage = MobileAppModel.message(for: error) } }
    }
}

private struct HomeView: View {
    @Bindable var model: MobileAppModel
    @Binding var path: NavigationPath
    @State private var isAddingItem = false
    @State private var confirmsSampleRemoval = false
    @State private var firstStudyError: String?

    var body: some View {
        let home = MobileHomePresentation(itemCount: model.allDecksSummary.itemCount,
                                          topLevelDeckIDs: model.decks.filter { $0.parentID == nil }.map(\.id))
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(home.elements.filter { $0 != .scopes }, id: \.self) { element in
                        homeElement(element)
                    }
                }

                if home.elements.contains(.scopes) {
                    Section {
                        ForEach(home.scopes, id: \.self) { scope in
                            scopeRow(scope)
                        }
                    }
                }
            }
            // The tab bar or sidebar already says this is Home; a large title
            // only pushed the due count down.
            .toolbar(.hidden, for: .navigationBar)
            .modifier(MobileTabBarVisibility())
            .navigationDestination(for: MobileScope.self) { scope in
                ScopeDetailView(model: model, scope: scope)
            }
            .refreshable { await model.refresh() }
            .sheet(isPresented: $isAddingItem) { AddItemView(model: model) }
            .confirmationDialog("Remove the sample deck?", isPresented: $confirmsSampleRemoval, titleVisibility: .visible) {
                Button("Remove Sample Deck", role: .destructive) {
                    Task {
                        do { try await model.removeSampleDeck() } catch { firstStudyError = MobileAppModel.message(for: error) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes Sample Deck with its items, cards, and review history.")
            }
            .alert("Sample Deck", isPresented: Binding(get: { firstStudyError != nil }, set: { if !$0 { firstStudyError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(firstStudyError ?? "") }
            .onChange(of: model.route) { _, route in
                if case let .scope(scope) = route { path = NavigationPath([MobileScope(scope)]) }
            }
            .task {
                model.dueCounts.selectScope(nil)
                if case let .scope(scope) = model.route { path = NavigationPath([MobileScope(scope)]) }
            }
        }
    }

    @ViewBuilder
    private func homeElement(_ element: MobileHomePresentation.Element) -> some View {
        switch element {
        case .dueNow:
            DueNowCard(
                summary: model.allDecksSummary,
                dueCount: model.dueCounts.count(for: .allDecks),
                loadState: model.dueCounts.state,
                retry: { Task { await model.dueCounts.refresh() } },
                // Background count refreshes do not prevent study.
                // Only starting a session must disable this action.
                isWorking: model.isStartingStudy,
                action: { startStudy(.allDecks) }
            )
            // Home has no navigation title; this names the screen for UI tests.
            .accessibilityIdentifier(MobileHomePresentation.Element.dueNow.rawValue)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        case .addFirstItem:
            Button("Add First Item", systemImage: "plus") { isAddingItem = true }
        case .trySampleDeck:
            // Optional and explicit: nothing is created until asked.
            Button("Try a Sample Deck", systemImage: "sparkles") { trySampleDeck() }
                .disabled(model.firstStudy.isWorking || model.isStartingStudy)
                .accessibilityHint("Creates a five-card practice deck you can remove in one step, then starts studying it.")
                .accessibilityIdentifier(MobileHomePresentation.Element.trySampleDeck.rawValue)
        case .firstStudyGuide:
            FirstStudyGuideRows(
                model: model,
                study: { startStudy(.allDecks) },
                remove: { confirmsSampleRemoval = true }
            )
        case .scopes:
            EmptyView()
        }
    }

    @ViewBuilder
    private func scopeRow(_ scope: DeckScope) -> some View {
        switch scope {
        case .allDecks:
            NavigationLink(value: MobileScope.allDecks) {
                ScopeRow(
                    title: "All Decks",
                    itemCount: model.allDecksSummary.itemCount,
                    dueCount: model.dueCounts.count(for: .allDecks), loadState: model.dueCounts.state
                )
            }
        case let .deck(id, _):
            if let deck = model.decks.first(where: { $0.id == id }) {
                NavigationLink(value: MobileScope.deck(deck.id)) {
                    ScopeRow(
                        title: deck.name,
                        itemCount: deck.itemCount,
                        dueCount: model.dueCounts.deckCount(deck.id), loadState: model.dueCounts.state
                    )
                }
            }
        case .unassigned:
            NavigationLink(value: MobileScope.unassigned) {
                ScopeRow(
                    title: "Unassigned",
                    itemCount: model.unassignedSummary.itemCount,
                    dueCount: model.dueCounts.count(for: .unassigned), loadState: model.dueCounts.state
                )
            }
        }
    }

    private func startStudy(_ scope: MobileScope) {
        Task {
            await model.beginStudy(scope: scope)
        }
    }

    private func trySampleDeck() {
        Task {
            do { try await model.trySampleDeck() } catch { firstStudyError = MobileAppModel.message(for: error) }
        }
    }
}

/// The first-item "Study now" hint and the sample deck's one-step removal.
private struct FirstStudyGuideRows: View {
    let model: MobileAppModel
    let study: () -> Void
    let remove: () -> Void

    var body: some View {
        if model.firstStudy.showsFirstItemHint, (model.dueCounts.count(for: .allDecks) ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Try to recall the answer, reveal it, then grade how it went.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Study Now") { model.firstStudy.dismissFirstItemHint(); study() }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("firstItemStudyNow")
                    Button("Not Now") { model.firstStudy.dismissFirstItemHint() }
                        .buttonStyle(.borderless)
                }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("firstItemStudyHint")
        }
        if let id = model.firstStudy.sampleDeckID, model.decks.contains(where: { $0.id == id }) {
            Button("Remove Sample Deck", systemImage: "trash", role: .destructive, action: remove)
                .disabled(model.firstStudy.isWorking)
                .accessibilityIdentifier("removeSampleDeck")
        }
    }
}

private struct DueNowCard: View {
    let summary: ScopeSummary
    let dueCount: Int?
    let loadState: DueCountLoadState
    var hasStandaloneLesson = false
    let retry: () -> Void
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        let presentation = DueNowPresentation(itemCount: summary.itemCount, dueCount: dueCount,
                                              loadState: loadState, hasStandaloneLesson: hasStandaloneLesson)
        VStack(alignment: .leading, spacing: 16) {
            if presentation.showsRetry, let headline = presentation.headline {
                Text(headline).font(.headline)
                Button("Try Again", action: retry).frame(minHeight: 44)
            } else if let headline = presentation.headline {
                Text(headline)
                    .font(.title2.weight(.semibold))
                if let dueCount, dueCount > 0 {
                    // The summary and the live count refresh separately; only
                    // break down a headline they agree on.
                    if summary.dueNow == dueCount, ScopeDueBreakdown(summary: summary).line != nil
                        || ScopeDueBreakdown(summary: summary).newCardsTomorrowLine != nil {
                        ScopeDueBreakdownView(summary: summary)
                    }
                } else if !presentation.showsStudyButton, let nextStudyAt = summary.nextStudyAt {
                    Text("Next card due \(nextStudyAt.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
                        .foregroundStyle(.secondary)
                }
                if presentation.showsStudyButton { studyButton }
            } else {
                ProgressView("Checking due cards…")
                    .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            }
        }
        .padding(20)
        .accessibilityElement(children: .contain)
    }

    private var studyButton: some View {
        Button(action: action) {
            Label("Study", systemImage: "play.fill")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent).neoAnkiMobilePrimaryActionTint()
        .disabled(isWorking)
    }
}

private struct ScopeRow: View {
    let title: String
    let itemCount: Int
    let dueCount: Int?
    let loadState: DueCountLoadState

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text("\(itemCount) \(itemCount == 1 ? "item" : "items")")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 8)
            if let dueCount, dueCount > 0 {
                Text(dueCount, format: .number)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.tint.opacity(0.14), in: Capsule())
                    .accessibilityLabel("\(dueCount) due")
            } else if dueCount == nil {
                if case .failed = loadState {
                    Text("—").accessibilityLabel("Due count unavailable")
                } else {
                    ProgressView().accessibilityLabel("Checking due cards")
                }
            }
        }
        .padding(.vertical, 4)
    }

}

/// Keeps one presentation mounted when a completed study opens an extra session.
private struct ActiveStudyPresentation: View {
    let model: MobileAppModel

    var body: some View {
        if let session = model.activeStudy {
            StudySessionView(session: session, model: model)
                .id(session.id)
        }
    }
}

private struct ScopeDetailView: View {
    @Environment(\.openWordCapture) private var openWordCapture
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    let scope: MobileScope
    @State private var summary: ScopeSummary?
    @State private var hasStandaloneLesson = false
    @State private var courseProgress: CourseProgress?
    @State private var errorMessage: String?
    @State private var showsDeckSettings = false
    @State private var showsAddItem = false

    var body: some View {
        List {
            if let summary {
                Section {
                    VStack(alignment: .leading, spacing: 0) {
                        DueNowCard(
                            summary: summary,
                            dueCount: model.dueCounts.count(for: scope.filter),
                            loadState: model.dueCounts.state,
                            hasStandaloneLesson: hasStandaloneLesson,
                            retry: { Task { await model.dueCounts.refresh() } },
                            isWorking: model.isStartingStudy,
                            action: startStudy
                        )
                        if case .deck = scope, model.activeStudy == nil {
                            ExtraStudyAction(
                                revision: model.libraryRevision,
                                regularStudyReady: DueNowPresentation(
                                    itemCount: summary.itemCount, dueCount: model.dueCounts.count(for: scope.filter),
                                    loadState: model.dueCounts.state, hasStandaloneLesson: hasStandaloneLesson
                                ).isRegularStudyReady,
                                availability: { try await model.extraStudyAvailability(in: scope.filter) },
                                prepare: { count in
                                    let study = try await model.prepareExtraStudy(
                                        scope: scope.filter, title: model.scopeTitle(scope), limit: count
                                    )
                                    return { model.activeStudy = study }
                                }
                            )
                            .buttonStyle(.borderless)
                            .padding(.horizontal, 20)
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    ScopeCardCountsView(summary: summary)
                }
                if let courseProgress {
                    Section { CourseProgressView(progress: courseProgress) }
                }
                Section {
                    ScopeUpcomingSection(
                        statistics: model.statisticsWorkspace.home(scope: scope.filter), summary: summary,
                        onOpenBacklog: { model.showStatistics(scope: scope.filter, section: .workload) })
                } header: {
                    Text("Coming Up")
                }
                Section {
                    if case let .deck(id) = scope {
                        Button("Add Word", systemImage: "character.book.closed") { openWordCapture(id) }
                            .accessibilityIdentifier("deck-add-word")
                    }
                    Button("Add Item", systemImage: "plus") { showsAddItem = true }
                }
                if case let .deck(id) = scope, model.decks.contains(where: { $0.parentID == id }) {
                    Section("Decks") {
                        ForEach(model.decks.filter { $0.parentID == id }) { deck in
                            NavigationLink(value: MobileScope.deck(deck.id)) {
                                ScopeRow(title: deck.name, itemCount: deck.itemCount,
                                         dueCount: model.dueCounts.deckCount(deck.id), loadState: model.dueCounts.state)
                            }
                        }
                    }
                }
            } else if let errorMessage {
                ContentUnavailableView("Could Not Load Deck", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
            } else {
                ProgressView("Loading…").frame(maxWidth: .infinity)
            }
        }
        .sheet(isPresented: $showsAddItem) {
            AddItemView(model: model, deckID: { if case let .deck(id) = scope { return id }; return nil }())
        }
        .navigationTitle(model.scopeTitle(scope))
        .toolbar {
            if case let .deck(id) = scope {
                Button("Deck Settings", systemImage: "ellipsis.circle") { showsDeckSettings = true }
                    .sheet(isPresented: $showsDeckSettings) {
                        DeckSettingsMobileView(model: model, deckID: id) { dismiss() }
                    }
            }
        }
        .task(id: model.activeStudy == nil ? model.libraryRevision : nil) {
            guard model.activeStudy == nil else { return }
            await load()
        }
        .onAppear { model.dueCounts.selectScope(scope.filter) }
        .onDisappear {
            if model.dueCounts.activeScope == scope.filter { model.dueCounts.selectScope(nil) }
        }
    }

    private func load() async {
        do {
            let loadedSummary = try await model.summary(for: scope)
            try Task.checkCancellation()
            summary = loadedSummary
            errorMessage = nil
            let progress = await model.courseProgress(in: scope.filter)
            if !Task.isCancelled {
                courseProgress = progress
                hasStandaloneLesson = progress?.isLessonReady ?? false
            }
        } catch {
            if !Task.isCancelled { errorMessage = MobileAppModel.message(for: error) }
        }
    }

    private func startStudy() {
        Task {
            await model.beginStudy(scope: scope)
        }
    }
}

/// Compact parity with the Mac scope home's seven-day chart and backlog line.
private struct ScopeUpcomingSection: View {
    let statistics: StatisticsFeatureModel
    let summary: ScopeSummary
    let onOpenBacklog: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let snapshot = statistics.snapshot {
                ScopeUpcomingChart(
                    days: ScopeHomeUpcoming.days(points: snapshot.due, asOf: snapshot.asOf, rollover: statistics.rollover),
                    height: 140)
            } else if statistics.error == nil {
                ProgressView("Loading scheduled cards…").frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Text("Scheduled cards are unavailable.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            ScopeBacklogLine(summary: summary, onOpenBacklog: onOpenBacklog)
        }
        .padding(.vertical, 4)
        .task { await statistics.observe() }
    }
}

private struct DeckSettingsMobileView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    let deckID: UUID
    let onDeleted: () -> Void
    @State private var name = ""
    @State private var parentID: UUID?
    @State private var limitEnabled = false
    @State private var newCardLimit = 20
    @State private var includeInAllDecksStudy = true
    @State private var errorMessage: String?
    @State private var typesRevision = 0
    @State private var typeStudio: ItemTypesFeatureModel?
    @State private var deletionImpact: DeckDeletionImpact?
    @State private var resetImpact: DeckResetImpact?
    @State private var workload: DeckWorkloadPreviewModel?

    var body: some View {
        NavigationStack {
            Form {
                Section("Deck") {
                    TextField("Name", text: $name)
                    Picker("Parent", selection: $parentID) {
                        Text("None").tag(Optional<UUID>.none)
                        ForEach(model.decks.filter { $0.id != deckID }) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                Section("Item Types") {
                    NavigationLink("Manage Item Types") {
                        DeckItemTypesView(model: model.features.makeDeckItemTypes(deckID: deckID, onChanged: { await model.authoringDidCommit() }), refreshToken: typesRevision, onEdit: { type in
                            Task { typeStudio = await model.features.openItemType(id: type.id, deckID: deckID) }
                        })
                    }
                }
                Section {
                    Toggle("Include in All Decks study", isOn: $includeInAllDecksStudy)
                } header: {
                    Text("Study")
                } footer: {
                    Text("Turn off to keep this deck and its subdecks out of All Decks study. You can still open and study them directly.")
                }
                Section("Daily New Cards") {
                    Toggle("Limit new cards", isOn: $limitEnabled)
                    Stepper("\(newCardLimit) per day", value: $newCardLimit, in: 0...999).disabled(!limitEnabled)
                }
                if let workload {
                    DeckWorkloadPreviewSection(model: workload, limit: limitEnabled ? newCardLimit : nil) { suggested in
                        limitEnabled = true
                        newCardLimit = min(suggested, 999)
                    }
                }
                Section("Progress") {
                    Button("Reset Progress", role: .destructive) { Task { resetImpact = try? await model.deckResetImpact(id: deckID) } }
                }
                Section { Button("Delete Deck", role: .destructive) { Task { deletionImpact = try? await model.deckDeletionImpact(id: deckID, policy: .unassignItems) } } }
            }
            .navigationTitle("Deck Settings").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: Binding(get: { typeStudio != nil }, set: { if !$0 { typeStudio = nil } }), onDismiss: { typesRevision += 1 }) {
                if let typeStudio { NavigationStack { ItemTypeStudioMobileView(model: typeStudio, reloadLibrary: { await model.authoringDidCommit() }) } }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .task { await load() }
            .confirmationDialog("Reset deck progress?", isPresented: Binding(get: { resetImpact != nil }, set: { if !$0 { resetImpact = nil } }), titleVisibility: .visible) {
                Button("Reset \(resetImpact?.cardCount ?? 0) Cards", role: .destructive) { Task { try? await model.resetDeckProgress(id: deckID); dismiss() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes \(resetImpact?.reviewLogCount ?? 0) review records. The cards become new again.") }
            .confirmationDialog("Delete deck?", isPresented: Binding(get: { deletionImpact != nil }, set: { if !$0 { deletionImpact = nil } }), titleVisibility: .visible) {
                Button("Delete and Unassign Items", role: .destructive) {
                    Task { await deleteDeck() }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("\(deletionImpact?.itemCount ?? 0) items will remain in the library as unassigned. Nested decks are included.") }
            .alert("Could Not Update Deck", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK", role: .cancel) {} } message: { Text(errorMessage ?? "Please try again.") }
        }
    }
    private func load() async {
        guard let deck = try? await model.deck(id: deckID) else { return }
        name = deck.name
        parentID = deck.parentID
        limitEnabled = deck.newCardsPerDay != nil
        newCardLimit = deck.newCardsPerDay ?? 20
        includeInAllDecksStudy = deck.includeInAllDecksStudy
        if workload == nil { workload = model.features.makeDeckWorkloadPreview(deckID: deckID) }
    }

    private func save() async {
        do {
            try await model.updateDeck(id: deckID, name: name, parentID: parentID,
                                       newCardsPerDay: limitEnabled ? newCardLimit : nil,
                                       includeInAllDecksStudy: includeInAllDecksStudy)
            dismiss()
        } catch {
            errorMessage = MobileAppModel.message(for: error)
        }
    }
    private func deleteDeck() async {
        do {
            try await model.deleteDeck(id: deckID, policy: .unassignItems)
            onDeleted()
        } catch {
            errorMessage = MobileAppModel.message(for: error)
        }
    }
}

private struct NewDeckView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MobileAppModel
    @State private var name = ""
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Deck name") {
                    TextField("e.g. Spanish vocabulary", text: $name)
                        .textContentType(.none)
                        .submitLabel(.done)
                }
            }
            .navigationTitle("New Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel("Creating deck")
                    } else {
                        Button("Create") { save() }
                            .accessibilityIdentifier("new-deck-create")
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .alert("Could Not Create Deck", isPresented: errorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await model.createDeck(name: name)
                dismiss()
            } catch {
                errorMessage = MobileAppModel.message(for: error)
            }
        }
    }
}
#endif

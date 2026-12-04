import Charts
import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

private struct TodayDeckActivityView: View {
    private static let deckColors: [Color] = [
        Color(hue: 0.62, saturation: 0.46, brightness: 0.79), // Cornflower
        Color(hue: 0.45, saturation: 0.47, brightness: 0.70), // Sea glass
        Color(hue: 0.07, saturation: 0.46, brightness: 0.83), // Apricot
        Color(hue: 0.75, saturation: 0.35, brightness: 0.76), // Orchid
        Color(hue: 0.14, saturation: 0.50, brightness: 0.78), // Honey
        Color(hue: 0.54, saturation: 0.42, brightness: 0.75), // Lagoon
        Color(hue: 0.94, saturation: 0.39, brightness: 0.79), // Rose
    ]

    let activity: [StatisticsDeckActivity]

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
            Text("Today by deck")
                .font(DesignSystem.Typography.uiBody.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: DesignSystem.Spacing.lg) {
                pie("Study time", empty: "No study time recorded", value: \.activeMilliseconds)
                pie("Cards reviewed", empty: "No cards reviewed", value: \.distinctCards)
            }

            Grid(alignment: .leading, horizontalSpacing: DesignSystem.Spacing.md,
                 verticalSpacing: DesignSystem.Spacing.xs) {
                GridRow {
                    Text("Top-level deck")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Study time").gridColumnAlignment(.trailing)
                    Text("Cards").gridColumnAlignment(.trailing)
                }
                .foregroundStyle(.secondary)

                ForEach(Array(activity.enumerated()), id: \.element.id) { index, deck in
                    GridRow {
                        HStack(spacing: DesignSystem.Spacing.xs) {
                            Circle()
                                .fill(color(for: deck, at: index))
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                            Text(deck.name)
                        }
                        Text(deck.activeMilliseconds > 0 && deck.activeMilliseconds < 1000
                             ? "<1s" : LearningTimeFormat.duration(deck.activeMilliseconds))
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .accessibilityLabel(durationLabel(deck.activeMilliseconds))
                        Text(deck.distinctCards, format: .number)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .accessibilityLabel("\(deck.distinctCards) cards reviewed")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(DesignSystem.Typography.uiCaption)
        }
        .accessibilityIdentifier("scopeHomeDeckActivity")
    }

    private func pie<Value: BinaryInteger>(
        _ title: LocalizedStringKey, empty: LocalizedStringKey, value: KeyPath<StatisticsDeckActivity, Value>
    ) -> some View {
        let slices = activity.enumerated().filter { $0.element[keyPath: value] > 0 }
        return VStack(spacing: DesignSystem.Spacing.xs) {
            Text(title)
                .font(DesignSystem.Typography.uiCaption.weight(.medium))
            Group {
                if !slices.isEmpty {
                    Chart(slices, id: \.element.id) { index, deck in
                        SectorMark(angle: .value(title, Double(deck[keyPath: value])))
                            .foregroundStyle(color(for: deck, at: index))
                    }
                    // The shared legend exposes the same data as labeled text.
                    .accessibilityHidden(true)
                } else {
                    Text(empty)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(height: 136)
            .frame(maxWidth: .infinity)
        }
    }

    private func color(for deck: StatisticsDeckActivity, at index: Int) -> Color {
        switch deck.id {
        case .deck: Self.deckColors[index % Self.deckColors.count]
        case .unassigned: .gray
        case .unavailable: .secondary.opacity(0.55)
        }
    }

    private func durationLabel(_ milliseconds: Int64) -> String {
        if milliseconds > 0 && milliseconds < 1000 { return "Less than one second of study" }
        return "\(LearningTimeFormat.accessibleDuration(milliseconds)) of study"
    }
}

/// The default detail pane: what this scope owes you right now, and one way to
/// start. Enumerating items is a separate, deliberate mode.
struct ScopeHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasStandaloneLesson = false
    @State private var statistics: StatisticsFeatureModel
    @Bindable var itemsModel: ItemsModel
    let scope: StudyScope
    let onStudy: () -> Void
    let extraStudyAvailability: () async throws -> Int
    let prepareExtraStudy: (Int) async throws -> (@MainActor () -> Void)
    let onBrowse: () -> Void
    let onBrowseItemsNeedingAttention: () -> Void
    let onAddItem: () -> Void

    private var summary: ScopeSummary { itemsModel.scopeSummary }

    init(
        itemsModel: ItemsModel, statistics: StatisticsFeatureModel, scope: StudyScope,
        onStudy: @escaping () -> Void,
        extraStudyAvailability: @escaping () async throws -> Int,
        prepareExtraStudy: @escaping (Int) async throws -> (@MainActor () -> Void),
        onBrowse: @escaping () -> Void,
        onBrowseItemsNeedingAttention: @escaping () -> Void, onAddItem: @escaping () -> Void
    ) {
        self.itemsModel = itemsModel
        self.scope = scope
        self.onStudy = onStudy
        self.extraStudyAvailability = extraStudyAvailability
        self.prepareExtraStudy = prepareExtraStudy
        self.onBrowse = onBrowse
        self.onBrowseItemsNeedingAttention = onBrowseItemsNeedingAttention
        self.onAddItem = onAddItem
        _statistics = State(initialValue: statistics)
    }

    var body: some View {
        VStack(spacing: 0) {
#if DEBUG
            if AppDatabase.isTesting, !itemsModel.isLoading {
                Text("Library ready")
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .accessibilityIdentifier("libraryReady")
            }
#endif
            if let errorMessage = itemsModel.errorMessage, !itemsModel.isLoading {
                ErrorBanner(message: errorMessage)
            }

            Group {
                if itemsModel.isLoading {
                    ProgressView("Loading library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("scopeHomeLoading")
                } else if summary.itemCount == 0 {
                    VStack(alignment: .leading, spacing: 0) {
                        cardCounts
                            .frame(maxWidth: DesignSystem.readingColumnMaxWidth, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, DesignSystem.Spacing.xl)
                            .padding(.top, DesignSystem.Spacing.xl * 2)
                        emptyState
                    }
                } else {
                    home
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignSystem.detailBackground)
        .navigationTitle(scope.label)
        .task(id: scope.filter) {
            hasStandaloneLesson = false
            let available = await itemsModel.hasStandaloneCourseLesson(in: scope.filter)
            if !Task.isCancelled { hasStandaloneLesson = available }
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                // Shortcuts live on the menu commands, which is where macOS
                // displays them; declaring them here too gives one key two owners.
                Button("Browse", systemImage: "list.bullet") {
                    onBrowse()
                }
                .disabled(summary.itemCount == 0)
                .help("Browse and search every item in this scope")
                .accessibilityIdentifier("browseToolbar")
            }
            if !itemsModel.isLoading && (summary.itemCount > 0 || scope.filter == .unassigned) {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Item", systemImage: "plus") {
                        onAddItem()
                    }
                    .accessibilityIdentifier("addItemToolbar")
                }
            }
        }
    }

    // MARK: - Home

    private var home: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl * 2) {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.lg) {
                        if geometry.size.width >= 520 {
                            HStack(alignment: .center, spacing: DesignSystem.Spacing.xl) {
                                dueSection
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                todaySection
                                    .padding(.leading, DesignSystem.Spacing.lg)
                                    .overlay(alignment: .leading) { Divider() }
                            }
                        } else {
                            dueSection
                            todaySection
                        }
                        cardCounts
                    }
                    if let snapshot = statistics.snapshot, !snapshot.todayDeckActivity.isEmpty {
                        TodayDeckActivityView(activity: snapshot.todayDeckActivity)
                    }
                    upcomingSection
                    if summary.leechCount > 0 {
                        leechCallout
                    }
                }
                .frame(maxWidth: DesignSystem.readingColumnMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DesignSystem.Spacing.xl)
                .padding(.vertical, DesignSystem.Spacing.xl * 2)
            }
        }
        .accessibilityIdentifier("scopeHome")
        .task { await statistics.observe() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await statistics.refresh(force: false) } }
        }
    }

    @ViewBuilder
    private var cardCounts: some View {
        if let summary = itemsModel.scopeSummary(for: scope.filter) {
            ScopeCardCountsView(summary: summary)
        }
    }

    private var todaySection: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text("Today so far")
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)
            if let snapshot = statistics.snapshot {
                let count = snapshot.distinctCards
                Text("\(LearningTimeFormat.duration(snapshot.activeMilliseconds)) of study")
                    .font(DesignSystem.Typography.uiBody.weight(.medium))
                    .monospacedDigit()
                    .accessibilityLabel(
                        "\(LearningTimeFormat.accessibleDuration(snapshot.activeMilliseconds)) of study")
                Text("\(count) \(count == 1 ? "card" : "cards") reviewed")
                    .font(DesignSystem.Typography.uiCaption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text(statistics.error == nil ? "Loading activity…" : "Activity unavailable")
                    .font(DesignSystem.Typography.uiCaption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("scopeHomeToday")
    }

    private var upcomingSection: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Coming up")
                    .font(DesignSystem.Typography.uiBody.weight(.semibold))
                Spacer(minLength: DesignSystem.Spacing.xs)
                Text("Scheduled cards")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let snapshot = statistics.snapshot {
                let days = ScopeHomeUpcoming.days(
                    points: snapshot.due, asOf: snapshot.asOf, rollover: statistics.rollover)
                Chart(days) { day in
                    BarMark(
                        x: .value("Day", day.isToday ? "Today" : day.date.formatted(.dateTime.weekday(.abbreviated))),
                        y: .value("Scheduled cards", day.count),
                        width: .ratio(0.55)
                    )
                    .foregroundStyle(.secondary.opacity(0.55))
                    .cornerRadius(3)
                    .annotation(position: .top, spacing: DesignSystem.Spacing.xs) {
                        Text(day.count, format: .number.notation(.compactName))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
                    .accessibilityValue("\(day.count) scheduled cards")
                }
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks { _ in AxisValueLabel() }
                }
                .chartYScale(domain: 0...Double(max(1, days.map(\.count).max() ?? 0)) * 1.3)
                .frame(height: 160)
                .accessibilityLabel("Scheduled cards today and over the next six study days")
                .accessibilityIdentifier("scopeHomeUpcomingChart")
                Text("Today includes overdue cards and reviews scheduled for later today. Counts change as you study.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if statistics.error == nil {
                ProgressView("Loading scheduled cards…")
                    .frame(height: 160)
            }
            if statistics.error != nil {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    Text("\(statistics.snapshot == nil ? "Scheduled cards are unavailable." : "Activity and scheduled cards may be out of date.") You can still study.")
                        .font(DesignSystem.Typography.uiCaption)
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await statistics.refresh() } }
                }
            }
        }
    }

    /// The one question this pane exists to answer, with the one action that
    /// answers it. Emphasis is weight and space — card type sizes belong to the
    /// card.
    private var dueSection: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.sm) {
            // The scope name is the window's navigation title; repeating it here
            // only gave the headline something to compete with.
            Text(dueHeadline)
                .font(DesignSystem.Typography.uiDisplay)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .accessibilityLabel("\(dueHeadline) in \(scope.label)")
                .accessibilityIdentifier("scopeHomeDueHeadline")

            if summary.hasDueCards || hasStandaloneLesson {
                Button("Study", systemImage: "play.fill") {
                    onStudy()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("studyButton")
            } else {
                Text(nextDueSentence)
                    .font(DesignSystem.Typography.uiBody)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("scopeHomeNextDue")
            }

            if case .deck = scope.filter {
                ExtraStudyAction(regularStudyReady: summary.hasDueCards || hasStandaloneLesson,
                                 availability: extraStudyAvailability, prepare: prepareExtraStudy)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var dueHeadline: String {
        guard summary.hasDueCards else { return hasStandaloneLesson ? "Lesson ready" : "You're caught up" }
        let noun = summary.dueNow == 1 ? "card" : "cards"
        return "\(summary.dueNow) \(noun) due"
    }

    /// Replaces the disabled Study button that used to sit here explaining
    /// nothing. Cards become due on a schedule; saying when is the answer.
    private var nextDueSentence: String {
        guard let nextStudyAt = summary.nextStudyAt else {
            return "Nothing is scheduled yet. Cards become due after their first review."
        }
        // Named presentation reads as plain language ("tomorrow") where numeric
        // does not.
        let relative = nextStudyAt.formatted(.relative(presentation: .named, unitsStyle: .wide))
        if summary.nextNewCardsAt == nextStudyAt {
            return "More new cards become available \(relative)."
        }
        return "The next card is due \(relative)."
    }

    private var leechCallout: some View {
        let noun = summary.leechCount == 1 ? "card has" : "cards have"
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DesignSystem.Spacing.md) {
                leechMessage(noun: noun)
                Spacer(minLength: DesignSystem.Spacing.sm)
                reviewAffectedItemsButton
            }
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.sm) {
                leechMessage(noun: noun)
                reviewAffectedItemsButton
            }
        }
        .padding(DesignSystem.Spacing.md)
        .background(DesignSystem.sidebarBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.separator, lineWidth: 1)
        }
        .accessibilityIdentifier("scopeHomeLeechCallout")
    }

    private func leechMessage(noun: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.rowTight) {
                Text("\(summary.leechCount) \(noun) been forgotten repeatedly")
                    .font(DesignSystem.Typography.uiSecondary.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(
                    "Check the affected items. Rewrite unclear content, or mark it OK if it "
                        + "still reads well. Each card has lapsed at least "
                        + "\(ScopeSummary.leechThreshold) times."
                )
                .font(DesignSystem.Typography.uiCaption)
                .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }

    private var reviewAffectedItemsButton: some View {
        Button("Review Affected Items") {
            onBrowseItemsNeedingAttention()
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Opens Browse filtered to items containing repeatedly forgotten cards")
        .accessibilityIdentifier("scopeHomeReviewAffectedItems")
    }

    // MARK: - Empty

    /// Empty states teach what the app does with what you add, rather than
    /// reporting that nothing is here.
    @ViewBuilder
    private var emptyState: some View {
        switch scope.filter {
        case .allDecks:
            SidebarEmptyState(
                title: "Nothing to Remember Yet",
                message: "Add an item and NeoAnki2 turns it into cards, then brings each one back "
                    + "just before you would forget it.",
                systemImage: "rectangle.stack.badge.plus",
                actionTitle: "Add Item",
                action: onAddItem,
                actionIdentifier: "addItemEmptyState",
                contentIdentifier: "emptyLibraryState"
            )
        case .unassigned:
            SidebarEmptyState(
                title: "No Unassigned Items",
                message: "Items you add without choosing a deck collect here.",
                systemImage: "tray",
                actionTitle: nil,
                action: nil,
                actionIdentifier: nil,
                contentIdentifier: "emptyUnassignedState"
            )
        case .deck:
            SidebarEmptyState(
                title: "No Items in This Deck",
                message: "Add an item here and its cards join this deck's reviews.",
                // Distinct from the whole-library empty state: this deck is
                // empty, the library may not be.
                systemImage: "folder.badge.plus",
                actionTitle: "Add Item",
                action: onAddItem,
                actionIdentifier: "addItemEmptyState",
                contentIdentifier: "emptyDeckState"
            )
        }
    }
}

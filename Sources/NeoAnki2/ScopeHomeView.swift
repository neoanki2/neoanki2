import Charts
import NeoAnkiCore
import NeoAnkiApplication
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

/// The default detail pane: what this scope owes you right now, and one way to
/// start. Enumerating items is a separate, deliberate mode.
struct ScopeHomeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var course: CourseFeatureModel
    @State private var statistics: StatisticsFeatureModel
    @State private var practiceCounts: (scope: DeckScope, counts: PracticeIntroductionCounts?)?
    @Bindable var itemsModel: ItemBrowserFeatureModel
    let scope: StudyScope
    let onStudy: () -> Void
    let onInfiniteStudy: () -> Void
    let extraStudyAvailability: () async throws -> Int
    let prepareExtraStudy: (Int) async throws -> (@MainActor () -> Void)
    let onBrowse: () -> Void
    let onBrowseItemsNeedingAttention: () -> Void
    let onAddItem: () -> Void
    /// Offered only from an empty library; nil hides the sample deck choice.
    var onTrySampleDeck: (() -> Void)?
    var isPreparingSampleDeck = false

    private var summary: ScopeSummary { itemsModel.scopeSummary }

    private var presentation: ScopeHomePresentation {
        ScopeHomePresentation(summary: summary, scope: scope.filter, isLoading: itemsModel.isLoading,
                              hasStandaloneLesson: course.isLessonReady)
    }

    init(
        itemsModel: ItemBrowserFeatureModel, statistics: StatisticsFeatureModel, scope: StudyScope,
        onStudy: @escaping () -> Void,
        onInfiniteStudy: @escaping () -> Void,
        extraStudyAvailability: @escaping () async throws -> Int,
        prepareExtraStudy: @escaping (Int) async throws -> (@MainActor () -> Void),
        onBrowse: @escaping () -> Void,
        onBrowseItemsNeedingAttention: @escaping () -> Void, onAddItem: @escaping () -> Void,
        onTrySampleDeck: (() -> Void)? = nil, isPreparingSampleDeck: Bool = false
    ) {
        self.onTrySampleDeck = onTrySampleDeck
        self.isPreparingSampleDeck = isPreparingSampleDeck
        self.itemsModel = itemsModel
        self.scope = scope
        self.onStudy = onStudy
        self.onInfiniteStudy = onInfiniteStudy
        self.extraStudyAvailability = extraStudyAvailability
        self.prepareExtraStudy = prepareExtraStudy
        self.onBrowse = onBrowse
        self.onBrowseItemsNeedingAttention = onBrowseItemsNeedingAttention
        self.onAddItem = onAddItem
        _statistics = State(initialValue: statistics)
        _course = State(initialValue: CourseFeatureModel { [itemsModel] in await itemsModel.courseProgress(in: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let errorMessage = itemsModel.errorMessage, !itemsModel.isLoading {
                ErrorBanner(message: errorMessage)
            }

            Group {
                switch presentation.content {
                case .loading:
                    ProgressView("Loading library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("scopeHomeLoading")
                case .empty:
                    VStack(alignment: .leading, spacing: 0) {
                        cardCounts
                            .frame(maxWidth: DesignSystem.readingColumnMaxWidth, alignment: .leading)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, DesignSystem.Spacing.xl)
                            .padding(.top, DesignSystem.Spacing.xl * 2)
                        emptyState
                    }
                case .home:
                    home
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(DesignSystem.detailBackground)
        .navigationTitle(scope.label)
        .task(id: scope.filter) { await course.load(scope: scope.filter) }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                // Shortcuts live on the menu commands, which is where macOS
                // displays them; declaring them here too gives one key two owners.
                Button("Browse", systemImage: "list.bullet") {
                    onBrowse()
                }
                .disabled(!presentation.isBrowseEnabled)
                .help("Browse and search every item in this scope")
                .accessibilityIdentifier(ScopeHomePresentation.browseToolbarIdentifier)
            }
            if presentation.showsAddItemToolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Item", systemImage: "plus") {
                        onAddItem()
                    }
                    .accessibilityIdentifier(ScopeHomePresentation.addItemToolbarIdentifier)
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
                    // Lessons read and material introduced, kept apart from the
                    // card memory counts above.
                    if let progress = course.progress {
                        CourseProgressView(progress: progress)
                    }
                    if let snapshot = statistics.snapshot, !snapshot.todayDeckActivity.isEmpty {
                        StatisticsDeckActivityView("Today by deck", activity: snapshot.todayDeckActivity)
                            .accessibilityIdentifier("scopeHomeDeckActivity")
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
            ScopeCardCountsView(summary: summary,
                                practice: practiceCounts?.scope == scope.filter ? practiceCounts?.counts : nil)
                // The counts come from the same eligibility as the queue, so
                // they refresh whenever the scope's summary does.
                .task(id: PracticeCountsKey(scope: scope.filter, summary: summary)) {
                    let counts = await itemsModel.practiceIntroductionCounts(in: scope.filter)
                    guard !Task.isCancelled else { return }
                    practiceCounts = (scope.filter, counts)
                }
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
            Text("Coming up")
                .font(DesignSystem.Typography.uiBody.weight(.semibold))
            if let snapshot = statistics.snapshot {
                let days = ScopeHomeUpcoming.days(
                    points: snapshot.due, asOf: snapshot.asOf, rollover: statistics.rollover)
                ScopeUpcomingChart(days: days)
            } else if statistics.error == nil {
                ProgressView("Loading scheduled cards…")
                    .frame(height: 160)
            }
            if statistics.error != nil {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    Text(statistics.snapshot == nil ? "Scheduled cards are unavailable." : "Activity and scheduled cards may be out of date.")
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
                .accessibilityIdentifier(ScopeHomePresentation.dueHeadlineIdentifier)

            if presentation.showsDueBreakdown {
                ScopeDueBreakdownView(summary: summary)
            }

            HStack(spacing: DesignSystem.Spacing.xs) {
                if presentation.offersStudy {
                    Button("Study", systemImage: "play.fill") {
                        onStudy()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier(ScopeHomePresentation.studyIdentifier)
                } else {
                    Text(nextDueSentence)
                        .font(DesignSystem.Typography.uiBody)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(ScopeHomeDueAction.nextDue.accessibilityIdentifier)
                }

                InfiniteStudyButton(action: onInfiniteStudy)
            }

            if case .deck = scope.filter {
                ExtraStudyAction(regularStudyReady: summary.hasDueCards || course.isLessonReady,
                                 availability: extraStudyAvailability, prepare: prepareExtraStudy)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var dueHeadline: String { presentation.dueHeadline }

    /// Replaces the disabled Study button that used to sit here explaining
    /// nothing. Cards become due on a schedule; saying when is the answer.
    private var nextDueSentence: String {
        guard let nextStudyAt = summary.nextStudyAt else {
            return "Nothing is scheduled yet."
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
            Text("\(summary.leechCount) \(noun) been forgotten at least \(ScopeSummary.leechThreshold) times")
                .font(DesignSystem.Typography.uiSecondary.weight(.semibold))
                .foregroundStyle(.primary)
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

    /// A title and the action; a message only where the title and button do
    /// not already say it (docs/DESIGN.md, Empty states).
    private var emptyState: some View {
        let empty = ScopeHomeEmptyStatePresentation(scope: scope.filter)
        let isLibrary = scope.filter == .allDecks
        return SidebarEmptyState(
            title: empty.title,
            message: empty.message,
            systemImage: empty.systemImage,
            actionTitle: empty.actionTitle,
            action: empty.offersAddItem ? onAddItem : nil,
            actionIdentifier: empty.actionIdentifier,
            contentIdentifier: empty.contentIdentifier,
            secondaryActionTitle: isLibrary && onTrySampleDeck != nil ? "Try a Sample Deck" : nil,
            secondaryAction: isLibrary ? onTrySampleDeck : nil,
            secondaryActionIdentifier: isLibrary ? "trySampleDeck" : nil,
            secondaryActionHint: isLibrary
                ? "Creates a five-card practice deck you can remove in one step, then starts studying it."
                : nil,
            secondaryActionDisabled: isLibrary && isPreparingSampleDeck
        )
    }
}

private struct PracticeCountsKey: Equatable {
    let scope: DeckScope
    let summary: ScopeSummary
}

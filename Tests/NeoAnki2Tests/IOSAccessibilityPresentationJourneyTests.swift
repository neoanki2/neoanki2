import AppKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI

// Headless counterparts of the iPhone and iPad Dynamic Type, landscape,
// contrast, and statistics journeys in NeoAnki2MobileUITests. Pixel
// geometry and XCTest accessibility audits need a GUI session; these tests
// cover the decisions behind them: which controls a state exposes, the grade
// grid and capture layouts chosen for a text size and width, and the colors
// and touch targets the audits measure.

/// UIKit's body text size for the content-size categories the journeys use.
/// The grade grid measures its labels at these sizes on iOS.
private enum BodyPointSize {
    static let large: CGFloat = 17
    static let extraExtraExtraLarge: CGFloat = 23
    static let accessibilityExtraExtraExtraLarge: CGFloat = 53
}

/// Phone footer widths: the window minus the footer's 16-point insets.
private enum FooterWidth {
    static let phonePortrait: CGFloat = 393 - 32
    static let phoneLandscape: CGFloat = 852 - 2 * 59 - 32
}

private func widestGradeLabel(_ mode: StudyGradingMode, pointSize: CGFloat) -> CGFloat {
    let font = NSFont.systemFont(ofSize: pointSize)
    return mode.choices.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 44
}

/// Every grade button in a row of `columns` keeps its whole label inside the
/// button's 16-point insets, so no label wraps mid-word.
private func labelsFit(columns: Int, footerWidth: CGFloat, widestLabel: CGFloat) -> Bool {
    let buttonWidth = (footerWidth - CGFloat(columns - 1) * 8) / CGFloat(columns)
    return buttonWidth >= widestLabel + 32
}

private func relativeLuminance(_ color: Color) throws -> Double {
    let srgb = try #require(NSColor(color).usingColorSpace(.sRGB))
    func linear(_ component: CGFloat) -> Double {
        let value = Double(component)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent) + 0.0722 * linear(srgb.blueComponent)
}

private func contrast(_ first: Color, _ second: Color) throws -> Double {
    let (a, b) = (try relativeLuminance(first), try relativeLuminance(second))
    return (max(a, b) + 0.05) / (min(a, b) + 0.05)
}

@Suite(.serialized) @MainActor struct IOSAccessibilityPresentationJourneyTests {
    @Test func largestTypeDarkHighContrastLandscapeLibraryKeepsAddFirstItemAudited() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let library = MobileLibraryPresentation(
            itemCount: try await journey.model.loadBrowse(scope: .allDecks).count,
            concealsAnswers: journey.model.concealsAnswers)
        #expect(library.showsAddFirstItem, "An empty Library offers Add First Item in every orientation")
        // Contrast audit: action text in both appearances and white labels on
        // filled actions meet WCAG AA against the system backgrounds.
        #expect(try contrast(SharedDesignSystem.mobileTint(for: .dark), .black) >= 4.5)
        #expect(try contrast(SharedDesignSystem.mobileTint(for: .light), .white) >= 4.5)
        #expect(try contrast(Color(red: 0.12, green: 0.38, blue: 0.72), .white) >= 4.5)
        // Hit-region audit: shared controls reserve Apple's minimum touch target.
        #expect(SharedDesignSystem.minimumTouchTarget >= 44)
    }

    @Test func quickWordCaptureLargestTypeScrollsHeaderWithContent() {
        // The capture model's lookup, save, and refocus are covered by
        // WordCaptureTests; this covers the large-text layout that keeps the
        // header and fields reachable above the Add button.
        #expect(WordCaptureLayout.scrollsHeader(isAccessibilitySize: true, isVerticallyCompact: false))
        #expect(WordCaptureLayout.scrollsHeader(isAccessibilitySize: false, isVerticallyCompact: true))
        #expect(!WordCaptureLayout.scrollsHeader(isAccessibilitySize: false, isVerticallyCompact: false))
    }

    @Test func largeTextGradesReflowWithoutBreakingLabels() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignUITestSeeder.seed)
        defer { journey.cleanup() }
        let root = try journey.deck(named: "Study Fixtures")
        let deck = try #require(journey.model.decks.first { $0.name == "reveal" && $0.parentID == root.id })
        let session = try await journey.study(.deck(deck.id), title: deck.name)
        session.performPrimaryAction()
        let screen = try MobileStudyScreen(session)
        guard case let .grades(choices) = screen.chrome.footer else {
            Issue.record("Show Answer must reach grading"); return
        }
        #expect(choices.map(\.title) == ["Again", "Hard", "Good", "Easy"])

        let widest = widestGradeLabel(.standard, pointSize: BodyPointSize.extraExtraExtraLarge)
        let columns = StudyGradeGrid.columnCount(choiceCount: choices.count, widestLabelWidth: widest,
                                                 footerWidth: FooterWidth.phonePortrait, isAccessibilitySize: false)
        // Rows are full and equal: four across, or two rows of two, never 3 + 1.
        #expect(choices.count % columns == 0)
        #expect(labelsFit(columns: columns, footerWidth: FooterWidth.phonePortrait, widestLabel: widest),
                "Grade labels must fit without wrapping midword")
        // Default text keeps all four grades in one row.
        let regular = widestGradeLabel(.standard, pointSize: BodyPointSize.large)
        #expect(StudyGradeGrid.columnCount(choiceCount: 4, widestLabelWidth: regular,
                                           footerWidth: FooterWidth.phonePortrait, isAccessibilitySize: false) == 4)
    }

    @Test func largestTypeStudyAccessibilityRotationAndKeyboard() async throws {
        let journey = try await MobileJourneyLibrary(seed: MobileRedesignUITestSeeder.seed)
        defer { journey.cleanup() }
        let root = try journey.deck(named: "Study Fixtures")
        let deck = try #require(journey.model.decks.first { $0.name == "type" && $0.parentID == root.id })
        let session = try await journey.study(.deck(deck.id), title: deck.name)
        var screen = try MobileStudyScreen(session)
        #expect(screen.chrome.showsEndButton)
        #expect(screen.prompt == ["Practice type: what do you remember?"])
        #expect(screen.chrome.footer == .primaryAction(title: "Check Answer"))
        session.updateTypedAnswer("Paris")
        session.performPrimaryAction()
        screen = try MobileStudyScreen(session)
        #expect(screen.verdict == "answerCorrect")
        #expect(screen.answer == ["Paris"])
        guard case let .grades(choices) = screen.chrome.footer else {
            Issue.record("Check Answer must reach grading"); return
        }

        let widest = widestGradeLabel(.standard, pointSize: BodyPointSize.accessibilityExtraExtraExtraLarge)
        for footer in [FooterWidth.phonePortrait, FooterWidth.phoneLandscape] {
            let columns = StudyGradeGrid.columnCount(choiceCount: choices.count, widestLabelWidth: widest,
                                                     footerWidth: footer, isAccessibilitySize: true)
            // Accessibility text reflows grades into rows of at most two, so
            // Good sits below Again in portrait and after rotation.
            #expect(columns <= 2)
            let goodIndex = try #require(choices.firstIndex { $0.title == "Good" })
            #expect(goodIndex / columns > 0, "Accessibility text must reflow grades into multiple rows")
            #expect(labelsFit(columns: columns, footerWidth: footer, widestLabel: widest),
                    "Grade labels must remain whole at the largest text size")
            let buttonWidth = (footer - CGFloat(columns - 1) * 8) / CGFloat(columns)
            #expect(buttonWidth >= SharedDesignSystem.minimumTouchTarget)
        }
        #expect(SharedDesignSystem.minimumTouchTarget >= 44, "Check Answer and grades keep 44-point targets")

        await session.grade(.good)
        #expect(session.isComplete)
        #expect(StudySessionPresentation(session: session, gradingMode: .standard).completionTitle == "Session Complete")
    }

    @Test func statisticsNavigationShowsTotalsAndExport() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let model = journey.model
        // Home no longer carries learning-time or card-progress summaries.
        let learningSummaries = ["viewLearningTime"] + StatisticsScreenElement.allCases.map(\.title)
        var home = MobileHomePresentation(itemCount: model.allDecksSummary.itemCount,
                                          topLevelDeckIDs: model.decks.filter { $0.parentID == nil }.map(\.id))
        #expect(home.controlIdentifiers.first == "mobileHome")
        #expect(Set(home.controlIdentifiers).isDisjoint(with: learningSummaries))
        try await journey.addBasicItem(front: "Statistics question", back: "Statistics answer")
        let session = try await journey.study()
        session.revealAnswer()
        await session.grade(.good)
        await model.endStudy()
        home = MobileHomePresentation(itemCount: model.allDecksSummary.itemCount,
                                      topLevelDeckIDs: model.decks.filter { $0.parentID == nil }.map(\.id))
        #expect(home.controlIdentifiers == ["mobileHome", "firstStudyGuide", "scopes"])
        #expect(Set(home.controlIdentifiers).isDisjoint(with: learningSummaries), "Studying adds no summaries to Home")

        model.section = .statistics
        #expect(model.section.mobileTitle == "Statistics")
        let statistics = model.features.makeStatistics(scope: model.statisticsScope, sessionID: model.statisticsSessionID,
                                                       section: model.statisticsSection)
        await statistics.refresh()
        #expect(statistics.error == nil)
        #expect(statistics.section == .overview, "Overview shows the statistics totals")
        let snapshot = try #require(statistics.snapshot, "Export CSV is enabled once a snapshot loads")
        #expect(snapshot.reviewCount == 1)
        #expect(!snapshot.csv.isEmpty)
        // Statistics owns both summaries: learning time in the Overview
        // totals and card progress as a Memory chart, each with data.
        #expect(StatisticsScreenElement.learningTime.section == .overview)
        #expect(StatisticsScreenElement.totalsIdentifier == "statisticsTotals")
        #expect(StatisticsScreenElement.cardProgress.section == .memory)
        #expect(!snapshot.phases.isEmpty)
        statistics.section = StatisticsScreenElement.cardProgress.section
        #expect(statistics.section == .memory)
        model.section = .home
        #expect(model.section == .home)
    }

    @Test func statisticsAtAccessibilityTextSizeStacksAndKeepsScope() async throws {
        let journey = try await MobileJourneyLibrary()
        defer { journey.cleanup() }
        let statistics = journey.model.features.makeStatistics(scope: .allDecks, sessionID: nil, section: nil)
        await statistics.refresh()
        #expect(statistics.error == nil)
        #expect(statistics.query.scope == .allDecks, "The scope picker reflects the query")
        // Accessibility sizes stack the deck-activity charts and legend into
        // one column instead of placing them side by side.
        #expect(StatisticsDeckActivityLayout(isAccessibilitySize: true) == .stacked)
        #expect(StatisticsDeckActivityLayout(isAccessibilitySize: false) == .adaptive)
    }
}

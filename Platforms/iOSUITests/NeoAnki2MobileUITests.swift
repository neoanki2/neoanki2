import XCTest
import UIKit
import NeoAnkiCore
@testable import NeoAnkiMobile

@MainActor
class NeoAnki2MobileUITestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        addUIInterruptionMonitor(withDescription: "App icon badge permission") { alert in
            MainActor.assumeIsolated {
                guard Self.isBadgePermissionAlert(alert) else { return false }
                alert.buttons["Allow"].tap()
                return true
            }
        }
        MainActor.assumeIsolated {
            // A fresh Simulator can report an unknown device orientation while
            // its interface is already portrait. Reassigning portrait then waits
            // for a redundant confirmation and can time out before app launch.
            // Inspect the actual Simulator pixels and rotate only when necessary.
            var interfaceSize = XCUIScreen.main.screenshot().image.size
            if interfaceSize.width >= interfaceSize.height
                || XCUIDevice.shared.orientation == .portraitUpsideDown {
                XCUIDevice.shared.orientation = .portrait
                interfaceSize = XCUIScreen.main.screenshot().image.size
            }
            XCTAssertGreaterThan(interfaceSize.width, 0, "The Simulator screen must be available")
            XCTAssertGreaterThan(interfaceSize.height, interfaceSize.width,
                                 "Each journey must begin with a portrait interface")
        }
    }

    override func tearDown() {
        let description = MainActor.assumeIsolated { XCUIApplication().debugDescription }
        let tree = XCTAttachment(string: description)
        tree.name = "End accessibility tree"
        tree.lifetime = .keepAlways
        add(tree)
        super.tearDown()
    }

    func launchApp(
        additionalArguments: [String] = [],
        environment: [String: String] = [:],
        alternateFixtureDestination: String? = nil
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
            "-NeoAnkiUITestingReset",
        ] + additionalArguments
        app.launchEnvironment.merge(environment) { _, requested in requested }
        app.launch()
        // Populated fixtures can request badges during bootstrap, before the
        // first app gesture can trigger an interruption monitor.
        if environment["NEOANKI_TEST_SCENARIO"] == "mobile-redesign" {
            allowBadgePermissionIfPresented(timeout: 10)
            // Home has no navigation bar; another fixture destination does.
            let home = app.descendants(matching: .any)["mobileHome"]
            let alternate = alternateFixtureDestination.map { app.navigationBars[$0] }
            XCTAssertTrue(waitUntil(timeout: 20) { home.exists || alternate?.exists == true })
            let fixtureFailure = app.alerts["Visual Fixture Failed"]
            XCTAssertFalse(fixtureFailure.exists, fixtureFailure.debugDescription)
        }
        return app
    }

    private static func isBadgePermissionAlert(_ alert: XCUIElement) -> Bool {
        alert.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "NeoAnki2", "Notifications"
        )).firstMatch.exists && alert.buttons["Allow"].exists
    }

    func allowBadgePermissionIfPresented(timeout: TimeInterval = 5) {
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitUntilExists(timeout: timeout), Self.isBadgePermissionAlert(alert) {
            alert.buttons["Allow"].tap()
        }
    }

    func focusAuthoringField(_ field: XCUIElement, in app: XCUIApplication) {
        // The dictionary section can place the next field beneath the keyboard
        // accessory. Dismiss it before scrolling to the field's real hit target.
        if app.keyboards.firstMatch.exists {
            let done = app.buttons["add-card-keyboard-done"]
            XCTAssertTrue(done.waitUntilExists(timeout: 5))
            done.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitUntilGone(timeout: 5))
        }
        scrollToAndTap(field, in: app)
    }

    func openItemTypeStudioCatalog(in app: XCUIApplication) {
        open("Create", in: app)
        let destination = app.buttons["Item Types & Card Setups"]
        scrollToAndTap(destination, in: app)
        XCTAssertTrue(app.navigationBars["Item Types"].waitUntilExists(timeout: 10))
    }

    func createNewBasicItemType(in app: XCUIApplication) {
        app.buttons["item-types.new"].tap()
        let basic = app.buttons["item-types.new-basic"]
        XCTAssertTrue(basic.waitUntilExists(timeout: 3))
        basic.tap()
    }

    func scrollToAndTap(
        _ element: XCUIElement,
        in app: XCUIApplication,
        surface: XCUIElement? = nil,
        preferredDirection: MobileScrollDirection? = nil,
        maximumSteps: Int = 8,
        acceptsPartialVisibility: Bool = false,
        bottomClearance: CGFloat = 0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        scrollTo(
            element,
            in: app,
            surface: surface,
            preferredDirection: preferredDirection,
            maximumSteps: maximumSteps,
            acceptsPartialVisibility: acceptsPartialVisibility,
            bottomClearance: bottomClearance,
            file: file,
            line: line
        )
        element.tap()
    }

    func scrollTo(
        _ element: XCUIElement,
        in app: XCUIApplication,
        surface: XCUIElement? = nil,
        preferredDirection: MobileScrollDirection? = nil,
        maximumSteps: Int = 8,
        acceptsPartialVisibility: Bool = false,
        bottomClearance: CGFloat = 0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        func isReachable() -> Bool {
            guard element.exists, element.isHittable else { return false }
            let frame = element.frame
            let navigationBars = activeNavigationBars(in: app)
            if navigationBars.contains(where: { $0.frame.contains(frame) }) {
                return true
            }
            let contentTop = navigationBars.map(\.frame.maxY).max() ?? app.frame.minY
            let tabBar = app.tabBars.firstMatch
            var contentBottom = tabBar.exists && tabBar.isHittable && tabBar.frame.minY > app.frame.midY
                ? tabBar.frame.minY : app.frame.maxY
            let captureAdd = app.buttons["word-capture-add"]
            if captureAdd.exists && captureAdd.isHittable {
                // Capture keeps Add above the keyboard. Scroll targets must be
                // fully above that footer, including its 12-point top padding.
                contentBottom = min(contentBottom, captureAdd.frame.minY - 12)
            }
            var usableContent = CGRect(
                x: app.frame.minX,
                y: contentTop,
                width: app.frame.width,
                height: max(0, contentBottom - bottomClearance - contentTop)
            )
            if captureAdd.exists && captureAdd.isHittable {
                let content = app.scrollViews["word-capture-content"]
                if content.exists, !element.identifier.isEmpty,
                   content.descendants(matching: .any).matching(identifier: element.identifier).count > 0 {
                    usableContent = usableContent.intersection(content.frame)
                }
            }
            if acceptsPartialVisibility {
                return frame.intersects(usableContent)
            }
            // Native hit testing can accept a partly covered control. A control
            // that fits must clear both navigation and the floating tab bar in
            // full before a tap or audit. Taller scrolling rows keep a visible
            // activation point because their full bounds cannot fit at once.
            if frame.height <= usableContent.height {
                return usableContent.contains(frame)
            }
            return usableContent.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        if let surface {
            XCTAssertTrue(surface.waitUntilExists(timeout: 5), file: file, line: line)
            let frame = surface.frame
            XCTAssertTrue(
                !frame.isEmpty && frame.minX.isFinite && frame.minY.isFinite
                    && frame.maxX.isFinite && frame.maxY.isFinite
                    && frame.intersects(app.frame),
                "The explicit scrolling surface must have visible, finite bounds",
                file: file, line: line
            )
        }
        // A native Form container may not itself be a hittable accessibility
        // element even when its visible children are. Known editors bind their
        // real scroll surface instead of falling back to application gestures.
        let scrollingSurface = surface ?? scrollingSurface(for: element, in: app)
        let navigationBottom = activeNavigationBars(in: app)
            .map(\.frame.maxY)
            .max() ?? app.frame.minY
        let inferredDirection: MobileScrollDirection = if element.exists
            && element.frame.midY < navigationBottom { .towardTop } else { .towardBottom }
        let firstDirection = preferredDirection ?? inferredDirection
        let directions: [MobileScrollDirection] = [
            firstDirection,
            firstDirection == .towardBottom ? .towardTop : .towardBottom,
        ]
        for direction in directions {
            for _ in 0..<maximumSteps {
                if isReachable() { break }
                scrollOneStep(on: scrollingSurface, direction: direction)
            }
            if isReachable() { break }
        }
        XCTAssertTrue(element.waitUntilExists(timeout: 2), file: file, line: line)
        XCTAssertTrue(isReachable(), "Element is not reachable: \(element)", file: file, line: line)
    }

    func auditVisibleContent(
        in app: XCUIApplication,
        for auditTypes: XCUIAccessibilityAuditType = [.contrast, .hitRegion, .sufficientElementDescription]
    ) throws {
        try app.performAccessibilityAudit(for: auditTypes) { issue in
            let diagnostic = XCTAttachment(string: "\(issue.auditType): \(issue.element?.debugDescription ?? "No element")")
            diagnostic.name = "Audit failure element"
            diagnostic.lifetime = .keepAlways
            self.add(diagnostic)
            let captureAdd = app.buttons["word-capture-add"]
            let isCapture = captureAdd.exists && captureAdd.isHittable
            guard issue.auditType == .contrast, let element = issue.element,
                  element.elementType == .staticText,
                  (isCapture || ["Front", "Back", "Legacy Notes", "Preview", "Practice type: what do you remember?", "Paris", "Matches"].contains(element.label)),
                  let scroll = app.scrollViews.allElementsBoundByIndex.first(where: { scroll in
                      scroll.staticTexts.matching(NSPredicate(format: "label == %@", element.label))
                          .allElementsBoundByIndex.contains { $0.frame == element.frame }
                  })
            else { return false }
            // XCTest samples identified fixture text outside its scrolling
            // viewport. Pixel contrast there is undefined. Re-audit the real
            // question after scrolling it into view; never exclude controls,
            // horizontal overflow, or fully visible text. Capture audits both
            // the editor and the fully visible header separately below.
            var visible = app.windows.firstMatch.frame.intersection(scroll.frame)
            let bottom = isCapture ? min(visible.maxY, captureAdd.frame.minY - 8) : visible.maxY
            let top = self.activeNavigationBars(in: app)
                .map(\.frame.maxY).max() ?? visible.minY
            visible.origin.y = max(visible.minY, top)
            visible.size.height = max(0, bottom - visible.minY)
            let frame = element.frame
            let horizontallyContained = frame.minX >= visible.minX && frame.maxX <= visible.maxX
            let verticallyClipped = frame.minY < visible.minY || frame.maxY > visible.maxY
            return !frame.isEmpty && horizontallyContained && verticallyClipped

        }
    }

    enum MobileScrollDirection: Equatable {
        case towardTop
        case towardBottom
    }

    private func activeNavigationBars(in app: XCUIApplication) -> [XCUIElement] {
        // A sheet can leave the presenting screen's bar in the accessibility
        // tree. Its bottom can extend below the sheet's inline bar, falsely marking
        // the visible capture header as occluded and provoking needless drags.
        for title in ["Set Up This Pair", "Add Word"] {
            let bar = app.navigationBars[title]
            if bar.exists { return [bar] }
        }
        return app.navigationBars.allElementsBoundByIndex.filter(\.isHittable)
    }

    func scrollingSurface(for element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        // Navigation can remove a surface between query evaluation and filtering.
        // Bind to its accessibility identity so a shifting index cannot resolve
        // to a different surface, and ignore identities that already disappeared.
        let candidates = (
            app.scrollViews.allElementsBoundByAccessibilityElement
                + app.collectionViews.allElementsBoundByAccessibilityElement
        ).filter { candidate in
            candidate.exists
                && candidate.label != "Sidebar"
                && candidate.isHittable
                && !candidate.frame.isEmpty
                && candidate.frame.intersects(app.frame)
        }
        guard !candidates.isEmpty else { return app }

        if element.exists {
            let targetX = element.frame.midX
            let horizontallyContaining = candidates.filter {
                $0.frame.minX <= targetX && targetX <= $0.frame.maxX
            }
            if let mostSpecific = horizontallyContaining.min(by: {
                $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
            }) {
                return mostSpecific
            }
        }

        // Before a lazy Form row exists there is no target x-position to use.
        // Prefer the rightmost surface so iPad's navigation sidebar cannot win
        // merely because it is tall or has no accessibility label.
        return candidates.max(by: { lhs, rhs in
            if lhs.frame.maxX != rhs.frame.maxX {
                return lhs.frame.maxX < rhs.frame.maxX
            }
            return lhs.frame.width * lhs.frame.height < rhs.frame.width * rhs.frame.height
        }) ?? app
    }

    /// Use bounded short drags so tall rows are not skipped and native swipe
    /// momentum cannot continue while the next accessibility query begins.
    func scrollOneStep(on surface: XCUIElement, direction: MobileScrollDirection) {
        let upper = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34))
        let lower = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64))
        let (start, end) = switch direction {
        case .towardBottom: (lower, upper)
        case .towardTop: (upper, lower)
        }
        start.press(
            forDuration: 0.01,
            thenDragTo: end,
            withVelocity: .fast,
            thenHoldForDuration: 0
        )
    }

    func firstCardSetupButton(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "itemTypeStudio.cardSetup.")
        ).firstMatch
    }

    func clearText(in field: XCUIElement) {
        XCTAssertTrue(field.waitUntilExists(timeout: 5))
        field.tap()
        let current = field.value as? String ?? ""
        guard !current.isEmpty else { return }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
    }

    func assertNoHorizontalOverflow(
        in container: XCUIElement,
        viewport: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let containerFrame = container.frame
        let viewportFrame = viewport.frame
        let visibleDescendants = container.descendants(matching: .any).allElementsBoundByIndex.filter {
            !$0.frame.isEmpty
                && $0.frame.intersects(containerFrame)
                && $0.identifier != "AdditionalDimmingOverlay"
                && $0.label != "AdditionalDimmingOverlay"
                // Native Form background containers bleed beyond the scroll
                // viewport. Measure controls, text, images, and named groups.
                && !($0.elementType == .other && $0.identifier.isEmpty && $0.label.isEmpty)
        }
        XCTAssertFalse(visibleDescendants.isEmpty, "No visible editor content to measure", file: file, line: line)
        for element in visibleDescendants {
            XCTAssertGreaterThanOrEqual(
                element.frame.minX,
                max(containerFrame.minX, viewportFrame.minX) - 1,
                "Editor descendant overflows the leading edge: \(element)",
                file: file,
                line: line
            )
            XCTAssertLessThanOrEqual(
                element.frame.maxX,
                min(containerFrame.maxX, viewportFrame.maxX) + 1,
                "Editor descendant overflows the trailing edge: \(element)",
                file: file,
                line: line
            )
        }
    }

    func assertAccessibilityTraversalOrder(
        _ orderedElements: [(XCUIElement, XCUIElement.ElementType)],
        in container: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let accessibilityElements = container.descendants(matching: .any)
            .allElementsBoundByAccessibilityElement
        var previousIndex = -1

        for (element, expectedType) in orderedElements {
            XCTAssertTrue(element.waitUntilExists(timeout: 5), file: file, line: line)
            XCTAssertEqual(element.elementType, expectedType, file: file, line: line)
            XCTAssertFalse(
                element.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                "VoiceOver element has no spoken label: \(element)",
                file: file,
                line: line
            )
            let index = accessibilityElements.firstIndex { candidate in
                candidate.identifier == element.identifier
            }
            XCTAssertNotNil(
                index,
                "Element is missing from the accessibility traversal: \(element.identifier)",
                file: file,
                line: line
            )
            if let index {
                XCTAssertGreaterThan(
                    index,
                    previousIndex,
                    "Accessibility traversal does not follow the editor's logical order",
                    file: file,
                    line: line
                )
                previousIndex = index
            }
        }

        for pair in zip(orderedElements, orderedElements.dropFirst()) {
            let upper = pair.0.0.frame
            let lower = pair.1.0.frame
            XCTAssertLessThanOrEqual(
                upper.minY,
                lower.minY,
                "Accessibility traversal order disagrees with the visual top-to-bottom order",
                file: file,
                line: line
            )
        }
    }

    func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    func open(_ title: String, in app: XCUIApplication) {
        let tabDestination = app.tabBars.buttons[title]
        let sidebarDestination = app.buttons["top-level-\(title.lowercased())"]
        XCTAssertTrue(
            waitUntil(timeout: 2, condition: {
                tabDestination.exists || sidebarDestination.exists
            }),
            "App navigation unavailable: \(title)"
        )
        if sidebarDestination.exists {
            XCTAssertFalse(app.tabBars.firstMatch.exists, "iPad must have one top-level navigation surface")
        }
        let destination = sidebarDestination.exists
            ? sidebarDestination
            : tabDestination

        for _ in 0..<3 {
            guard destination.waitUntilExists(timeout: 5) else { continue }
            if destination.isSelected { return }
            destination.tap()
            if waitUntil(timeout: 5, condition: {
                destination.isSelected && (title == "Home"
                    ? app.descendants(matching: .any)["mobileHome"].exists
                    : app.navigationBars.firstMatch.exists)
            }) {
                return
            }
        }

        XCTFail("Failed to open \(title) destination")
    }

    @available(iOS 17.0, *)
    func launchItemTypeStudioAuditApp(section: String? = nil) -> XCUIApplication {
        XCUIDevice.shared.orientation = .landscapeRight
        addTeardownBlock {
            XCUIDevice.shared.orientation = .portrait
        }
        var arguments = [
            "-NeoAnkiUITestingAccessibility",
            "-NeoAnkiUITestingCardSetupAccessibilityEditor",
        ]
        if let section {
            arguments += [
                "-NeoAnkiUITestingCardSetupAccessibilitySection",
                section,
            ]
        }
        return launchApp(
            additionalArguments: arguments,
            environment: ["NEOANKI_TEST_SCENARIO": "item-type-studio"]
        )
    }

    @available(iOS 17.0, *)
    func assertItemTypeStudioAuditSection(
        _ section: String,
        realElementType: XCUIElement.ElementType,
        realElementLabel: String,
        description: String
    ) throws {
        let app = launchItemTypeStudioAuditApp(section: section)
        let editor = app.descendants(matching: .any)["cardSetupEditor"]
        XCTAssertTrue(editor.waitUntilExists(timeout: 15))
        XCTAssertTrue(waitUntil(timeout: 5) {
            let frame = app.windows.firstMatch.frame
            guard frame.width > frame.height, abs(frame.minX) < 1, abs(frame.minY) < 1 else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            return app.windows.firstMatch.frame == frame
        })
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let marker = app.descendants(matching: .any)[
            "cardSetupEditor.auditSection.\(section)"
        ]
        XCTAssertTrue(
            waitUntil(timeout: 5, condition: {
                // The gated host mounts this marker with the requested real
                // section before the complete, natively scrolling editor.
                // Landscape XCTest rotates frames even when rendering is
                // correct, so the real control is asserted separately.
                marker.exists
            }),
            "Audit navigation did not reveal \(description)"
        )
        XCTAssertTrue(
            app.descendants(matching: realElementType)[realElementLabel]
                .firstMatch.waitUntilExists(timeout: 5),
            "Audit section did not render its real \(description) control"
        )
        assertNoHorizontalOverflow(in: editor, viewport: app)
        // One combined audit traverses the accessibility tree once. Running
        // each audit kind separately triples this cost without adding coverage.
        try auditVisibleContent(in: app)
        if section == "preview" {
            let question = app.buttons["Front"].firstMatch
            let scroll = app.scrollViews["cardSetupEditor"]
            for _ in 0..<12 {
                let viewport = app.windows.firstMatch.frame
                let top = app.navigationBars.firstMatch.frame.maxY
                let frame = question.frame
                if question.isHittable && frame.minY >= top && frame.maxY <= viewport.maxY { break }
                let upper = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                let lower = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                let movesTowardTop = frame.minY < top
                (movesTowardTop ? upper : lower).press(forDuration: 0.01,
                    thenDragTo: movesTowardTop ? lower : upper,
                    withVelocity: .slow, thenHoldForDuration: 0.1)
            }
            let diagnostic = XCTAttachment(string: app.debugDescription)
            diagnostic.name = "Scrolled preview accessibility tree"
            diagnostic.lifetime = .keepAlways
            add(diagnostic)
            XCTAssertTrue(question.isHittable)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(question.frame))
            try auditVisibleContent(in: app)
        }
    }
}

@MainActor
final class MobileNavigationUITests: NeoAnki2MobileUITestCase {
    func testAddWordOpensContextualCaptureAndExplainsUnavailableGeneration() throws {
        let app = launchApp(additionalArguments: ["-vocabularyLearningLanguage", "en", "-vocabularyMeaningLanguage", "en"],
                            environment: ["NEOANKI_TEST_SCENARIO": "mobile-vocabulary"])
        open("Create", in: app)
        XCTAssertFalse(app.buttons["Create Vocabulary Set"].exists)
        let entry = app.buttons["create-add-word"]
        XCTAssertTrue(entry.waitUntilExists(timeout: 10)); entry.tap()
        let expression = app.textFields["vocabulary-set-word"]
        XCTAssertTrue(expression.waitUntilExists(timeout: 10))
        expression.tap(); expression.typeText("swift")
        let find = app.buttons["vocabulary-find-examples"]
        XCTAssertTrue(find.isEnabled && find.isHittable)
        find.tap()
        let missingExample = app.staticTexts["vocabulary-dictionary-example-unavailable"]
        XCTAssertTrue(missingExample.waitUntilExists(timeout: 15))
        let explanation = app.staticTexts["vocabulary-generation-unavailable"]
        XCTAssertTrue(explanation.waitUntilExists(timeout: 15))
        XCTAssertTrue(explanation.label.contains("Apple Intelligence"))
        XCTAssertTrue(explanation.label.contains("Enter an example sentence below."))
        XCTAssertTrue(app.descendants(matching: .any)["vocabulary-set-sentence"].firstMatch.exists)
        XCTAssertTrue(find.isEnabled)
    }

    func testKnownWordsAndContextualVocabularyCapture() throws {
        let app = launchApp(additionalArguments: ["-vocabularyLearningLanguage", "es",
                                                   "-vocabularyMeaningLanguage", "en"])
        open("Library", in: app)
        let knownWords = app.staticTexts["Known Words"]
        XCTAssertTrue(knownWords.waitUntilExists(timeout: 8))
        knownWords.tap()
        let add = app.buttons["known-words-add"]
        XCTAssertTrue(add.waitUntilExists(timeout: 8))
        add.tap()
        let word = app.textFields["vocabulary-set-word"]
        XCTAssertTrue(word.waitUntilExists(timeout: 8))
        word.tap(); word.typeText("hola")
        app.buttons["vocabulary-set-save"].tap()
        XCTAssertTrue(app.staticTexts["hola"].waitUntilExists(timeout: 8))

        add.tap()
        XCTAssertTrue(word.waitUntilExists(timeout: 8))
        let mode = app.buttons["Create Cards"]
        XCTAssertTrue(mode.waitUntilExists(timeout: 8)); mode.tap()
        XCTAssertTrue(app.navigationBars["Add Word"].waitUntilExists(timeout: 5))
        word.tap(); word.typeText("laguna")
        let sentence = app.descendants(matching: .any)["vocabulary-set-sentence"].firstMatch
        XCTAssertTrue(sentence.waitUntilExists(timeout: 8)); sentence.tap()
        sentence.typeText("La laguna queda cerca de la casa.")
        let meaning = app.descendants(matching: .any)["vocabulary-set-meaning"].firstMatch
        XCTAssertTrue(meaning.waitUntilExists(timeout: 8)); meaning.tap()
        meaning.typeText("lagoon")
        let save = app.buttons["vocabulary-set-save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(add.waitUntilExists(timeout: 8))
        XCTAssertFalse(app.staticTexts["laguna"].exists)
        // A word with cards is listed under Learning instead of disappearing.
        let learning = app.buttons.matching(NSPredicate(format: "label == 'Learning' OR label BEGINSWITH 'Learning ('")).firstMatch
        XCTAssertTrue(learning.waitUntilExists(timeout: 5)); learning.tap()
        XCTAssertTrue(app.staticTexts["laguna"].waitUntilExists(timeout: 8))

        open("Home", in: app)
        let study = app.buttons["Study"]
        XCTAssertTrue(study.waitUntilExists(timeout: 8)); study.tap()
        let reveal = app.buttons["Show Answer"]
        XCTAssertTrue(reveal.waitUntilExists(timeout: 12))
        XCTAssertTrue(app.staticTexts["La laguna queda cerca de la casa."].exists)
        reveal.tap()
        XCTAssertTrue(app.staticTexts["lagoon"].waitUntilExists(timeout: 5))
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 12))
    }

    func testTopLevelProductNavigation() throws {
        let app = launchApp()
        for title in ["Home", "Library", "Create", "Statistics", "Settings"] {
            open(title, in: app)
            // Home is identified by the selected tab or sidebar row, not a title.
            let screen = title == "Home"
                ? app.descendants(matching: .any)["mobileHome"]
                : app.navigationBars[title]
            XCTAssertTrue(screen.waitUntilExists(timeout: 3))
        }
    }
}

@MainActor
final class MobileDeckUITests: NeoAnki2MobileUITestCase {
    func testDeckCreateRenameAndDeleteJourney() throws {
        let app = launchApp()
        open("Create", in: app)
        app.buttons["New Deck"].tap()
        let name = app.textFields["e.g. Spanish vocabulary"]
        XCTAssertTrue(name.waitUntilExists(timeout: 3))
        name.tap(); name.typeText("Reading")
        app.buttons["new-deck-create"].tap()

        open("Home", in: app)
        XCTAssertTrue(app.staticTexts["Reading"].waitUntilExists(timeout: 5))
        app.staticTexts["Reading"].tap()
        let counts = app.descendants(matching: .any)["scopeHomeCardStates"]
        XCTAssertTrue(counts.waitUntil(timeout: 5) { $0.exists && $0.label.contains("0 total cards") })
        app.buttons["Deck Settings"].tap()
        let editor = app.textFields["Name"]
        XCTAssertTrue(editor.waitUntilExists(timeout: 3))
        editor.tap()
        editor.typeText(" Essays")
        app.buttons["Save"].tap()
        XCTAssertTrue(
            app.navigationBars["Reading Essays"].waitUntilExists(timeout: 10),
            "Renamed deck did not become visible after saving"
        )

        app.buttons["Deck Settings"].tap()
        app.buttons["Delete Deck"].tap()
        app.buttons["Delete and Unassign Items"].tap()
        XCTAssertTrue(
            app.staticTexts["Reading Essays"].waitUntilGone(timeout: 10),
            "Deleted deck remained visible"
        )
    }
}

@MainActor
final class MobileCardJourneyUITests: NeoAnki2MobileUITestCase {
    func testSaveFromStudyEditorDismissesAndPersistsTheCorrection() throws {
        let nonce = ProcessInfo.processInfo.environment["NEOANKI_EDITOR_GATE_NONCE"] ?? UUID().uuidString
        let original = "Original study question " + nonce.uppercased()
        let app = launchApp(environment: ["NEOANKI_TEST_HOLD_EDIT_BADGE": "1", "NEOANKI_EDITOR_GATE_NONCE": nonce])
        open("Create", in: app)
        app.buttons["New Item"].tap()
        let front = app.textFields["add-card-field-front"]
        XCTAssertTrue(front.waitUntilExists(timeout: 5))
        front.tap(); front.typeText(original)
        let back = app.textFields["add-card-field-back"]
        focusAuthoringField(back, in: app); back.typeText("Original answer")
        app.buttons["add-card-keyboard-done"].tap()
        app.buttons["add-card-save"].tap()
        open("Home", in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { app.buttons["Study"].exists && app.buttons["Study"].isEnabled })
        app.buttons["Study"].tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 15))
        app.buttons["More"].tap()
        app.buttons["Edit Current Item"].tap()
        let editor = app.navigationBars["Edit Item"]
        XCTAssertTrue(editor.waitUntilExists(timeout: 5))
        let answerField = app.descendants(matching: .any)["edit-card-field-back"]
        XCTAssertTrue(answerField.waitUntilExists(timeout: 5))
        answerField.tap()
        answerField.typeText("corrected")
        let corrected = try XCTUnwrap(answerField.value as? String)
        XCTAssertTrue(corrected.contains("corrected"))
        XCTAssertNotEqual(corrected, "Original answer")
        app.buttons["Save"].tap()
        XCTAssertTrue(editor.waitUntilGone(timeout: 10), "Save must dismiss the nested editor and return to study")
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 5))
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.staticTexts[corrected].waitUntilExists(timeout: 5))
        app.buttons["More"].tap()
        app.buttons["Edit Current Item"].tap()
        XCTAssertTrue(editor.waitUntilExists(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["edit-card-field-back"].value as? String, corrected)
        app.buttons["Cancel"].tap()
        app.buttons["endStudySession"].tap()
        app.terminate()
        app.launchArguments.removeAll { $0 == "-NeoAnkiUITestingReset" }
        app.launch()
        open("Library", in: app)
        let saved = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", original)).firstMatch
        XCTAssertTrue(saved.waitUntilExists(timeout: 10))
        saved.tap()
        XCTAssertTrue(app.staticTexts[corrected].waitUntilExists(timeout: 5))
    }

    func testCreateBrowseAndStudyBasicCardJourney() throws {
        let app = launchApp()
        open("Library", in: app)
        XCTAssertTrue(app.buttons["Add First Item"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.navigationBars["Library"].buttons["Add Item"].exists)

        open("Create", in: app)
        app.buttons["New Item"].tap()

        let front = app.textFields["add-card-field-front"]
        let back = app.textFields["add-card-field-back"]
        XCTAssertTrue(front.waitUntilExists(timeout: 5))
        front.tap()
        front.typeText("Capital of France?")
        focusAuthoringField(back, in: app)
        back.typeText("Paris")
        app.buttons["add-card-keyboard-done"].tap()
        let save = app.buttons["add-card-save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()

        open("Library", in: app)
        let itemLink = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Capital of France?")
        ).firstMatch
        XCTAssertTrue(itemLink.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.navigationBars["Library"].buttons["Add Item"].exists)
        XCTAssertFalse(app.buttons["Add First Item"].exists)
        XCTAssertFalse(app.staticTexts["Paris"].exists, "Concealed answer leaked into Library")
        itemLink.tap()
        XCTAssertTrue(app.navigationBars["Basic"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons["Edit"].exists)
        XCTAssertTrue(app.staticTexts["Paris"].waitUntilExists(timeout: 5))

        open("Home", in: app)
        let start = app.buttons["Study"]
        XCTAssertTrue(start.waitUntilExists(timeout: 5))
        start.tap()
        let reveal = app.buttons["Show Answer"]
        XCTAssertTrue(reveal.waitUntilExists(timeout: 15))
        reveal.tap()
        XCTAssertTrue(app.staticTexts["Paris"].waitUntilExists(timeout: 5))
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 15))
        XCTAssertFalse(app.buttons["endStudySession"].exists)
        XCTAssertTrue(app.buttons["View Session Statistics"].exists)
        let undo = app.buttons["undoLastGrade"]
        XCTAssertTrue(undo.isHittable)
        undo.tap()
        XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 5))
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 15))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 5))
        scrollToAndTap(app.staticTexts["All Decks"], in: app)
        let counts = app.descendants(matching: .any)["scopeHomeCardStates"]
        XCTAssertTrue(counts.waitUntil(timeout: 5) { $0.exists && $0.label.contains("1 learning") })
        XCTAssertTrue(counts.label.contains("1 total card"))
        XCTAssertTrue(counts.label.contains("0 new"))
        XCTAssertTrue(counts.label.contains("0 mature"))
    }
}

@MainActor
final class MobileAuthoringSurfaceUITests: NeoAnki2MobileUITestCase {
    func testAuthoringTransferVocabularyAndSyncConsentSurfaces() throws {
        let app = launchApp()
        open("Create", in: app)
        for title in ["Item Types & Card Setups", "Build Deck"] {
            XCTAssertTrue(app.buttons[title].waitUntilExists(timeout: 3), "Missing \(title)")
        }
        for title in ["Import or Export", "Poem Deck", "Prose Deck", "Vocabulary Packs"] {
            XCTAssertFalse(app.buttons[title].exists, "Unexpected Create action \(title)")
        }
        app.buttons["Build Deck"].tap()
        for title in ["Poem Deck", "Prose Deck"] {
            XCTAssertTrue(app.buttons[title].waitUntilExists(timeout: 3), "Missing \(title)")
        }

        open("Settings", in: app)
        XCTAssertTrue(app.buttons["Import or Export"].waitUntilExists(timeout: 3))
        scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        XCTAssertTrue(app.navigationBars["Vocabulary Packs"].waitUntilExists(timeout: 3))
        XCTAssertTrue(app.buttons["Install Pack…"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.navigationBars["Vocabulary Packs"].buttons["Install Pack"].exists)

        back(app)
        let enableSync = app.buttons["Enable iCloud Sync…"]
        XCTAssertTrue(enableSync.waitUntilExists(timeout: 3))
        enableSync.tap()
        let cancel = app.buttons["Not Now"]
        XCTAssertTrue(cancel.waitUntilExists(timeout: 3))
        XCTAssertTrue(app.buttons["Create Backup & Enable"].waitUntilExists(timeout: 5))
        cancel.tap()
        XCTAssertTrue(enableSync.waitUntilExists(timeout: 3))
    }
}

@MainActor
final class MobileStudioAuthoringUITests: NeoAnki2MobileUITestCase {
    func testItemTypeStudioCreatesEditsAndAtomicallySavesCardSetups() throws {
        let app = launchApp()
        openItemTypeStudioCatalog(in: app)

        createNewBasicItemType(in: app)
        let typeName = app.textFields["item-type-studio.name"]
        XCTAssertTrue(typeName.waitUntilExists(timeout: 5))
        typeName.tap()
        typeName.typeText("Mobile Studio")
        let fieldSummaries = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "item-type-studio.field.", ".summary"))
        XCTAssertEqual(fieldSummaries.count, 2)
        scrollToAndTap(fieldSummaries.element(boundBy: 1), in: app)
        XCTAssertTrue(app.navigationBars["Edit Field"].waitUntilExists(timeout: 5))
        let fieldName = app.textFields.matching(NSPredicate(format: "identifier ENDSWITH %@", ".name")).firstMatch
        XCTAssertEqual(fieldName.value as? String, "Back")
        let moveUp = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ".move-up")).firstMatch
        XCTAssertGreaterThanOrEqual(moveUp.frame.height, 44)
        moveUp.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let firstSetup = firstCardSetupButton(in: app)
        scrollToAndTap(firstSetup, in: app)
        XCTAssertTrue(
            app.descendants(matching: .any)["cardSetupEditor"].waitUntilExists(timeout: 5)
        )

        scrollToAndTap(app.buttons["Layout, Focus"], in: app)
        let mediaAside = app.buttons["cardSetupEditor.layout.mediaAside"]
        scrollToAndTap(mediaAside, in: app)
        XCTAssertTrue(mediaAside.isSelected)

        app.navigationBars.buttons.element(boundBy: 0).tap()
        scrollToAndTap(app.buttons["Availability"], in: app)
        XCTAssertTrue(app.navigationBars["Availability"].waitUntilExists(timeout: 5))
        let availability = app.switches["cardSetupEditor.availability"]
        scrollTo(availability, in: app, bottomClearance: 80)
        XCTAssertGreaterThanOrEqual(availability.frame.height, 44)
        // Activate the native switch itself within its labeled row.
        availability.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil(timeout: 3, condition: {
            switch availability.value {
            case let value as Bool:
                value
            case let value as NSNumber:
                value.boolValue
            case let value as String:
                value == "1" || value.caseInsensitiveCompare("on") == .orderedSame
            default:
                false
            }
        }))
        scrollToAndTap(app.buttons["Add another rule"], in: app)
        XCTAssertTrue(app.segmentedControls.buttons["All rules"].waitUntilExists(timeout: 3))
        app.segmentedControls.buttons["Any rule"].tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let answerMethod = app.buttons["cardSetupEditor.answerMethod"]
        scrollToAndTap(answerMethod, in: app, preferredDirection: .towardTop)
        XCTAssertTrue(app.buttons["Audio Submission"].waitUntilExists(timeout: 3))
        app.buttons["Audio Submission"].tap()
        XCTAssertTrue(app.buttons["Remove Answer and Continue"].waitUntilExists(timeout: 3))
        app.buttons["Remove Answer and Continue"].tap()
        XCTAssertTrue(app.buttons["cardSetupEditor.answerMethod"].label.contains("Audio Submission"))

        // Media Aside is truthful and therefore invalid without a Media
        // component. Return to a valid static layout before the atomic save.
        scrollToAndTap(app.buttons["Layout, Media Aside"], in: app)
        let focusLayout = app.buttons["cardSetupEditor.layout.focus"]
        scrollToAndTap(focusLayout, in: app)
        XCTAssertTrue(focusLayout.isSelected)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.navigationBars.buttons.element(boundBy: 0).tap()
        let moreRecipes = app.buttons["itemTypeStudio.addCardSetupMenu"]
        scrollToAndTap(moreRecipes, in: app)
        XCTAssertTrue(app.buttons["Type Answer"].waitUntilExists(timeout: 3))
        app.buttons["Type Answer"].tap()
        XCTAssertTrue(app.textFields["cardSetupEditor.name"].waitUntilExists(timeout: 5))
        XCTAssertEqual(app.textFields["cardSetupEditor.name"].value as? String, "Type Answer")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        scrollToAndTap(app.buttons["item-type-studio.save"], in: app)
        XCTAssertTrue(app.navigationBars["Item Types"].waitUntilExists(timeout: 10))
        XCTAssertTrue(app.staticTexts["Mobile Studio"].waitUntilExists(timeout: 5))

        app.staticTexts["Mobile Studio"].tap()
        XCTAssertTrue(app.navigationBars["Mobile Studio"].waitUntilExists(timeout: 5))
        let savedTypeAnswer = app.staticTexts["Type Answer"]
        scrollTo(savedTypeAnswer, in: app)
    }
}

@MainActor
final class MobileStudioValidationUITests: NeoAnki2MobileUITestCase {
    func testItemTypeStudioValidationRoutesToInvalidCardSetupAndFocusesIt() throws {
        let app = launchApp()
        openItemTypeStudioCatalog(in: app)
        createNewBasicItemType(in: app)
        let typeName = app.textFields["item-type-studio.name"]
        XCTAssertTrue(typeName.waitUntilExists(timeout: 5))
        typeName.tap()
        typeName.typeText("Focus Route")

        scrollToAndTap(app.buttons["itemTypeStudio.addCardSetupMenu"], in: app)
        XCTAssertTrue(app.buttons["Reverse"].waitUntilExists(timeout: 3))
        app.buttons["Reverse"].tap()
        let setupName = app.textFields["cardSetupEditor.name"]
        clearText(in: setupName)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["item-type-studio.save"].tap()
        XCTAssertTrue(app.alerts["Finish This Item Type"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Card setup name is required."].exists)
        app.alerts["Finish This Item Type"].buttons["OK"].tap()

        let focusedSetupName = app.textFields["cardSetupEditor.name"]
        XCTAssertTrue(focusedSetupName.waitUntilExists(timeout: 5))
        XCTAssertTrue(
            app.keyboards.firstMatch.waitUntilExists(timeout: 3),
            "Validation routed to the Card setup but did not focus its invalid name"
        )
    }
}

@MainActor
final class MobileStudioCanvasAccessibilityUITests: NeoAnki2MobileUITestCase {
    @available(iOS 17.0, *)
    func testTabletCardSetupControlsHaveNoHorizontalOverflow() throws {
        let app = launchItemTypeStudioAuditApp()
        let editor = app.collectionViews["cardSetupEditor"]
        XCTAssertTrue(editor.waitUntilExists(timeout: 15))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertGreaterThanOrEqual(editor.frame.minX, app.frame.minX - 1)
        XCTAssertLessThanOrEqual(editor.frame.maxX, app.frame.maxX + 1)
        // The shipping mobile Form lazily mounts its sections. Bring the
        // focused controls into view before inspecting their traversal order.
        let name = editor.textFields["cardSetupEditor.name"]
        let method = editor.buttons["cardSetupEditor.answerMethod"]
        scrollTo(name, in: app, surface: editor)
        assertAccessibilityTraversalOrder([(name, .textField)], in: editor)
        assertNoHorizontalOverflow(in: editor, viewport: app)
        scrollTo(method, in: app, surface: editor)
        // At the largest size on a compact phone, the earlier name row may
        // unmount. Its visible traversal was checked before scrolling. Keep
        // the relative-order assertion whenever both rows remain mounted.
        assertAccessibilityTraversalOrder(
            name.exists ? [(name, .textField), (method, .button)] : [(method, .button)],
            in: editor
        )
        assertNoHorizontalOverflow(in: editor, viewport: app)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "74-largest-card-setup-controls"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "74-largest-card-setup-controls-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    @available(iOS 17.0, *)
    func testItemTypeStudioPreviewAccessibility() throws {
        try assertItemTypeStudioAuditSection(
            "preview",
            realElementType: .staticText,
            realElementLabel: "Preview",
            description: "Preview"
        )
    }
}

@MainActor
final class MobileStudioInspectorAccessibilityUITests: NeoAnki2MobileUITestCase {
    @available(iOS 17.0, *)
    func testItemTypeStudioAdditionalContentAccessibility() throws {
        try assertItemTypeStudioAuditSection(
            "additional",
            realElementType: .button,
            realElementLabel: "Edit source, Legacy Notes",
            description: "legacy Additional content"
        )
    }

    @available(iOS 17.0, *)
    func testItemTypeStudioAdvancedAccessibility() throws {
        try assertItemTypeStudioAuditSection(
            "advanced",
            realElementType: .button,
            realElementLabel: "Advanced",
            description: "Advanced"
        )
    }
}

@MainActor
final class MobileStudioAdvancedAccessibilityUITests: NeoAnki2MobileUITestCase {
    @available(iOS 17.0, *)
    func testItemTypeStudioAvailabilityAccessibility() throws {
        try assertItemTypeStudioAuditSection(
            "availability",
            realElementType: .switch,
            realElementLabel: "Availability rule",
            description: "Availability"
        )
    }

    @available(iOS 17.0, *)
    func testItemTypeStudioLearningRouteAccessibility() throws {
        try assertItemTypeStudioAuditSection(
            "learningRoute",
            realElementType: .staticText,
            realElementLabel: "Learning route",
            description: "Learning route"
        )
    }
}

@MainActor
final class MobileFirstScreenAccessibilityUITests: NeoAnki2MobileUITestCase {
    @available(iOS 17.0, *)
    func testFirstScreenAccessibilityAudit() throws {
        let app = launchApp()
        XCTAssertTrue(
            waitUntil(timeout: 5, condition: {
                app.tabBars.firstMatch.exists
                    || app.buttons["Home"].firstMatch.exists
            })
        )
        try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .sufficientElementDescription]) { issue in
            let diagnostic = XCTAttachment(string: "\(issue.auditType): \(issue.element?.debugDescription ?? "No element")")
            diagnostic.name = "Audit failure element"
            diagnostic.lifetime = .keepAlways
            self.add(diagnostic)
            return false
        }
    }

    @available(iOS 17.0, *)
    func testLargestTypeDarkHighContrastReducedMotionInLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(additionalArguments: [
            "-NeoAnkiUITestingAccessibility",
        ])
        open("Library", in: app)
        XCTAssertTrue(app.navigationBars["Library"].waitUntilExists(timeout: 5))
        let addFirstCard = app.buttons["Add First Item"]
        scrollTo(addFirstCard, in: app)
        XCTAssertTrue(addFirstCard.isHittable)
        XCTAssertGreaterThanOrEqual(addFirstCard.frame.minY, app.navigationBars["Library"].frame.maxY)
        let tabBar = app.tabBars.firstMatch
        let window = app.windows.firstMatch.frame
        let contentBottom = tabBar.exists && tabBar.isHittable && tabBar.frame.minY > window.midY
            ? tabBar.frame.minY : window.maxY
        XCTAssertLessThanOrEqual(addFirstCard.frame.maxY, contentBottom)
        try app.performAccessibilityAudit(
            for: [.contrast, .hitRegion, .sufficientElementDescription]
        ) { issue in
            let diagnostic = XCTAttachment(string: "\(issue.auditType): \(issue.element?.debugDescription ?? "No element")")
            diagnostic.name = "Audit failure element"
            diagnostic.lifetime = .keepAlways
            self.add(diagnostic)
            // SwiftUI owns the TabView/sidebar labels and reports them as contrast
            // failures in this simulated configuration. Keep all app-rendered content
            // audited.
            guard issue.auditType == .contrast,
                  let element = issue.element
            else { return false }

            let isSystemNavigationLabel = element.elementType == .staticText
                && ["Home", "Library", "Create", "Settings"].contains(element.label)
            return isSystemNavigationLabel
        }
    }
}

/// XCTest's native existence waits poll on a coarse cadence. UI journeys make
/// many already-satisfied synchronization checks, so evaluate immediately and
/// then use a short run-loop cadence while preserving the original timeout as
/// the failure budget.
private let mobilePollInterval: TimeInterval = 0.03

extension XCUIElement {
    @discardableResult
    func waitUntilExists(timeout: TimeInterval) -> Bool {
        waitUntil(timeout: timeout) { $0.exists }
    }

    @discardableResult
    func waitUntilGone(timeout: TimeInterval) -> Bool {
        waitUntil(timeout: timeout) { !$0.exists }
    }

    func waitUntil(timeout: TimeInterval, condition: (XCUIElement) -> Bool) -> Bool {
        if condition(self) { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(mobilePollInterval))
            if condition(self) { return true }
        }
        return condition(self)
    }
}

extension NeoAnki2MobileUITestCase {
    @discardableResult
    func waitUntil(timeout: TimeInterval, condition: () -> Bool) -> Bool {
        if condition() { return true }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(mobilePollInterval))
            if condition() { return true }
        }
        return condition()
    }
}

@MainActor
final class MobileAppStoreScreenshotUITests: NeoAnki2MobileUITestCase {
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "appstore-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testCaptureAppStoreScreenshots() throws {
        // This reset is safe only on the disposable Simulator created by the
        // release screenshot command. No personal library is used or copied.
        let app = launchApp()
        for (frontText, backText) in [
            ("What is spaced repetition?", "Reviewing information at increasing intervals to strengthen long-term memory."),
            ("Capital of France?", "Paris"),
            ("How do you say thank you in Spanish?", "Gracias"),
            ("What is active recall?", "Retrieving an answer from memory before checking it.")
        ] {
            open("Create", in: app)
            app.buttons["New Item"].tap()
            let front = app.textFields["add-card-field-front"]
            XCTAssertTrue(front.waitUntilExists(timeout: 5))
            front.tap()
            front.typeText(frontText)
            let back = app.textFields["add-card-field-back"]
            focusAuthoringField(back, in: app)
            back.typeText(backText)
            app.buttons["add-card-keyboard-done"].tap()
            if frontText == "What is active recall?" { capture("04-authoring") }
            app.buttons["add-card-save"].tap()
        }
        open("Library", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "What is spaced")).firstMatch.waitUntilExists(timeout: 5))
        capture("01-library")
        open("Home", in: app)
        app.buttons["Study"].tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 15))
        capture("02-study-question")
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 5))
        capture("03-study-answer")
        app.buttons["endStudySession"].tap()
        open("Settings", in: app)
        let privacy = app.descendants(matching: .any)["mobilePrivacyPolicy"]
        scrollTo(privacy, in: app)
        XCTAssertTrue(privacy.exists)
        XCTAssertTrue(app.descendants(matching: .any)["mobileSupport"].exists)
        capture("05-settings")
    }
}

/// Run alone on a newly created Simulator. Unlike fixture-based acceptance,
/// this follows the normal Release launch path, including UIKit animations.
@MainActor
final class MobileProductionReviewJourneyUITests: NeoAnki2MobileUITestCase {
    private func capture(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "production-review-" + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "production-review-" + name + "-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    func testCleanInstallCreateStudyAndPersistenceWithoutFixtures() throws {
        let app = XCUIApplication()
        app.launchArguments = []
        app.launchEnvironment = [:]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 15))
        XCTAssertTrue(app.buttons["Add First Item"].waitUntilExists(timeout: 5),
                      "This review must start with an empty, newly installed library")
        XCTAssertFalse(app.alerts.firstMatch.exists, "Normal launch must not request optional permissions")
        XCTAssertFalse(XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists,
                       "Normal launch must not request system permissions")
        capture("01-clean-home", in: app)

        open("Settings", in: app)
        XCTAssertTrue(app.buttons["Enable iCloud Sync…"].waitUntilExists(timeout: 5),
                      "A new installation must leave optional iCloud sync disabled")
        XCTAssertFalse(app.buttons["Sync Now"].isEnabled)
        XCTAssertEqual(app.switches["Remind me"].value as? String, "0")
        let privacy = app.descendants(matching: .any)["mobilePrivacyPolicy"]
        scrollTo(privacy, in: app)
        XCTAssertTrue(privacy.exists)
        XCTAssertTrue(app.descendants(matching: .any)["mobileSupport"].exists)
        capture("02-default-settings", in: app)

        open("Home", in: app)
        app.buttons["Add First Item"].tap()
        let front = app.textFields["add-card-field-front"]
        let back = app.textFields["add-card-field-back"]
        XCTAssertTrue(front.waitUntilExists(timeout: 5))
        front.tap(); front.typeText("Production review question")
        focusAuthoringField(back, in: app)
        back.typeText("Production review answer")
        app.buttons["add-card-keyboard-done"].tap()
        let save = app.buttons["add-card-save"]
        XCTAssertTrue(save.isEnabled)
        capture("03-first-item-authoring", in: app)
        save.tap()
        allowBadgePermissionIfPresented()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 10))
        let start = app.buttons["Study"]
        XCTAssertTrue(start.waitUntilExists(timeout: 10))
        start.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 15))
        XCTAssertTrue(app.staticTexts["Production review question"].exists)
        XCTAssertFalse(app.staticTexts["Production review answer"].exists,
                       "The normal study question must conceal its answer")
        capture("04-study-question", in: app)
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.staticTexts["Production review answer"].waitUntilExists(timeout: 5))
        capture("05-study-answer", in: app)
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 15))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 15))
        XCTAssertFalse(app.buttons["Add First Item"].exists,
                       "A normal relaunch must preserve the first item")
        open("Library", in: app)
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Production review question")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts["Production review answer"].exists,
                       "Concealment must remain enabled after a normal relaunch")
        item.tap()
        XCTAssertTrue(app.staticTexts["Production review answer"].waitUntilExists(timeout: 5))
        capture("06-persisted-item", in: app)
        open("Settings", in: app)
        XCTAssertTrue(app.buttons["Enable iCloud Sync…"].waitUntilExists(timeout: 5))
        XCTAssertEqual(app.switches["Remind me"].value as? String, "0")
    }
}

@MainActor
final class MobileVisualRedesignUITests: NeoAnki2MobileUITestCase {
    func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }
    func testManagementScreenInventory() throws {
        let app = launchApp()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 15))
        capture("01-home-empty", app)
        open("Library", in: app); capture("02-library-empty", app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Saved Responses")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Saved Responses"].waitUntilExists(timeout: 5))
        capture("03-responses-empty", app)
        open("Create", in: app); capture("04-create", app)
        app.buttons["New Item"].tap()
        XCTAssertTrue(app.textFields["add-card-field-front"].waitUntilExists(timeout: 5))
        capture("05-add-item", app); app.buttons["Cancel"].tap()
        app.buttons["New Deck"].tap()
        XCTAssertTrue(app.textFields["e.g. Spanish vocabulary"].waitUntilExists(timeout: 5))
        capture("06-new-deck", app)
        app.textFields["e.g. Spanish vocabulary"].tap()
        app.textFields["e.g. Spanish vocabulary"].typeText("Audit Reading")
        app.buttons["new-deck-create"].tap()
        open("Settings", in: app)
        app.buttons["Import or Export"].tap()
        XCTAssertTrue(app.navigationBars["Transfer"].waitUntilExists(timeout: 5))
        capture("07-transfer", app)
        app.buttons["Audit Reading"].tap()
        XCTAssertTrue(app.navigationBars["Export Deck"].waitUntilExists(timeout: 5))
        capture("08-export", app)
        back(app); back(app)
        open("Create", in: app)
        app.buttons["Build Deck"].tap()
        for title in ["Poem Deck", "Prose Deck"] {
            scrollToAndTap(app.buttons[title], in: app)
            XCTAssertTrue(app.navigationBars[title].waitUntilExists(timeout: 5))
            capture("10-builder-" + title, app)
            back(app)
        }
        open("Settings", in: app)
        scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        XCTAssertTrue(app.navigationBars["Vocabulary Packs"].waitUntilExists(timeout: 5))
        capture("11-vocabulary-packs", app)
        back(app); capture("12-settings", app)
        app.buttons["Enable iCloud Sync…"].tap()
        XCTAssertTrue(app.buttons["Not Now"].waitUntilExists(timeout: 5))
        capture("13-sync-consent", app); app.buttons["Not Now"].tap()
        scrollTo(app.datePickers["study-day-rollover"], in: app)
        XCTAssertTrue(app.datePickers["study-day-rollover"].isHittable)
        XCTAssertFalse(app.buttons["Study Day"].exists)
        capture("14-study-day-inline", app)
        open("Home", in: app)
        scrollToAndTap(app.staticTexts["Audit Reading"], in: app, maximumSteps: 14)
        XCTAssertTrue(app.navigationBars["Audit Reading"].waitUntilExists(timeout: 5))
        capture("15-deck-overview", app)
        scrollToAndTap(app.buttons["Progress"], in: app); capture("15b-deck-progress", app); back(app)
        scrollToAndTap(app.buttons["Deck Settings"], in: app)
        XCTAssertTrue(app.navigationBars["Deck Settings"].waitUntilExists(timeout: 5))
        capture("16-deck-settings", app)
    }
    func testStudyAndStudioScreenInventory() throws {
        let app = launchApp()
        open("Create", in: app); app.buttons["New Item"].tap()
        let front = app.textFields["add-card-field-front"]
        XCTAssertTrue(front.waitUntilExists(timeout: 5))
        front.tap(); front.typeText("What makes a mobile study app feel well designed?")
        let backField = app.textFields["add-card-field-back"]
        focusAuthoringField(backField, in: app); backField.typeText("Readable content, clear hierarchy, generous touch targets, and predictable navigation.")
        capture("17-authoring-keyboard", app)
        app.buttons["add-card-save"].tap()
        open("Library", in: app); capture("18-library-populated", app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "What makes")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Basic"].waitUntilExists(timeout: 5))
        capture("19-item-detail", app)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Item"].waitUntilExists(timeout: 5))
        capture("20-item-edit", app); app.buttons["Cancel"].tap()
        open("Home", in: app); capture("21-home-populated", app)
        app.buttons["Study"].tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 15))
        capture("22-study-question", app)
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 5))
        capture("23-study-answer", app)
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 15))
        capture("24-study-complete", app); app.buttons["Done"].tap()
        openItemTypeStudioCatalog(in: app); capture("25-item-types", app)
        app.staticTexts["Basic"].tap()
        XCTAssertTrue(app.textFields["item-type-studio.name"].waitUntilExists(timeout: 5))
        capture("26-item-type-studio", app)
        scrollToAndTap(firstCardSetupButton(in: app), in: app)
        XCTAssertTrue(app.descendants(matching: .any)["cardSetupEditor"].waitUntilExists(timeout: 5))
        capture("27-card-setup", app)
        scrollToAndTap(app.buttons["Question & Answer"], in: app)
        capture("27b-card-setup-question-answer", app); back(app)
        scrollToAndTap(app.buttons["Edit Content"], in: app)
        capture("27c-card-setup-content", app); back(app)
        scrollToAndTap(app.buttons["Layout, Focus"], in: app)
        capture("27d-card-setup-layouts", app); back(app)
        scrollToAndTap(app.buttons["Availability"], in: app)
        capture("28-card-setup-availability", app); back(app)
        scrollToAndTap(app.buttons["Learning Route"], in: app)
        capture("29-card-setup-learning-route", app); back(app)
        back(app)
        let summary = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", ".summary")).firstMatch
        summary.tap(); capture("30-field-editor", app)
    }
}

@MainActor
final class MobileStudyModesRedesignUITests: NeoAnki2MobileUITestCase {
    func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + "-tree"; tree.lifetime = .keepAlways; add(tree)
    }
    func testJapaneseAcademyStudyAlternatesLessonsAndVocabulary() throws {
        let course = "Japanese Academy - Level 1"
        let app = launchApp(
            environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign", "NEOANKI_TEST_COURSE_STUDY": "1"],
            alternateFixtureDestination: course
        )
        if !app.navigationBars[course].exists {
            scrollToAndTap(app.staticTexts[course], in: app)
        }
        scrollToAndTap(app.buttons["Study"], in: app)
        let title = app.staticTexts["studyLessonTitle"]
        let next = app.buttons["continueStudyLesson"]
        XCTAssertTrue(title.waitUntilExists(timeout: 10))
        XCTAssertEqual(title.label, "Lesson 1.1: Nouns")
        XCTAssertTrue(app.staticTexts["Lesson reading about nouns."].exists)
        XCTAssertTrue(app.staticTexts["たなかさんががっこうに来ました（例）。"].exists)
        XCTAssertFalse(app.buttons["Show Answer"].exists)
        capture("japanese-academy-lesson", app)
        XCTAssertTrue(waitUntil(timeout: 5) { next.exists && next.isEnabled })

        let reader = app.scrollViews.firstMatch
        let endOfLesson = reader.staticTexts["End of the noun lesson."]
        let nextFrame = next.frame
        XCTAssertTrue(endOfLesson.exists, "The reader should lay out the whole lesson before scrolling")
        XCTAssertGreaterThan(endOfLesson.frame.minY, reader.frame.maxY)
        let lessonHeight = endOfLesson.frame.minY - title.frame.minY
        scrollTo(endOfLesson, in: app, surface: reader, preferredDirection: .towardBottom,
                 bottomClearance: app.frame.maxY - reader.frame.maxY)
        XCTAssertTrue(reader.images["Noun lesson illustration"].exists)
        XCTAssertEqual(endOfLesson.frame.minY - title.frame.minY, lessonHeight, accuracy: 1)
        XCTAssertEqual(next.frame, nextFrame)
        XCTAssertTrue(next.isHittable)

        next.tap()

        XCTAssertTrue(app.staticTexts["学校"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["学校です。"].exists)
        XCTAssertFalse(app.staticTexts["がっこうです。"].exists)
        XCTAssertFalse(app.staticTexts["It is a school."].exists)
        XCTAssertFalse(app.staticTexts["Lesson reading about nouns."].exists)
        capture("japanese-academy-vocabulary", app)
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.staticTexts["It is a school."].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["がっこうです。"].exists)
        capture("japanese-academy-revealed-furigana", app)
        app.buttons["Easy"].tap()
        XCTAssertTrue(title.waitUntilExists(timeout: 5))
        XCTAssertEqual(title.label, "Lesson 1.2: Particles")
        XCTAssertTrue(app.staticTexts["Lesson reading about particles."].exists)
        XCTAssertTrue(waitUntil(timeout: 5) { next.exists && next.isEnabled })
        next.tap()
        XCTAssertTrue(app.staticTexts["公園"].waitUntilExists(timeout: 5))
    }

    func testExtraStudyFromRegularCompletionAndDeck() throws {
        let app = launchApp(environment: [
            "NEOANKI_TEST_SCENARIO": "mobile-redesign",
            "NEOANKI_TEST_EXTRA_STUDY": "1",
        ])
        scrollToAndTap(app.staticTexts["Extra Study"], in: app)
        let regular = app.buttons["Study"]
        XCTAssertTrue(regular.waitUntilExists(timeout: 10))
        XCTAssertFalse(app.buttons["studyExtraCards"].exists)
        regular.tap()
        let showAnswer = app.buttons["Show Answer"]
        XCTAssertTrue(showAnswer.waitUntilExists(timeout: 10))
        showAnswer.tap()
        app.buttons["Easy"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 10))

        let extra = app.buttons["studyExtraCards"]
        XCTAssertTrue(extra.waitUntilExists(timeout: 10))
        extra.tap()
        let count = app.textFields["extraStudyCardCount"]
        XCTAssertTrue(count.waitUntilExists(timeout: 5))
        XCTAssertEqual(count.value as? String, "3")
        count.tap()
        count.typeText(XCUIKeyboardKey.delete.rawValue + "0")
        let start = app.buttons["startExtraStudySession"]
        XCTAssertFalse(start.isEnabled)
        count.typeText(XCUIKeyboardKey.delete.rawValue + "1")
        XCTAssertTrue(start.isEnabled)
        start.tap()
        XCTAssertTrue(app.staticTexts["Question 2"].waitUntilExists(timeout: 10))
        showAnswer.tap()
        app.buttons["Easy"].tap()
        XCTAssertTrue(app.staticTexts["Extra Session Complete"].waitUntilExists(timeout: 10))
        app.buttons["Done"].tap()

        XCTAssertTrue(extra.waitUntilExists(timeout: 10))
        XCTAssertFalse(regular.exists)
        extra.tap()
        XCTAssertTrue(count.waitUntilExists(timeout: 5))
        XCTAssertEqual(count.value as? String, "2")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(count.waitUntilGone(timeout: 5))
        XCTAssertTrue(extra.exists)
    }

    func testPoetryRevealKeepsPromptInPlace() {
        let app = launchApp(environment: [
            "NEOANKI_TEST_SCENARIO": "mobile-redesign",
            "NEOANKI_TEST_POETRY_REVEAL": "1",
        ])
        scrollToAndTap(app.staticTexts["Poetry Reveal"], in: app)
        let study = app.buttons["Study"]
        XCTAssertTrue(waitUntil(timeout: 10) { study.exists && study.isEnabled })
        study.tap()

        let stage = app.otherElements["Focus study layout"]
        let prompt = stage.staticTexts["І все спочиває. Тільки я, мов окаянний,"]
        let answer = stage.staticTexts["І день і ніч плачу"]
        let reveal = app.buttons["Show Answer"]
        XCTAssertTrue(prompt.waitUntilExists(timeout: 10))
        XCTAssertTrue(reveal.isHittable)
        XCTAssertFalse(answer.exists)
        let before = prompt.frame
        XCTAssertFalse(before.isEmpty)
        capture("poetry-before-reveal", app)

        reveal.tap()
        XCTAssertTrue(answer.waitUntilExists(timeout: 5))
        XCTAssertTrue(answer.isHittable)
        let after = prompt.frame
        XCTAssertEqual(after.minX, before.minX, accuracy: 1)
        XCTAssertEqual(after.minY, before.minY, accuracy: 1)
        XCTAssertEqual(after.width, before.width, accuracy: 1)
        XCTAssertEqual(after.height, before.height, accuracy: 1)
        XCTAssertEqual(answer.frame.minX, after.minX, accuracy: 1)
        XCTAssertGreaterThan(answer.frame.minY, after.maxY)
        capture("poetry-after-reveal", app)
    }

    func testTypedCardRevealsWithoutVerdictAndShowsMatchingAnswerOnce() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign", "NEOANKI_TEST_ANSWER_REVIEW": "1"])
        scrollToAndTap(app.staticTexts["Answer Review"], in: app)
        app.buttons["Study"].tap()
        let input = app.textFields["Typed answer"]
        XCTAssertTrue(input.waitUntilExists(timeout: 10))

        let check = app.buttons["Check Answer"]
        let answer = app.otherElements["studyExpectedAnswer"].staticTexts["They canceled the meeting."]
        XCTAssertTrue(check.isHittable)
        XCTAssertFalse(app.buttons["Reveal & Self-Grade"].exists)
        XCTAssertFalse(answer.exists)
        check.tap()

        XCTAssertTrue(answer.waitUntilExists(timeout: 5))
        XCTAssertFalse(app.otherElements["studySubmittedAnswer"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["answerCorrect"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["answerIncorrect"].exists)
        app.buttons["Again"].tap()
        XCTAssertTrue(input.waitUntilExists(timeout: 5))
        input.tap()
        input.typeText("They canceled the meeting.")
        check.tap()
        XCTAssertTrue(app.descendants(matching: .any)["answerCorrect"].waitUntilExists(timeout: 5))
        XCTAssertTrue(answer.exists)
        XCTAssertFalse(app.otherElements["studySubmittedAnswer"].exists)
        let grade = app.buttons["Good"]
        XCTAssertTrue(grade.waitUntilExists(timeout: 5))
        grade.tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 10))
    }

    func testTypedAnswerComparisonKeepsSubmittedAnswer() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign", "NEOANKI_TEST_ANSWER_REVIEW": "1"])
        scrollToAndTap(app.staticTexts["Answer Review"], in: app)
        app.buttons["Study"].tap()
        let input = app.textFields["Typed answer"]
        XCTAssertTrue(input.waitUntilExists(timeout: 10))
        let explanation = app.staticTexts["Use the because both speakers know which meeting is meant."]
        XCTAssertFalse(app.staticTexts["They canceled the meeting."].exists)
        XCTAssertFalse(explanation.exists)
        input.tap(); input.typeText("They canceled meeting.")
        app.buttons["Check Answer"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["answerIncorrect"].waitUntilExists(timeout: 5))
        let visible = NSPredicate(format: "isHittable == true")
        let response = app.otherElements["studySubmittedAnswer"].staticTexts["They canceled meeting."]
        let answer = app.otherElements["studyExpectedAnswer"].staticTexts["They canceled the meeting."]
        let responseVisible = XCTNSPredicateExpectation(predicate: visible, object: response)
        let answerVisible = XCTNSPredicateExpectation(predicate: visible, object: answer)
        let keyboardDismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        wait(for: [responseVisible, answerVisible, keyboardDismissed], timeout: 5)
        XCTAssertFalse(explanation.exists)
        XCTAssertFalse(app.staticTexts["Repair needed."].exists)
        capture("typed-answer-comparison", app)
        scrollToAndTap(app.buttons["Explanation"], in: app)
        XCTAssertTrue(explanation.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Repair needed."].exists)
        XCTAssertTrue(app.buttons["Good"].isHittable)
    }
    func testStudyModesLayoutsAndFullContentConcealment() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign"])
        let fixtures = app.staticTexts["Study Fixtures"]
        XCTAssertTrue(fixtures.waitUntilExists(timeout: 15)); fixtures.tap()
        XCTAssertTrue(app.navigationBars["Study Fixtures"].waitUntilExists(timeout: 5))
        capture("31-nested-decks", app)
        let fixtureDeckList = app.collectionViews.firstMatch
        XCTAssertTrue(fixtureDeckList.waitUntilExists(timeout: 5))
        // A prior nested-deck visit can restore the list near its lower rows.
        // Bring the concrete List to its first row before querying lazy cells.
        for _ in 0..<8 { fixtureDeckList.swipeDown() }
        // Follow the visible deck list from top to bottom. Besides making the
        // journey match the user's navigation, this avoids relying on a lazy
        // List to materialize a far offscreen row in an arbitrary order.
        for mode in ["arrange", "audioSubmission", "choose", "cloze", "record", "reveal", "type"] {
            let deck = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", mode + ",")
            ).firstMatch
            scrollToAndTap(deck, in: app, maximumSteps: 16)
            XCTAssertTrue(app.navigationBars[mode].waitUntilExists(timeout: 5))
            app.buttons["Study"].tap()
            XCTAssertTrue(app.buttons["endStudySession"].waitUntilExists(timeout: 10))
            capture("32-study-" + mode + "-question", app)
            switch mode {
            case "type":
                app.textFields["Typed answer"].tap(); app.textFields["Typed answer"].typeText("Paris")
                capture("33-study-type-keyboard", app)
                app.buttons["Check Answer"].tap()
            case "choose": app.buttons["Paris"].tap(); app.buttons["Check Choice"].tap()
            case "arrange": app.buttons["Down"].firstMatch.tap(); app.buttons["Check Order"].tap()
            case "record":
                XCTAssertTrue(app.buttons["Record Answer"].isHittable)
                XCTAssertFalse(app.buttons["Compare Recording"].exists)
                app.buttons["Reveal & Self-Grade"].tap()
                XCTAssertFalse(app.buttons["Play My Recording"].exists)
            case "audioSubmission":
                XCTAssertTrue(app.buttons["Start Recording"].isHittable)
                XCTAssertFalse(app.buttons["Save & Complete"].isEnabled)
                let permissionMonitor = addUIInterruptionMonitor(withDescription: "Microphone permission") { alert in
                    let deny = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Don")).firstMatch
                    guard deny.exists else { return false }
                    deny.tap(); return true
                }
                app.buttons["Start Recording"].tap()
                // A system privacy controller can own this alert rather than
                // SpringBoard. A subsequent app gesture invokes XCTest's native
                // interruption handler without depending on its process owner.
                let denial = app.staticTexts["Microphone access was denied. Allow it in Settings to record this response."]
                for _ in 0..<3 where !denial.exists {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.6))
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.4)).tap()
                    _ = denial.waitUntilExists(timeout: 2)
                }
                removeUIInterruptionMonitor(permissionMonitor)
                XCTAssertTrue(app.staticTexts["Microphone access was denied. Allow it in Settings to record this response."].waitUntilExists(timeout: 5))
                capture("34-study-microphone-denied", app)
            default:
                XCTAssertFalse(app.staticTexts["Paris"].exists)
                app.buttons["Show Answer"].tap()
            }
            if mode != "audioSubmission" {
                XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 5))
                capture("34-study-" + mode + "-answer", app)
            }
            app.buttons["endStudySession"].tap()
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        scrollToAndTap(app.staticTexts["Long Content"], in: app)
        app.buttons["Study"].tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10))
        app.buttons["More"].tap(); app.buttons["Read Full Card"].tap()
        XCTAssertTrue(app.navigationBars["Full Card"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "CONCEALED ANSWER")).firstMatch.exists)
        capture("35-full-card-concealed", app)
        app.buttons["Done"].tap(); app.buttons["Show Answer"].tap()
        app.buttons["More"].tap(); app.buttons["Read Full Card"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "CONCEALED ANSWER")).firstMatch.waitUntilExists(timeout: 5))
        capture("36-full-card-revealed", app)
    }
}

@MainActor
final class MobileRedesignParityUITests: NeoAnki2MobileUITestCase {
    func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + "-tree"; tree.lifetime = .keepAlways; add(tree)
    }

    func testNavigationRetentionBothGradingModesUndoAndSkip() throws {
        let app = launchApp()
        for prompt in ["First practice question", "Second practice question"] {
            open("Create", in: app); app.buttons["New Item"].tap()
            let front = app.textFields["add-card-field-front"]
            XCTAssertTrue(front.waitUntilExists(timeout: 5)); front.tap(); front.typeText(prompt)
            let answer = app.textFields["add-card-field-back"]
            focusAuthoringField(answer, in: app); answer.typeText("Private practice answer")
            app.buttons["add-card-save"].tap()
            allowBadgePermissionIfPresented()
            XCTAssertTrue(app.navigationBars["New Item"].waitUntilGone(timeout: 5))
            XCTAssertTrue(waitUntil(timeout: 5) { app.navigationBars["Create"].isHittable })
        }
        open("Library", in: app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "First practice question")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Basic"].waitUntilExists(timeout: 5))
        open("Settings", in: app); open("Library", in: app)
        XCTAssertTrue(app.navigationBars["Basic"].waitUntilExists(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(waitUntil(timeout: 5) {
            let window = app.windows.firstMatch.frame
            let detail = app.navigationBars["Basic"]
            return window.width > window.height && detail.exists && detail.isHittable
                && window.contains(detail.frame)
        })
        capture("50-retained-item-detail-landscape", app)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 5) {
            let window = app.windows.firstMatch.frame
            let detail = app.navigationBars["Basic"]
            return window.height > window.width && detail.exists && detail.isHittable
                && window.contains(detail.frame)
        })
        defer { XCUIDevice.shared.orientation = .portrait }
        open("Home", in: app)
        let startStudy = app.buttons["Study"]
        scrollTo(startStudy, in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { startStudy.isEnabled && startStudy.isHittable })
        startStudy.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10))
        let currentPrompt = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["First practice question", "Second practice question"])).firstMatch.label
        app.buttons["Show Answer"].tap(); app.buttons["Good"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitUntilExists(timeout: 5)); app.buttons["Undo"].tap()
        XCTAssertTrue(app.staticTexts[currentPrompt].waitUntilExists(timeout: 5))
        app.buttons["More"].tap(); app.buttons["skipStudyCard"].tap()
        let nextPrompt = currentPrompt == "First practice question" ? "Second practice question" : "First practice question"
        XCTAssertTrue(app.staticTexts[nextPrompt].waitUntilExists(timeout: 5))
        capture("51-study-after-undo-skip", app)
        app.buttons["endStudySession"].tap()
        open("Settings", in: app)
        let passFail = app.switches["usesPassFailGrades"]
        scrollTo(passFail, in: app)
        passFail.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(waitUntil(timeout: 3) { passFail.value as? String == "1" })
        open("Home", in: app)
        scrollTo(startStudy, in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { startStudy.isEnabled && startStudy.isHittable })
        startStudy.tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10)); app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.buttons["Fail"].isHittable); XCTAssertTrue(app.buttons["Pass"].isHittable)
        XCTAssertFalse(app.buttons["Good"].exists)
        capture("52-study-pass-fail", app)
        app.buttons["Pass"].tap()
    }

    func testScopedBrowseSelectionAttentionAndSavedRecordingPersistence() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign"])
        XCTAssertTrue(app.staticTexts["Study Fixtures"].waitUntilExists(timeout: 20))
        app.staticTexts["Study Fixtures"].tap()
        app.buttons["Browse Items"].tap()
        app.buttons["Browse Options"].tap(); app.buttons["Repeatedly Forgotten"].tap()
        let prompt = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repeatedly forgotten prompt")).firstMatch
        XCTAssertTrue(prompt.waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts["Private answer"].exists)
        capture("37-attention-filter", app)
        app.buttons["Browse Options"].tap(); app.buttons["Select Items"].tap()
        prompt.tap()
        XCTAssertTrue(app.buttons["Mark OK"].isEnabled)
        capture("38-library-selection", app)
        app.buttons["Mark OK"].tap()
        XCTAssertTrue(app.staticTexts["Nothing Needs Attention"].waitUntilExists(timeout: 5))
        app.buttons["Browse Options"].tap(); app.buttons["Done Selecting"].tap()
        app.buttons["Browse Options"].tap(); app.buttons["Repeatedly Forgotten"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        open("Library", in: app)
        app.buttons["Browse Options"].tap(); app.buttons["Title"].tap()
        app.buttons["Browse Options"].tap(); app.buttons["Select Items"].tap()
        let reveal = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Practice reveal:")).firstMatch
        scrollToAndTap(reveal, in: app)
        app.buttons["Move"].tap(); app.buttons["Needs Attention"].tap()
        app.buttons["Delete"].tap(); app.buttons.matching(identifier: "Delete").allElementsBoundByIndex.last!.tap()
        app.buttons["Browse Options"].tap(); app.buttons["Done Selecting"].tap()
        scrollToAndTap(app.buttons["Saved Responses"], in: app, preferredDirection: .towardTop)
        XCTAssertTrue(app.staticTexts["Explain your favorite book"].waitUntilExists(timeout: 5))
        XCTAssertGreaterThanOrEqual(app.buttons["Play"].frame.height, 44)
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Stop"].waitUntilExists(timeout: 2)); app.buttons["Stop"].tap()
        capture("39-saved-recording", app)
        app.terminate(); app.launchArguments.removeAll { $0 == "-NeoAnkiUITestingReset" }; app.launch()
        open("Library", in: app); app.buttons["Saved Responses"].tap()
        XCTAssertTrue(app.staticTexts["Explain your favorite book"].waitUntilExists(timeout: 5))
        app.buttons["Delete"].tap(); app.buttons["Delete Response"].tap()
        XCTAssertTrue(app.staticTexts["No Saved Responses"].waitUntilExists(timeout: 5))
        open("Home", in: app); app.staticTexts["Study Fixtures"].tap()
        scrollToAndTap(app.staticTexts["Needs Attention"], in: app)
        app.buttons["Browse Items"].tap()
        XCTAssertTrue(app.navigationBars["Browse Items"].waitUntilExists(timeout: 5))
        XCTAssertTrue(prompt.waitUntilExists(timeout: 5))
        app.buttons["Add Item"].tap()
        XCTAssertTrue(app.buttons["Deck, Needs Attention"].waitUntilExists(timeout: 5))
        capture("40-scoped-authoring", app)
        app.buttons["Cancel"].tap()
    }

    func testBuildersPreviewImportAndValidation() throws {
        let app = launchApp()
        open("Create", in: app)
        app.buttons["New Deck"].tap()
        app.textFields["e.g. Spanish vocabulary"].tap(); app.textFields["e.g. Spanish vocabulary"].typeText("Poems")
        app.buttons["new-deck-create"].tap()
        app.buttons["Build Deck"].tap()
        scrollToAndTap(app.buttons["Poem Deck"], in: app)
        app.buttons["poemBuilderRootDeck"].tap(); app.buttons["Poems"].tap()
        app.textFields["poemBuilderAuthor"].tap(); app.textFields["poemBuilderAuthor"].typeText("A Writer")
        app.textFields["poemBuilderTitle"].tap(); app.textFields["poemBuilderTitle"].typeText("A Small Poem")
        app.buttons["Preview"].tap()
        XCTAssertTrue(app.staticTexts["Enter at least two nonblank lines."].waitUntilExists(timeout: 3))
        capture("41-builder-validation", app)
        let text = app.textViews["poemBuilderText"]
        scrollToAndTap(text, in: app); text.typeText("First line\nSecond line\nThird line")
        scrollToAndTap(app.buttons["Preview"], in: app)
        XCTAssertTrue(app.staticTexts["First line"].firstMatch.waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Opening-line card included."].exists)
        XCTAssertTrue(app.staticTexts["Recall the first line."].exists)
        XCTAssertTrue(app.staticTexts["3 lines · 1 stanza · 3 cards"].exists)
        capture("42-poem-preview", app)
        app.buttons["Import"].tap()
        // Import creates the first due cards in this fresh library. Respond to
        // badge consent before waiting for the import operation to finish.
        allowBadgePermissionIfPresented()
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 60))
        open("Home", in: app)
        XCTAssertTrue(app.staticTexts["Poems"].waitUntilExists(timeout: 5))
        app.staticTexts["Poems"].tap()
        scrollToAndTap(app.staticTexts["A Small Poem"], in: app); app.buttons["Browse Items"].tap()
        let line = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "First line")).firstMatch
        XCTAssertTrue(line.waitUntilExists(timeout: 5)); line.tap(); app.buttons["Edit"].tap()
        let source = app.textViews["poemEditorSource"]
        XCTAssertTrue(source.waitUntilExists(timeout: 5)); source.tap(); source.typeText(" revised")
        capture("48-poem-editor", app)
        scrollToAndTap(app.buttons["poemEditorPreviewButton"], in: app)
        XCTAssertTrue(app.buttons["poemEditorSave"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.buttons["poemEditorSave"].isEnabled)
        capture("49-poem-reconciliation", app)
        app.buttons["poemEditorSave"].tap()
        XCTAssertTrue(app.navigationBars["Poem Line"].waitUntilExists(timeout: 10))
    }

    func testProsePreviewImportAndEditing() throws {
        let app = launchApp()
        open("Create", in: app); app.buttons["New Deck"].tap()
        let deckName = app.textFields["e.g. Spanish vocabulary"]
        deckName.tap(); deckName.typeText("Reading"); app.buttons["new-deck-create"].tap()
        app.buttons["Build Deck"].tap()
        scrollToAndTap(app.buttons["Prose Deck"], in: app)
        app.buttons["proseBuilderRootDeck"].tap(); app.buttons["Reading"].tap()
        let title = app.textFields["proseBuilderTitle"]
        title.tap(); title.typeText("A Passage")
        let text = app.textViews["proseBuilderText"]
        scrollToAndTap(text, in: app); text.typeText("A first sentence.\n\nA second paragraph.")
        scrollToAndTap(app.buttons["proseBuilderReview"], in: app)
        XCTAssertTrue(app.navigationBars["Preview"].waitUntilExists(timeout: 5))
        capture("53-prose-preview", app)
        app.buttons["proseBuilderAdd"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 60))
        open("Home", in: app); app.staticTexts["Reading"].tap()
        app.staticTexts["A Passage"].tap(); app.buttons["Browse Items"].tap()
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Prose Unit")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5)); item.tap(); app.buttons["Edit"].tap()
        let source = app.textViews["proseEditorSource"]
        XCTAssertTrue(source.waitUntilExists(timeout: 5)); source.tap(); source.typeText(" Revised.")
        capture("54-prose-editor", app)
        app.buttons["proseEditorPreview"].tap()
        XCTAssertTrue(app.navigationBars["Review Prose Changes"].waitUntilExists(timeout: 5))
        capture("55-prose-reconciliation", app)
        XCTAssertTrue(app.buttons["proseEditorSave"].isEnabled); app.buttons["proseEditorSave"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) {
            app.navigationBars["Prose Unit"].exists || app.navigationBars["Browse Items"].exists
        })
        if app.navigationBars["Browse Items"].exists {
            XCTAssertTrue(item.waitUntilExists(timeout: 5)); item.tap()
            XCTAssertTrue(app.navigationBars["Prose Unit"].waitUntilExists(timeout: 5))
        }
        XCTAssertFalse(app.staticTexts["Loading item…"].exists)
        capture("56-prose-saved-detail", app)
    }

    func testAllFieldAuthoringMediaRemovalAndPickerCancellation() throws {
        let original = [
            Span("Large colored text", styles: [.bold, .italic, .underline], textColor: .red, textSize: .large),
            Span(" code", styles: [.code], textColor: .blue, textSize: .small, link: "https://example.com"),
            Span(" highlighted", styles: [.highlight, .strikethrough, .superscript])
        ]
        let edited = NSMutableAttributedString(attributedString: RichSpanTextEditor.attributed(original))
        edited.replaceCharacters(in: NSRange(location: 1, length: 1), with: "x")
        var expected = original
        expected[0].text = "Lxrge colored text"
        XCTAssertEqual(RichSpanTextEditor.spans(from: edited), expected,
                       "Editing must preserve formatting on both edited and untouched runs")
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Library", in: app)
        let search = app.searchFields["Search items"]
        XCTAssertTrue(search.waitUntilExists(timeout: 5))
        search.tap(); search.typeText("Authoring media fixture")
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Authoring media fixture")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 10), "Search should find the seeded authoring item")
        item.tap()
        XCTAssertTrue(app.navigationBars["All Field Types"].waitUntilExists(timeout: 5))
        capture("58-all-field-detail", app)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Item"].waitUntilExists(timeout: 5))
        scrollTo(app.textViews["Rich text"], in: app)
        XCTAssertTrue(app.textViews["Rich text"].isHittable)
        capture("59-rich-cloze-authoring", app)
        scrollToAndTap(app.buttons["Clear Blanks"], in: app)
        XCTAssertTrue(app.staticTexts["Select text, then make it a blank."].exists)
        let remove = app.buttons["Remove Media"]
        scrollTo(remove, in: app)
        XCTAssertTrue(remove.isHittable)
        let ready = app.staticTexts["Media ready"].firstMatch
        XCTAssertTrue(ready.exists)
        XCTAssertGreaterThanOrEqual(ready.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(ready.frame.maxX, app.windows.firstMatch.frame.maxX)
        capture("60-media-authoring", app)
        remove.tap()
        XCTAssertFalse(remove.exists)
        let photos = app.buttons["Photos"].firstMatch
        scrollToAndTap(photos, in: app)
        // Scope to the native picker, including its unavailable-library state.
        // Its Cancel identifier varies; the underlying editor must not match.
        let pickerBars = app.navigationBars.matching(NSPredicate(
            format: "identifier == %@ OR identifier == %@ OR identifier == %@",
            "Photos", "PUSidebarView", "PUPickerUnavailableView"))
        let pickerCancel = pickerBars.buttons["Cancel"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { pickerCancel.exists && pickerCancel.isHittable })
        pickerCancel.tap()
        XCTAssertTrue(app.navigationBars["Edit Item"].waitUntilExists(timeout: 5))
        XCTAssertFalse(app.alerts["Could Not Save Item"].exists)
        scrollTo(app.textFields["Audio description (optional)"], in: app)
        XCTAssertTrue(app.textFields["Audio description (optional)"].isHittable)
        capture("61-audio-video-authoring", app)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["All Field Types"].waitUntilExists(timeout: 10))
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Item"].waitUntilExists(timeout: 5))
        scrollTo(app.buttons["Photos"].firstMatch, in: app)
        XCTAssertFalse(app.buttons["Remove Media"].exists)
        XCTAssertFalse(app.buttons["Clear Blanks"].exists)
        app.buttons["Cancel"].tap()
    }

    func testVocabularyPackPersistenceWithoutLegacyBuilder() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-vocabulary"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        XCTAssertFalse(app.buttons["home-add-word"].exists)
        XCTAssertFalse(app.buttons["New Deck"].exists)
        open("Create", in: app)
        XCTAssertTrue(app.buttons["create-add-word"].exists)
        XCTAssertFalse(app.buttons["Vocabulary Deck"].exists)
        open("Settings", in: app)
        scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Acceptance Lexicon")).firstMatch.waitUntilExists(timeout: 10))
        capture("62-installed-vocabulary", app)
        app.terminate(); app.launchArguments.removeAll { $0 == "-NeoAnkiUITestingReset" }; app.launch()
        open("Settings", in: app); scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Acceptance Lexicon")).firstMatch.waitUntilExists(timeout: 10))
    }

    func testCloudVocabularyCatalogDownloadsAndRemovesOnlyLocalCopy() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-vocabulary-cloud"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Settings", in: app)
        scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        let download = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "downloadVocabularyPack-acceptance.cloud-")).firstMatch
        XCTAssertTrue(download.waitUntilExists(timeout: 15))
        XCTAssertFalse(app.staticTexts["Available offline"].exists)
        capture("65-cloud-vocabulary-catalog", app)
        download.tap()
        XCTAssertTrue(app.staticTexts["Available offline"].waitUntilExists(timeout: 15))
        XCTAssertFalse(download.exists)
        capture("66-cloud-vocabulary-downloaded", app)
        let remove = app.buttons["removeVocabularyDownload-acceptance.cloud"]
        XCTAssertTrue(remove.waitUntilExists(timeout: 5))
        remove.tap()
        app.buttons["Remove from Device"].tap()
        XCTAssertTrue(download.waitUntilExists(timeout: 10), "Local removal must leave the cloud pack available")
        download.tap()
        XCTAssertTrue(app.staticTexts["Available offline"].waitUntilExists(timeout: 15))
        back(app)
        app.switches["Sync this device"].switches.firstMatch.tap()
        XCTAssertTrue(app.buttons["Enable iCloud Sync…"].waitUntilExists(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "-NeoAnkiUITestingReset" }
        app.launch()
        open("Settings", in: app)
        scrollToAndTap(app.buttons["Vocabulary Packs"], in: app)
        XCTAssertTrue(app.staticTexts["Available offline"].waitUntilExists(timeout: 10))
    }

    func testSimpleNewItemOmitsDictionaryLookupAndSavesToChosenDeck() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Create", in: app)
        app.buttons["New Item"].tap()
        app.buttons["add-card-type"].tap(); app.buttons["Basic"].tap()
        app.buttons["add-card-deck"].tap(); app.buttons["Words"].tap()
        XCTAssertFalse(app.buttons["Dictionary"].exists)
        let front = app.textFields["add-card-field-front"]
        scrollToAndTap(front, in: app); front.typeText("swift")
        app.buttons["add-card-keyboard-done"].tap()
        let back = app.textFields["add-card-field-back"]
        scrollToAndTap(back, in: app); back.typeText("Moving quickly and smoothly.")
        app.buttons["add-card-keyboard-done"].tap()
        app.buttons["add-card-save"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 10))
        open("Home", in: app)
        let deck = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Words,")).firstMatch
        scrollToAndTap(deck, in: app)
        let browse = app.buttons["Browse Items"]
        XCTAssertTrue(browse.waitUntilExists(timeout: 5))
        browse.tap()
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "swift")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        scrollToAndTap(app.buttons["Study"], in: app)
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10))
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Moving quickly and smoothly.")).firstMatch.waitUntilExists(timeout: 5))
        app.buttons["endStudySession"].tap()
    }

    func testSimpleNewItemOmitsDictionaryLookupForCustomType() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 30))
        open("Create", in: app)
        app.buttons["New Item"].tap()
        app.buttons["add-card-type"].tap()
        scrollToAndTap(app.buttons["Наголос"], in: app)
        app.buttons["add-card-deck"].tap()
        scrollToAndTap(app.buttons["Наголоси"], in: app)
        XCTAssertFalse(app.buttons["Dictionary"].exists)
        let word = app.textFields["add-card-field-слово без наголосу"]
        let stress = app.textFields["add-card-field-форма з наголосом"]
        let phrase = app.textFields["add-card-field-фраза"]
        scrollToAndTap(word, in: app); word.typeText("начинка")
        app.buttons["add-card-keyboard-done"].tap()
        scrollToAndTap(stress, in: app); stress.typeText("НАЧИНКА")
        app.buttons["add-card-keyboard-done"].tap()
        scrollToAndTap(phrase, in: app); phrase.typeText("Начинка для пирога.")
        app.buttons["add-card-keyboard-done"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { app.buttons["add-card-save"].isEnabled })
        app.buttons["add-card-save"].tap()
        XCTAssertTrue(waitUntil(timeout: 10) { !app.navigationBars["New Item"].exists })
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 10))
        open("Home", in: app)
        scrollToAndTap(app.staticTexts["Наголоси"], in: app)
        app.buttons["Browse Items"].tap()
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "начинка")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5)); item.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "НАЧИНКА")).firstMatch.waitUntilExists(timeout: 5))
    }

    func testQuickWordCaptureRemembersPairAndSavesStressWithoutDefinition() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 30))
        open("Create", in: app)
        app.buttons["create-add-word"].tap()
        scrollToAndTap(app.buttons["vocabulary-use-custom-item-type"], in: app)
        let query = app.textFields["word-capture-query"]
        XCTAssertTrue(query.waitUntilExists(timeout: 10))
        app.buttons["word-capture-deck"].tap()
        app.buttons["Наголоси"].tap()
        query.tap(); query.typeText("начинка")
        XCTAssertTrue(waitUntil(timeout: 10) { app.buttons["word-capture-setup"].isEnabled })
        app.buttons["word-capture-setup"].tap()
        app.buttons["word-capture-setup-type"].tap()
        app.buttons["Наголос"].tap()
        let source = app.buttons["word-capture-source-Форма з наголосом"]
        scrollToAndTap(source, in: app)
        app.buttons["Pronunciation text"].tap()
        scrollToAndTap(app.buttons["word-capture-save-setup"], in: app)
        let pronunciation = app.textFields["word-capture-field-Форма з наголосом"]
        XCTAssertTrue(waitUntil(timeout: 10) { (pronunciation.value as? String) == "НА\u{301}ЧИНКА" })
        let add = app.buttons["word-capture-add"]
        XCTAssertFalse(add.isEnabled, "The existing phrase field remains required")
        let phrase = app.textFields["word-capture-field-Фраза"]
        scrollToAndTap(phrase, in: app)
        phrase.typeText("Начинка для пирога.")
        XCTAssertTrue(add.isHittable && add.isEnabled, "Add stays available above the keyboard")
        capture("69-quick-word-ready", app)
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["word-capture-success"].waitUntilExists(timeout: 10))
        XCTAssertTrue(query.exists)
        XCTAssertTrue((query.value as? String) == "Type or paste a word" || (query.value as? String) == "")
        capture("70-quick-word-added", app)
        XCTAssertTrue(waitUntil(timeout: 5) { app.keyboards.firstMatch.exists && query.isEnabled })
        app.typeText("начинка")
        XCTAssertTrue(waitUntil(timeout: 10) { (pronunciation.value as? String) == "НА\u{301}ЧИНКА" })
        app.buttons["word-capture-done"].tap()
        app.buttons["Discard Changes"].tap()
        app.buttons["vocabulary-set-cancel"].tap()
        XCTAssertTrue(app.buttons["create-add-word"].waitUntilExists(timeout: 5))
        app.buttons["create-add-word"].tap()
        scrollToAndTap(app.buttons["vocabulary-use-custom-item-type"], in: app)
        XCTAssertTrue(query.waitUntilExists(timeout: 5))
        let destination = app.buttons["word-capture-deck"]
        XCTAssertTrue((destination.label + " " + (destination.value as? String ?? "")).contains("Наголоси"))
        XCTAssertTrue((app.buttons["word-capture-setup"].value as? String) == "Наголос")
        query.tap(); query.typeText("начинка")
        XCTAssertTrue(waitUntil(timeout: 10) { (pronunciation.value as? String) == "НА\u{301}ЧИНКА" })
        app.buttons["word-capture-done"].tap()
        app.buttons["Discard Changes"].tap()
    }

    func testQuickWordCaptureGenericMeaningAndManualFallback() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 30))
        open("Create", in: app)
        app.buttons["create-add-word"].tap()
        scrollToAndTap(app.buttons["vocabulary-use-custom-item-type"], in: app)
        app.buttons["word-capture-deck"].tap(); app.buttons["Words"].tap()
        let query = app.textFields["word-capture-query"]
        query.tap(); query.typeText("swift")
        app.buttons["word-capture-setup"].tap()
        app.buttons["word-capture-setup-type"].tap(); app.buttons["Basic"].tap()
        app.buttons["word-capture-save-setup"].tap()
        let answer = app.textFields["word-capture-field-Back"]
        XCTAssertTrue(waitUntil(timeout: 10) { (answer.value as? String) == "Moving quickly and smoothly." })
        app.buttons["word-capture-add"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["word-capture-success"].waitUntilExists(timeout: 10))
        query.tap(); query.typeText("notaword")
        scrollToAndTap(app.buttons["word-capture-manual"], in: app)
        scrollToAndTap(answer, in: app)
        XCTAssertTrue(app.keyboards.firstMatch.waitUntilExists(timeout: 5), "Manual answer must accept keyboard input")
        answer.typeText("My own definition")
        XCTAssertTrue(waitUntil(timeout: 5) { (answer.value as? String) == "My own definition" })
        XCTAssertTrue(app.buttons["word-capture-add"].isEnabled)
        app.buttons["word-capture-add"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["word-capture-success"].waitUntilExists(timeout: 10))
        app.buttons["word-capture-done"].tap()
        app.buttons["vocabulary-set-cancel"].tap()
        open("Home", in: app)
        scrollToAndTap(app.staticTexts["Words"], in: app)
        app.buttons["deck-add-word"].tap()
        let expression = app.textFields["vocabulary-set-word"]
        XCTAssertTrue(expression.waitUntilExists(timeout: 5))
        expression.tap(); expression.typeText("swift")
        app.buttons["Hide Keyboard"].tap()
        scrollToAndTap(app.buttons["vocabulary-use-custom-item-type"], in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { (app.buttons["word-capture-setup"].value as? String) == "Basic" })
        XCTAssertEqual(query.value as? String, "swift")
        app.buttons["word-capture-done"].tap()
        XCTAssertTrue(expression.waitUntilExists(timeout: 5))
        XCTAssertEqual(expression.value as? String, "swift")
    }

    func testQuickWordCaptureLargestTypeKeepsContentAndAddReachable() throws {
        let app = launchApp(additionalArguments: ["-NeoAnkiUITestingAccessibility"],
                            environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 30))
        open("Create", in: app)
        scrollToAndTap(app.buttons["create-add-word"], in: app)
        scrollToAndTap(app.buttons["vocabulary-use-custom-item-type"], in: app)
        let hideKeyboard = app.buttons["Hide Keyboard"]
        if hideKeyboard.waitUntilExists(timeout: 5) { hideKeyboard.tap() }
        scrollToAndTap(app.buttons["word-capture-deck"], in: app)
        app.buttons["Words"].tap()
        let query = app.textFields["word-capture-query"]
        scrollToAndTap(query, in: app); query.typeText("swift")
        app.buttons["word-capture-setup"].tap()
        scrollToAndTap(app.buttons["word-capture-setup-type"], in: app)
        app.buttons["Basic"].tap()
        app.buttons["word-capture-save-setup"].tap()
        let answer = app.textFields["word-capture-field-Back"]
        scrollTo(answer, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { (answer.value as? String) == "Moving quickly and smoothly." })
        let add = app.buttons["word-capture-add"]
        XCTAssertTrue(add.isHittable && add.isEnabled)
        XCTAssertGreaterThan(answer.frame.height, 40, "Capture must inherit the accessibility text size")
        XCTAssertGreaterThanOrEqual(answer.frame.minY, app.navigationBars["Custom Item Type"].frame.maxY)
        XCTAssertLessThanOrEqual(answer.frame.maxY, add.frame.minY - 8)
        capture("71-quick-word-largest-type", app)
        try auditVisibleContent(in: app)
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["word-capture-success"].waitUntilExists(timeout: 10))
        allowBadgePermissionIfPresented()
        XCTAssertTrue(waitUntil(timeout: 5) { query.isEnabled })
        XCTAssertTrue(hideKeyboard.waitUntilExists(timeout: 5), "Saving should refocus the word input")
        hideKeyboard.tap()
        scrollTo(app.buttons["word-capture-deck"], in: app, preferredDirection: .towardTop)
        for control in [app.buttons["word-capture-deck"], app.buttons["word-capture-dictionary"], query] {
            XCTAssertGreaterThanOrEqual(control.frame.minY, app.navigationBars["Custom Item Type"].frame.maxY)
            XCTAssertLessThanOrEqual(control.frame.maxY, add.frame.minY - 8)
        }
        capture("72-quick-word-largest-type-header", app)
        try auditVisibleContent(in: app)
        app.buttons["word-capture-done"].tap()
    }

    func testOversizedImageCanBePastedSavedAndReplaced() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup",
                                         "NEOANKI_TEST_IMAGE_CLIPBOARD": "large"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Create", in: app)
        app.buttons["New Item"].tap()
        app.buttons["add-card-type"].tap(); app.buttons["Photo Names"].tap()
        let paste = app.buttons["image-paste-photo"]
        scrollToAndTap(paste, in: app)
        XCTAssertTrue(app.staticTexts["Media ready"].waitUntilExists(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["add-card-preview-photo"].exists)
        let name = app.textFields["add-card-field-name"]
        scrollToAndTap(name, in: app); name.typeText("Pasted photo")
        app.buttons["add-card-keyboard-done"].tap()
        XCTAssertTrue(app.buttons["add-card-save"].isEnabled, "An image must save without a visual description")
        app.buttons["add-card-save"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 10))
        open("Library", in: app)
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Photo Names")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 10)); item.tap()
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit Item"].waitUntilExists(timeout: 10))
        scrollToAndTap(app.buttons["image-paste-photo"], in: app)
        XCTAssertTrue(app.staticTexts["Media ready"].waitUntilExists(timeout: 20))
        XCTAssertTrue(waitUntil(timeout: 20) { app.buttons["Save"].isEnabled })
        XCTAssertEqual(app.textFields["edit-card-description-photo"].placeholderValue, "Visual description (optional)")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Edit"].waitUntilExists(timeout: 10))
    }

    func testPhotoCanBeSelectedBeforeNameAndDescription() throws {
        // Initialize the disposable Simulator's system library before opening its extension.
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        for label in ["Continue", "Get Started"] {
            let button = photos.buttons[label]
            if button.exists && button.isHittable { button.tap() }
        }
        photos.terminate()
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-item-lookup"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Create", in: app)
        app.buttons["New Item"].tap()
        app.buttons["add-card-type"].tap(); app.buttons["Photo Names"].tap()
        app.buttons["add-card-deck"].tap(); app.buttons["Words"].tap()
        scrollToAndTap(app.buttons["Photos"], in: app)
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitUntilExists(timeout: 30), "The disposable Simulator must have a photo added with simctl addmedia")
        // Photos exposes a thumbnail frame but no XCTest hit point on this runtime.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Media ready"].waitUntilExists(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["add-card-preview-photo"].exists)
        let name = app.textFields["add-card-field-name"]
        scrollToAndTap(name, in: app); name.typeText("Oak")
        app.buttons["add-card-keyboard-done"].tap()
        XCTAssertTrue(app.buttons["add-card-save"].isEnabled, "Visual descriptions are optional")
        let description = app.textFields["add-card-description-photo"]
        scrollToAndTap(description, in: app); description.typeText("A tree with lobed leaves")
        XCTAssertTrue(app.buttons["add-card-save"].isEnabled)
        description.typeText(" updated")
        app.buttons["add-card-keyboard-done"].tap()
        app.buttons["add-card-save"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitUntilExists(timeout: 10))
        open("Library", in: app)
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "A tree with lobed leaves updated")).firstMatch
        XCTAssertTrue(item.waitUntilExists(timeout: 5)); item.tap()
        app.buttons["Edit"].tap()
        XCTAssertEqual(app.textFields["edit-card-description-photo"].value as? String, "A tree with lobed leaves updated")
        app.buttons["Cancel"].tap()
        open("Home", in: app)
        app.buttons["Study"].tap()
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10))
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.staticTexts["Oak"].waitUntilExists(timeout: 5))
        app.buttons["endStudySession"].tap()
    }

    func testTransferPreviewImportAndConcealment() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-transfer"])
        open("Settings", in: app); app.buttons["Import or Export"].tap()
        XCTAssertTrue(app.navigationBars["Review Import"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Imported question"].exists)
        capture("46-transfer-preview", app)
        app.buttons["Import"].tap()
        XCTAssertTrue(app.staticTexts["Imported 1 item"].waitUntilExists(timeout: 10))
        capture("47-transfer-success", app)
        open("Library", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Imported question")).firstMatch.waitUntilExists(timeout: 5))
        XCTAssertFalse(app.staticTexts["Imported answer"].exists)
    }

    func testSyncConflictRecoveryAndImportFailure() throws {
        var app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-sync-recovery"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        open("Settings", in: app)
        let issues = app.buttons["Sync Issues (2)"]
        XCTAssertTrue(issues.waitUntilExists(timeout: 10)); issues.tap()
        XCTAssertTrue(app.navigationBars["Sync Issues"].waitUntilExists(timeout: 5))
        capture("66-sync-conflicts", app)
        let restore = app.buttons.matching(identifier: "sync-issue-restore")
        scrollToAndTap(restore.element(boundBy: 1), in: app)
        XCTAssertTrue(app.alerts["Could Not Restore Copy"].waitUntilExists(timeout: 5))
        capture("67-sync-restore-error", app); app.buttons["OK"].tap()
        scrollToAndTap(restore.firstMatch, in: app, preferredDirection: .towardTop)
        XCTAssertTrue(waitUntil(timeout: 5) { restore.count == 1 })
        open("Home", in: app)
        XCTAssertTrue(app.staticTexts["Preserved reading deck (Recovered)"].waitUntilExists(timeout: 5))
        XCTAssertTrue(app.staticTexts["Synced reading deck"].exists)
        capture("68-sync-restored-deck", app)
        open("Settings", in: app)
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No Sync Issues"].waitUntilExists(timeout: 5))
        capture("69-sync-resolved", app)
        app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-transfer-error"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 15))
        open("Settings", in: app); app.buttons["Import or Export"].tap()
        XCTAssertTrue(app.alerts["Import Failed"].waitUntilExists(timeout: 5))
        capture("70-transfer-error", app); app.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Choose File"].isHittable)
    }

    func testLibraryRecoveryPresentationAndRetry() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-load-error"])
        XCTAssertTrue(app.staticTexts["Could Not Open NeoAnki2"].waitUntilExists(timeout: 15))
        XCTAssertTrue(app.buttons["Try Again"].isHittable)
        capture("71-library-recovery", app)
        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 15))
        capture("72-library-retry-success", app)
    }

    func testLargeTextGradesReflowWithoutBreakingLabels() throws {
        let app = launchApp(additionalArguments: ["-NeoAnkiUITestingLargeText"], environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign"])
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        scrollToAndTap(app.staticTexts["Study Fixtures"], in: app)
        scrollToAndTap(app.staticTexts["reveal"], in: app)
        scrollToAndTap(app.buttons["Study"], in: app)
        XCTAssertTrue(app.buttons["Show Answer"].waitUntilExists(timeout: 10)); app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 5))
        for title in ["Again", "Hard", "Good", "Easy"] {
            XCTAssertTrue(app.buttons[title].isHittable)
            XCTAssertEqual(app.buttons[title].frame.height, app.buttons["Hard"].frame.height, accuracy: 1,
                           "Grade labels must fit without wrapping midword")
        }
        capture("73-large-text-grades", app)
    }

    func testLargestTypeStudyAccessibilityRotationAndKeyboard() throws {
        let app = launchApp(additionalArguments: ["-NeoAnkiUITestingAccessibility"], environment: ["NEOANKI_TEST_SCENARIO": "mobile-redesign"])
        // Springboard onboarding banners can cover a compact navigation title
        // during pixel sampling without interrupting the app. Keep geometry and
        // semantics here; phone contrast remains covered by dedicated first-screen
        // and authoring audits. The tablet retains this journey's contrast audit.
        let studyAuditTypes: XCUIAccessibilityAuditType = UIDevice.current.userInterfaceIdiom == .pad
            ? [.contrast, .hitRegion, .sufficientElementDescription]
            : [.hitRegion, .sufficientElementDescription]
        XCTAssertTrue(app.descendants(matching: .any)["mobileHome"].waitUntilExists(timeout: 20))
        func currentDeckList() throws -> XCUIElement {
            XCTAssertTrue(app.buttons["Study"].waitUntilExists(timeout: 5))
            // Query by container position after navigation settles. Do not bind
            // to a lazy child that scrolling can unmount, or to iPad's sidebar.
            return try XCTUnwrap(app.collectionViews.allElementsBoundByIndex.filter {
                $0.exists && $0.label != "Sidebar" && !$0.frame.isEmpty
                    && $0.frame.intersects(app.frame)
            }.max { $0.frame.maxX < $1.frame.maxX })
        }
        scrollToAndTap(app.staticTexts["Study Fixtures"], in: app, surface: try currentDeckList(), maximumSteps: 14)
        // Wait for the destination before resolving its lazy List. A snapshot
        // of Home's outgoing collection can disappear during the push.
        XCTAssertTrue(app.navigationBars["Study Fixtures"].waitUntilExists(timeout: 5))
        let fixtureDeckList = try currentDeckList()
        let typedDeck = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "type,")).firstMatch
        scrollToAndTap(typedDeck, in: app, surface: fixtureDeckList, maximumSteps: 16)
        XCTAssertTrue(app.navigationBars["type"].waitUntilExists(timeout: 5))
        scrollToAndTap(app.buttons["Study"], in: app, surface: try currentDeckList())
        XCTAssertTrue(app.buttons["endStudySession"].waitUntilExists(timeout: 10))
        let input = app.textFields["Typed answer"]
        scrollToAndTap(input, in: app); input.typeText("Paris")
        let check = app.buttons["Check Answer"]
        XCTAssertTrue(check.isHittable)
        XCTAssertGreaterThanOrEqual(check.frame.height, 44)
        capture("43-largest-study-keyboard", app)
        check.tap()
        for title in ["Again", "Hard", "Good", "Easy"] {
            let grade = app.buttons[title]
            XCTAssertTrue(grade.waitUntilExists(timeout: 5)); XCTAssertTrue(grade.isHittable)
            XCTAssertGreaterThanOrEqual(grade.frame.height, 44)
            XCTAssertGreaterThanOrEqual(grade.frame.width, 44)
        }
        XCTAssertGreaterThan(app.buttons["Good"].frame.minY, app.buttons["Again"].frame.minY,
                             "Accessibility text must reflow grades into multiple rows")
        let question = app.staticTexts["Practice type: what do you remember?"]
        scrollTo(question, in: app, preferredDirection: .towardTop)
        for title in ["Again", "Hard", "Good", "Easy"] {
            XCTAssertEqual(app.buttons[title].frame.height, app.buttons["Hard"].frame.height, accuracy: 1,
                           "Grade labels must remain whole at the largest text size")
        }
        try auditVisibleContent(in: app, for: studyAuditTypes)
        scrollTo(app.descendants(matching: .any)["answerCorrect"], in: app)
        XCTAssertTrue(app.staticTexts.matching(identifier: "Paris").firstMatch.isHittable)
        try auditVisibleContent(in: app, for: studyAuditTypes)
        capture("44-largest-study-grading", app)
        XCUIDevice.shared.orientation = .landscapeRight
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(waitUntil(timeout: 5) {
            app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
        })
        // UIKit updates accessibility geometry before the rotation animation
        // finishes drawing. Retain a settled render instead of a transition.
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        XCTAssertTrue(app.buttons["Good"].isHittable)
        for title in ["Again", "Hard", "Good", "Easy"] {
            XCTAssertTrue(app.windows.firstMatch.frame.contains(app.buttons[title].frame),
                          "\(title) must remain fully visible after rotation")
        }
        capture("45-largest-study-landscape", app)
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitUntilExists(timeout: 10))
        let done = app.buttons["Done"]
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(done.frame))
        done.tap()
    }
}


@MainActor
final class MobileImageOcclusionUITests: NeoAnki2MobileUITestCase {
    private func tapOcclusionControl(_ element: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let list = app.scrollViews["occlusion-region-list"]
        for _ in 0..<12 {
            if element.isHittable, list.frame.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) {
                element.tap()
                return
            }
            if element.exists, element.frame.maxY < list.frame.minY { list.swipeDown() }
            else { list.swipeUp() }
        }
        XCTFail("Occlusion control is not reachable: \(element)", file: file, line: line)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    func testCreateEditCancelGroupAndStudyOcclusion() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "image-occlusion"])
        let edit = app.buttons["occlusion-fixture-edit"]
        XCTAssertTrue(edit.waitUntilExists(timeout: 15))
        edit.tap()
        let add = app.buttons["occlusion-add-region"]
        XCTAssertTrue(add.waitUntilExists(timeout: 10))
        tapOcclusionControl(add, in: app)
        tapOcclusionControl(add, in: app)
        capture("occlusion-editor-two-regions", app)
        XCTAssertTrue(app.buttons["occlusion-done"].isEnabled, "Occlusion images do not need descriptions")
        app.buttons["occlusion-done"].tap()
        XCTAssertTrue(app.staticTexts["2 saved cards"].waitUntilExists(timeout: 10))
        edit.tap()
        tapOcclusionControl(add, in: app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["2 saved cards"].waitUntilExists(timeout: 10))
        edit.tap()
        let first = app.switches["occlusion-region-1"]
        let second = app.switches["occlusion-region-2"]
        tapOcclusionControl(first, in: app)
        tapOcclusionControl(second, in: app)
        tapOcclusionControl(app.buttons["Group Into"], in: app)
        app.buttons["Group 1"].tap()
        app.buttons["occlusion-done"].tap()
        XCTAssertTrue(app.staticTexts["1 saved cards"].waitUntilExists(timeout: 10))
        app.buttons["occlusion-fixture-study"].tap()
        let reveal = app.buttons["Show Answer"]
        XCTAssertTrue(reveal.waitUntilExists(timeout: 10))
        XCTAssertFalse(app.staticTexts["occlusion-revealed-answer"].exists)
        XCTAssertFalse(app.debugDescription.contains("Region answer"))
        capture("occlusion-study-question", app)
        reveal.tap()
        XCTAssertTrue(app.staticTexts["occlusion-revealed-answer"].waitUntilExists(timeout: 5))
        capture("occlusion-study-answer", app)
        XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 10))
        app.buttons["Good"].tap()
    }

    func testCanceledCreationDoesNotGenerateCards() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "image-occlusion"])
        XCTAssertTrue(app.buttons["occlusion-fixture-edit"].waitUntilExists(timeout: 15))
        app.buttons["occlusion-fixture-edit"].tap()
        let add = app.buttons["occlusion-add-region"]
        XCTAssertTrue(add.waitUntilExists(timeout: 10))
        tapOcclusionControl(add, in: app)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["0 saved cards"].waitUntilExists(timeout: 10))
        XCTAssertFalse(app.buttons["occlusion-fixture-study"].exists)
    }
}

@MainActor
final class MobileStatisticsUITests: NeoAnki2MobileUITestCase {
    func testStatisticsNavigationAndHomeConsolidation() throws {
        let app=launchApp()
        XCTAssertFalse(app.buttons["viewLearningTime"].exists)
        XCTAssertFalse(app.staticTexts["Card progress"].exists)
        open("Statistics",in:app)
        XCTAssertTrue(app.navigationBars["Statistics"].waitUntilExists(timeout:5))
        XCTAssertTrue(app.scrollViews["statisticsScreen"].exists)
        XCTAssertTrue(app.descendants(matching:.any)["statisticsTotals"].waitUntilExists(timeout:10))
        XCTAssertTrue(app.buttons["Export CSV"].exists)
        open("Home",in:app)
        XCTAssertFalse(app.buttons["viewLearningTime"].exists)
    }
    func testCalendarPresentationAndStableSelection() throws {
        let app = launchApp()
        open("Statistics", in: app)
        let screen = app.scrollViews["statisticsScreen"]
        XCTAssertTrue(app.descendants(matching: .any)["statisticsTotals"].waitUntilExists(timeout: 15))
        let metric = app.segmentedControls["statisticsCalendarMetric"]
        let calendar = app.descendants(matching: .any)["statisticsStudyCalendar"]
        for label in ["Reviews", "Active minutes"] {
            scrollTo(metric, in: app, surface: screen)
            metric.buttons[label].tap()
            scrollTo(calendar, in: app, surface: screen)
            XCTAssertLessThanOrEqual(calendar.frame.maxX, app.frame.maxX)
            XCTAssertGreaterThan(calendar.frame.height, 100)
            let attachment = XCTAttachment(screenshot: calendar.screenshot())
            attachment.name = "study-calendar-" + label
            attachment.lifetime = .keepAlways
            add(attachment)
            let plot = app.descendants(matching: .any)["statisticsCalendarPlot"]
            var dates = Calendar(identifier: .gregorian)
            dates.locale = Locale(identifier: "en_US")
            let january = dates.date(from: DateComponents(year: dates.component(.year, from: .now), month: 1, day: 1))!
            let sunday = dates.nextDate(after: january.addingTimeInterval(-1), matching: DateComponents(weekday: 1), matchingPolicy: .nextTime)!
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.dateStyle = .full
            for date in [sunday, dates.date(byAdding: .day, value: 6, to: sunday)!] {
                let cell = calendar.descendants(matching: .any).matching(NSPredicate(format: "label == %@", formatter.string(from: date))).firstMatch
                XCTAssertTrue(cell.exists)
                XCTAssertGreaterThanOrEqual(cell.frame.minY, plot.frame.minY - 1)
                XCTAssertLessThanOrEqual(cell.frame.maxY, plot.frame.maxY + 1,
                                         "The first and last weekday rows must not be clipped")
            }
            let before = calendar.frame
            plot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(calendar.buttons["statisticsSelectedValue"].waitUntilExists(timeout: 3),
                          "A real day selection must precede the layout assertion")
            XCTAssertEqual(calendar.frame.height, before.height, accuracy: 1,
                           "Selecting a day must not move following charts")
        }
        XCTAssertFalse(app.staticTexts["About these statistics"].exists)
    }
    func testStatisticsAtAccessibilityTextSize() throws {
        let app=launchApp(additionalArguments:["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"])
        open("Statistics",in:app)
        let screen=app.scrollViews["statisticsScreen"]
        XCTAssertTrue(screen.waitUntilExists(timeout:5))
        XCTAssertLessThanOrEqual(screen.frame.maxX,app.frame.maxX+1)
        XCTAssertTrue(app.descendants(matching:.any)["statisticsScope"].exists)
    }
}

@MainActor
final class MobileFitStudyAreaUITests: NeoAnki2MobileUITestCase {
    private func capture(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "fit-study-area-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "fit-study-area-\(name)-tree"
        tree.lifetime = .keepAlways
        add(tree)
    }

    func testPromptFitsPortraitAndLandscapeAndKeepsAnswerReadable() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "fit-study-area"])
        allowBadgePermissionIfPresented(timeout: 10)
        let prompt = app.staticTexts["日"]
        let reveal = app.buttons["Show Answer"]
        XCTAssertTrue(prompt.waitUntilExists(timeout: 10))
        XCTAssertTrue(reveal.waitUntilExists(timeout: 10))
        XCTAssertTrue(reveal.isHittable, "Show Answer must stay in the fixed study footer")
        XCTAssertGreaterThan(prompt.frame.height, 60, "The portrait prompt should scale beyond body text")
        capture("portrait-question", in: app)

        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(waitUntil(timeout: 10) {
            let size = XCUIScreen.main.screenshot().image.size
            return size.width > size.height
        }, "The Simulator should report the rotated landscape size")
        XCTAssertTrue(prompt.waitUntilExists(timeout: 5))
        XCTAssertGreaterThan(prompt.frame.height, 60, "The landscape prompt should remain prominent")
        XCTAssertTrue(reveal.isHittable, "Show Answer must remain visible after rotation")
        capture("landscape-question", in: app)

        reveal.tap()
        for answer in ["day; sun", "The sun crossing the horizon.", "Read as nichi or jitsu."] {
            XCTAssertTrue(app.staticTexts[answer].waitUntilExists(timeout: 5), "Missing revealed answer text: \(answer)")
        }
        XCTAssertFalse(reveal.exists)
        capture("landscape-answer", in: app)
    }
}

@MainActor
final class MobileGrammarExerciseUITests: NeoAnki2MobileUITestCase {
    func testResponseControlsIdentifyAndCheckAllThreeModes() throws {
        for (mode, title) in [("target", "Type the target"), ("replacement", "Type the target"),
                              ("rewrite", "Type a rewrite"), ("choose", "Choose")] {
            let app = launchApp(environment: [
                "NEOANKI_TEST_SCENARIO": "grammar-exercise", "NEOANKI_TEST_GRAMMAR_MODE": mode,
            ])
            let heading = app.staticTexts["studyExerciseMode"]
            XCTAssertTrue(heading.waitUntilExists(timeout: 15), app.debugDescription)
            XCTAssertEqual(heading.label, title)
            XCTAssertFalse(app.buttons["Good"].exists)
            XCTAssertFalse(app.staticTexts["Answer concealed"].exists)
            let before = XCTAttachment(screenshot: app.screenshot())
            before.name = mode + "-prompt"
            before.lifetime = .keepAlways
            add(before)
            switch mode {
            case "target":
                let prompt = app.staticTexts["studyExerciseStimulus"]
                let field = app.textFields["studyTarget0"]
                XCTAssertTrue(field.exists)
                XCTAssertLessThan(field.frame.minY - prompt.frame.maxY, 115)
                XCTAssertTrue(app.descendants(matching: .any)["No word"].exists)
                field.tap()
                field.typeText("the")
                app.buttons["Check Answer"].tap()
                XCTAssertTrue(app.descendants(matching: .any)["answerIncorrect"].waitUntilExists(timeout: 5))
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Expected")).firstMatch.exists)
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Then I opened a file from another folder.")).firstMatch.exists)
            case "replacement":
                XCTAssertEqual(app.staticTexts["studyExerciseStimulus"].label, "We ‹need call› the service.")
                XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Copy the whole sentence")).firstMatch.exists)
                XCTAssertFalse(app.textFields["studyRewrite"].exists)
                let replacement = app.textFields["studyTarget0"]
                XCTAssertEqual(replacement.placeholderValue, "Replacement")
                replacement.tap()
                replacement.typeText("need to call")
                app.buttons["Check Answer"].tap()
                let result = app.descendants(matching: .any)["answerCorrect"]
                XCTAssertTrue(result.waitUntilExists(timeout: 5))
                XCTAssertEqual(result.label, "Correct")
            case "rewrite":
                let rewrite = app.textFields["studyRewrite"]
                XCTAssertTrue(rewrite.exists)
                rewrite.tap()
                rewrite.typeText("Does it work?")
                app.buttons["Check Answer"].tap()
            default:
                XCTAssertFalse(app.buttons["Check Choice"].exists)
                XCTAssertFalse(app.textFields["studyRewrite"].exists)
                app.buttons["studyExerciseChoice-right"].tap()
            }
            XCTAssertTrue(app.buttons["Good"].waitUntilExists(timeout: 8))
            XCTAssertFalse(app.staticTexts["Answer concealed"].exists)
            if mode != "target" {
                XCTAssertTrue(app.descendants(matching: .any)["answerCorrect"].waitUntilExists(timeout: 5))
                XCTAssertFalse(app.otherElements["studySubmittedAnswer"].exists)
            }
            let after = XCTAttachment(screenshot: app.screenshot())
            after.name = mode + "-checked"
            after.lifetime = .keepAlways
            add(after)
            app.terminate()
        }
    }
}

/// Milestone 0 recovery journeys: whole-library backup and restore, and an
/// import that reports every problem row, is fixed, and is retried.
@MainActor
final class MobileRecoverabilityUITests: NeoAnki2MobileUITestCase {
    private func createDeck(_ name: String, in app: XCUIApplication) {
        open("Create", in: app)
        app.buttons["New Deck"].tap()
        let field = app.textFields["e.g. Spanish vocabulary"]
        XCTAssertTrue(field.waitUntilExists(timeout: 3))
        field.tap(); field.typeText(name)
        app.buttons["new-deck-create"].tap()
        open("Home", in: app)
        XCTAssertTrue(app.staticTexts[name].waitUntilExists(timeout: 10))
    }

    private func openTransfer(in app: XCUIApplication) {
        open("Settings", in: app)
        // The Settings tab keeps its navigation stack between visits.
        if !app.navigationBars["Transfer"].exists {
            app.buttons["Import or Export"].tap()
        }
        XCTAssertTrue(app.navigationBars["Transfer"].waitUntilExists(timeout: 5))
    }

    private func acknowledge(_ title: String, in app: XCUIApplication) {
        let alert = app.alerts[title]
        XCTAssertTrue(alert.waitUntilExists(timeout: 30), "Missing \(title) notice")
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitUntilGone(timeout: 5))
    }

    func testLibraryBackupVerifyAndRestoreReplacesLaterChanges() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_BACKUP_FIXTURE": "1"])
        createDeck("Backed Up Deck", in: app)

        openTransfer(in: app)
        scrollToAndTap(app.buttons["backUpLibrary"], in: app)
        acknowledge("Backup Saved", in: app)
        scrollToAndTap(app.buttons["verifyLibraryBackup"], in: app)
        acknowledge("Backup Verified", in: app)

        createDeck("Created After Backup", in: app)

        openTransfer(in: app)
        scrollToAndTap(app.buttons["restoreLibraryBackup"], in: app)
        let replace = app.buttons["Replace Library"]
        XCTAssertTrue(replace.waitUntilExists(timeout: 20), "Restore impact confirmation did not appear")
        replace.tap()
        acknowledge("Library Restored", in: app)

        open("Home", in: app)
        XCTAssertTrue(app.staticTexts["Backed Up Deck"].waitUntilExists(timeout: 10))
        XCTAssertTrue(app.staticTexts["Created After Backup"].waitUntilGone(timeout: 10),
                      "A deck created after the backup survived the restore")
    }

    func testImportRowProblemsThenFixedFileImports() throws {
        let app = launchApp(environment: ["NEOANKI_TEST_SCENARIO": "mobile-transfer-row-errors"])
        open("Settings", in: app)
        app.buttons["Import or Export"].tap()
        XCTAssertTrue(app.navigationBars["Review Import"].waitUntilExists(timeout: 10))
        let importButton = app.buttons["confirmMobileImport"]
        XCTAssertTrue(importButton.waitUntilExists(timeout: 5))
        // Field problems need the item type, so they are found when Import
        // validates the whole file. Nothing is saved and the review stays open.
        importButton.tap()

        let rowTwo = app.descendants(matching: .any)["importRowIssue-2"]
        XCTAssertTrue(rowTwo.waitUntilExists(timeout: 10), "Row-level problems were not listed")
        XCTAssertTrue(app.descendants(matching: .any)["importRowIssue-3"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["importRowIssue-1"].exists)
        XCTAssertFalse(importButton.isEnabled, "A file with known problems must not be importable")

        scrollToAndTap(app.buttons["use-fixed-import-fixture"], in: app)
        XCTAssertTrue(rowTwo.waitUntilGone(timeout: 10))
        XCTAssertTrue(importButton.waitUntil(timeout: 5) { $0.isEnabled })
        importButton.tap()
        XCTAssertTrue(app.staticTexts["Imported 3 items"].waitUntilExists(timeout: 10))
    }
}

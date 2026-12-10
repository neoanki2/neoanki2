import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import Testing
@testable import NeoAnkiMobile
@testable import NeoAnkiSharedUI

/// Headless coverage of the iOS Item Type Studio journeys in
/// `Platforms/iOSUITests/NeoAnki2MobileUITests.swift`. Each test drives the
/// Studio feature model and the shared Card setup reducer the mobile screens
/// use, then checks what the journey checks on screen.
@MainActor
struct IOSItemTypeStudioJourneyTests {
    private func makeStudio(seedingFixture: Bool = false) async throws -> (ItemTypesFeatureModel, IOSJourneyLibrary) {
        let library = try await IOSJourneyLibrary()
        if seedingFixture { try await MobileItemTypeStudioUITestSeeder.seed(library: library.repository) }
        let studio = try #require(library.model.features.makeItemTypesModel())
        await studio.load()
        return (studio, library)
    }

    @Test func itemTypeStudioCreatesEditsAndAtomicallySavesCardSetups() async throws {
        let (studio, library) = try await makeStudio()
        defer { library.remove() }
        #expect(MobileCreateAction.allCases.contains(.itemTypes))
        #expect(MobileCreateAction.itemTypes.title == "Item Types & Card Setups")

        // New Item Type › Basic, then name it.
        studio.selectItemType(id: nil)
        studio.beginCreatingItemType(starter: .basic)
        var draft = try #require(studio.studioDraft)
        draft.name = "Mobile Studio"
        #expect(draft.fields.count == 2)

        // Edit Field shows Back; Move Up reorders it with a full touch target.
        let back = draft.fields[1]
        #expect(back.name == "Back")
        #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget >= 44)
        let moved = draft.moveField(id: back.id, .up)
        #expect(moved)
        #expect(draft.fields.map(\.name) == ["Back", "Front"])

        // First Card setup › Layout › Media Aside is selected.
        let setupID = try #require(draft.cardSetups.first?.id)
        #expect(CardSetupEditorReducer.apply(.chooseLayout(.mediaAside), to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].layout == .mediaAside)

        // Availability: turn the rule on, add another rule, then match Any.
        let first = draft.fields.first?.id
        #expect(CardSetupEditorReducer.apply(.setAvailability(.fieldPresent(first)), to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].availability != nil)
        let both: [CardSetupAvailabilityDraft] = [.fieldPresent(first), .fieldPresent(first)]
        #expect(CardSetupEditorReducer.apply(.setAvailability(.all(both)), to: &draft, cardSetupID: setupID))
        #expect(CardSetupEditorReducer.apply(.setAvailability(.any(both)), to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].availability == .any(both))

        // Audio Submission asks before removing the answer, then applies.
        #expect(!CardSetupEditorReducer.apply(.setInteraction(.audioSubmission, confirmAudioAnswerRemoval: false),
                                              to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].interaction != .audioSubmission)
        #expect(CardSetupEditorReducer.apply(.setInteraction(.audioSubmission, confirmAudioAnswerRemoval: true),
                                             to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].interaction == .audioSubmission)
        #expect(!draft.cardSetups[0].components.contains { $0.purpose == .expectedAnswer })

        // Media Aside is invalid without a Media component; Focus is valid.
        #expect(draft.validationIssues.contains { $0.target == .layout(cardSetupID: setupID) })
        #expect(CardSetupEditorReducer.apply(.chooseLayout(.focus), to: &draft, cardSetupID: setupID))
        #expect(draft.cardSetups[0].layout == .focus)
        #expect(!draft.validationIssues.contains { $0.target == .layout(cardSetupID: setupID) })

        // More recipes › Type Answer opens a setup named Type Answer.
        draft.cardSetups.append(try CardSetupStarter.typeAnswer.makeCardSetup(fields: draft.fields))
        #expect(draft.cardSetups.last?.name == "Type Answer")
        #expect(draft.validationIssues.isEmpty)

        // One Save persists the type and both setups together.
        studio.studioDraft = draft
        let preparation = try await studio.prepareSave()
        let saved = try await studio.commitSave(preparation)
        #expect(saved.name == "Mobile Studio")
        await studio.load()
        let reloaded = try #require(studio.itemTypes.first { $0.name == "Mobile Studio" })
        #expect(reloaded.fields.map(\.name) == ["Back", "Front"])
        #expect(reloaded.templates.map(\.name).contains("Type Answer"))
        let edited = try #require(reloaded.templates.first { $0.id == setupID })
        #expect(edited.interaction == .audioSubmission)
        #expect(edited.layout == .focus)
        #expect(edited.generateWhen != nil)
    }

    @Test func itemTypeStudioValidationRoutesToInvalidCardSetupAndFocusesIt() async throws {
        let (studio, library) = try await makeStudio()
        defer { library.remove() }
        studio.beginCreatingItemType(starter: .basic)
        var draft = try #require(studio.studioDraft)
        draft.name = "Focus Route"
        let reverse = try CardSetupStarter.reverse.makeCardSetup(fields: draft.fields)
        #expect(reverse.name == "Reverse")
        draft.cardSetups.append(reverse)
        // Clear the new setup's name, then go back and Save.
        let index = try #require(draft.cardSetups.firstIndex { $0.id == reverse.id })
        draft.cardSetups[index].name = ""
        studio.studioDraft = draft

        let issue = try #require(draft.validationIssues.first)
        #expect(ItemTypeStudioMobileRecovery.alertTitle == "Finish This Item Type")
        #expect(issue.message == "Card setup name is required.")
        #expect(issue.target == .cardSetup(reverse.id))
        await #expect(throws: ItemTypesFeatureError.self) { _ = try await studio.prepareSave() }
        #expect(!(try await library.repository.loadItemTypes().itemTypes.contains { $0.name == "Focus Route" }))

        // OK routes to that Card setup, whose editor focuses its name field.
        #expect(ItemTypeStudioMobileRecovery(issue.target) == .cardSetup(reverse.id))
        #expect(CardSetupEditorFocusPolicy.target(for: issue.target, cardSetupID: reverse.id) == .cardSetup(reverse.id))
        #expect(CardSetupEditorFocusPolicy.target(for: issue.target, cardSetupID: draft.cardSetups[0].id) == nil)
        #expect(ItemTypeStudioAccessibilityID.cardSetupName == "cardSetupEditor.name")
    }

    // Accessibility audit journeys. The UI tests open the seeded "Studio
    // Legacy Fixture" Card setup in landscape at the largest text size in Dark
    // Mode, mount one editor section, check that its real control renders,
    // and run the platform accessibility audit. Rendering, contrast, and
    // overflow need a window; these tests cover the fixture, the decision of
    // what each section mounts, and the labels and identifiers it exposes.

    private func openLegacySetup() async throws -> (ItemTypeStudioDraft, CardSetupDraft, IOSJourneyLibrary) {
        let (studio, library) = try await makeStudio(seedingFixture: true)
        studio.selectItemType(id: MobileItemTypeStudioUITestSeeder.legacyItemTypeID)
        #expect(studio.beginEditingSelectedItemType())
        let draft = try #require(studio.studioDraft)
        let setup = try #require(draft.cardSetups.first { $0.id == MobileItemTypeStudioUITestSeeder.legacyCardSetupID })
        return (draft, setup, library)
    }

    @Test func tabletCardSetupControlsHaveNoHorizontalOverflow() async throws {
        let (_, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(setup.name == "Legacy Additional")
        #expect(ItemTypeStudioAccessibilityID.cardSetupEditor == "cardSetupEditor")
        #expect(ItemTypeStudioAccessibilityID.cardSetupName == "cardSetupEditor.name")
        #expect(ItemTypeStudioAccessibilityID.answerMethod == "cardSetupEditor.answerMethod")
        // At accessibility sizes rows stack vertically and nested rules stop indenting.
        #expect(CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(isAccessibilitySize: true, availableWidth: 1_366))
        #expect(CardSetupEditorLayoutMetrics.availabilityIndentation(depth: 20)
            == CardSetupEditorLayoutMetrics.maximumAvailabilityIndentation)
        #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget == 44)
    }

    @Test func itemTypeStudioPreviewAccessibility() async throws {
        let (draft, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(CardSetupEditorAuditSection(rawValue: "preview") == .preview)
        #expect(ItemTypeStudioAccessibilityID.auditSection(.preview) == "cardSetupEditor.auditSection.preview")
        #expect(CardSetupEditorAccessibilityLabel.preview == "Preview")
        // The preview's question names its source field, "Front".
        let projection = CardSetupEditorProjection(setup: setup, fields: draft.sourceFields(for: setup))
        let question = try #require(projection.resolvedComponents.first { $0.purpose == .question })
        #expect(question.value == .text("Front"))
        // The answer stays concealed until revealed.
        let answer = try #require(projection.resolvedComponents.first { $0.purpose == .expectedAnswer })
        #expect(answer.presentation.reveal == .hiddenUntilAnswer)
    }

    @Test func itemTypeStudioAdditionalContentAccessibility() async throws {
        let (draft, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(ItemTypeStudioAccessibilityID.auditSection(.additional) == "cardSetupEditor.auditSection.additional")
        let fields = draft.sourceFields(for: setup)
        let projection = CardSetupEditorProjection(setup: setup, fields: fields)
        // The noncanonical legacy component is listed under Additional content.
        let additional = try #require(setup.components.first { projection.isAdditional($0.id) })
        #expect(additional.id == MobileItemTypeStudioUITestSeeder.legacyAdditionalComponentID)
        #expect(CardSetupEditorAccessibilityLabel.editSource(additional.source, fields: fields)
            == "Edit source, Legacy Notes")
        #expect(ItemTypeStudioAccessibilityID.additionalSource(additional.id)
            == "cardSetupEditor.additionalSource.\(additional.id)")
    }

    @Test func itemTypeStudioAdvancedAccessibility() async throws {
        let (_, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(ItemTypeStudioAccessibilityID.auditSection(.advanced) == "cardSetupEditor.auditSection.advanced")
        #expect(CardSetupEditorAccessibilityLabel.advanced == "Advanced")
        #expect(ItemTypeStudioAccessibilityID.advanced == "cardSetupEditor.advanced")
        // Advanced stays collapsed until opened, unless validation needs it.
        #expect(!CardSetupEditorAdvancedPolicy.startsExpanded)
        #expect(CardSetupEditorFocusPolicy.disclosures(for: .availability(cardSetupID: setup.id), cardSetupID: setup.id,
                                                       additionalComponentIDs: []).showsAdvanced)
    }

    @Test func itemTypeStudioAvailabilityAccessibility() async throws {
        var (draft, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(ItemTypeStudioAccessibilityID.auditSection(.availability) == "cardSetupEditor.auditSection.availability")
        #expect(CardSetupEditorAccessibilityLabel.availabilityRule == "Availability rule")
        #expect(ItemTypeStudioAccessibilityID.availability == "cardSetupEditor.availability")
        // The switch is off for the fixture and turns a rule on.
        #expect(setup.availability == nil)
        #expect(CardSetupEditorReducer.apply(.setAvailability(.fieldPresent(draft.fields.first?.id)),
                                             to: &draft, cardSetupID: setup.id))
        #expect(draft.cardSetups.first { $0.id == setup.id }?.availability != nil)
    }

    @Test func itemTypeStudioLearningRouteAccessibility() async throws {
        let (_, setup, library) = try await openLegacySetup()
        defer { library.remove() }
        #expect(ItemTypeStudioAccessibilityID.auditSection(.learningRoute) == "cardSetupEditor.auditSection.learningRoute")
        #expect(CardSetupEditorAccessibilityLabel.learningRoute == "Learning route")
        #expect(ItemTypeStudioAccessibilityID.learningRoute == "cardSetupEditor.learningRoute")
        // The section edits the fixture's stored route.
        #expect(setup.learningRoute.input == .text)
        #expect(setup.learningRoute.operation == .recall)
    }
}

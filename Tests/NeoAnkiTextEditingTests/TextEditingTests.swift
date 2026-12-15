import SwiftUI
import Observation
import Testing
@testable import NeoAnkiTextEditing

@Test @MainActor func dirtyDraftRequiresAnExplicitDecision() {
    let dismissal = DraftDismissal()
    var closed = 0
    dismissal.request(isDirty: true) { closed += 1 }
    #expect(dismissal.confirmsDiscard)
    #expect(closed == 0)
    dismissal.keepEditing()
    #expect(closed == 0)
    dismissal.request(isDirty: true) { closed += 1 }
    dismissal.discard()
    dismissal.discard()
    #expect(closed == 1)
}

@Test @MainActor func cleanDraftClosesAndBusyDraftDoesNot() {
    let dismissal = DraftDismissal()
    var closed = false
    dismissal.request(isDirty: false, isBusy: true) { closed = true }
    #expect(!closed)
    #expect(!dismissal.confirmsDiscard)
    dismissal.request(isDirty: false) { closed = true }
    #expect(closed)
}

#if os(macOS)
import AppKit

private final class ObservationChangeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    func recordChange() {
        lock.lock()
        defer { lock.unlock() }
        changed = true
    }

    var wasChanged: Bool {
        lock.lock()
        defer { lock.unlock() }
        return changed
    }
}

@Test @MainActor func anchorRegistrationDoesNotInvalidateItsRenderingObserver() {
    let router = EditingRouter()
    let anchor = EditingAnchorView(frame: .zero)
    let update = ObservationChangeProbe()

    // updateNSView runs inside SwiftUI's observation transaction. Registering
    // there must not subscribe the rendering view to the router's registry.
    withObservationTracking {
        router.register(anchor)
    } onChange: {
        update.recordChange()
    }

    router.register(anchor)
    #expect(!update.wasChanged)
    router.unregister(anchor)
    #expect(!update.wasChanged)
}

@Test @MainActor func anchorLifecycleDoesNotInvalidateAnotherAnchorObserver() {
    let router = EditingRouter()
    let first = EditingAnchorView(frame: .zero)
    let second = EditingAnchorView(frame: .zero)
    let update = ObservationChangeProbe()

    withObservationTracking {
        router.register(first)
    } onChange: {
        update.recordChange()
    }

    router.register(second)
    router.unregister(first)
    router.unregister(second)
    #expect(!update.wasChanged)
}

@Test @MainActor func undoAvailabilityStillNotifiesPresentationObservers() {
    let router = EditingRouter()
    let update = ObservationChangeProbe()

    withObservationTracking {
        _ = router.canUndo
    } onChange: {
        update.recordChange()
    }

    router.canUndo = true
    #expect(update.wasChanged)
}

@Test func textAlwaysOwnsUndoEvenWhenItsHistoryIsEmpty() {
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: true, hasContext: true) == .text)
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: false, hasContext: true) == .context)
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: false, hasContext: false) == .none)
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: true, hasContext: true, textHasHistory: false) == .text)
}

@Test func untouchedAutofocusedTextPassesUndoToAContextThatReachesIt() {
    // A study answer field takes focus on its own; before anything is typed
    // there, Command-Z still undoes the last grade.
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: true, hasContext: true, textHasHistory: false,
                                           contextReachesUntouchedText: true) == .context)
    // Typing gives the text its own history, which Command-Z edits first.
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: true, hasContext: true, textHasHistory: true,
                                           contextReachesUntouchedText: true) == .text)
    #expect(EditingCommandPolicy.undoOwner(textOwnsFocus: true, hasContext: false, textHasHistory: false,
                                           contextReachesUntouchedText: true) == .text)
}

@Test func emptyTextKeepsShortcutsThatActWhenItIsEmpty() {
    #expect(EditingCommandPolicy.permitsShortcut(textOwnsFocus: true, sameWindow: true, hasSheet: false, enabled: true,
                                                 isRepeat: false, textFocus: .actsWhenTextIsEmpty, textIsEmpty: true))
    #expect(!EditingCommandPolicy.permitsShortcut(textOwnsFocus: true, sameWindow: true, hasSheet: false, enabled: true,
                                                  isRepeat: false, textFocus: .actsWhenTextIsEmpty, textIsEmpty: false))
    #expect(!EditingCommandPolicy.permitsShortcut(textOwnsFocus: true, sameWindow: true, hasSheet: false, enabled: true,
                                                  isRepeat: false, textFocus: .standsDown, textIsEmpty: true))
    // A sheet, another window, a disabled action, or key repeat still blocks it.
    for (sameWindow, sheet, enabled, repeating) in [(false, false, true, false), (true, true, true, false),
                                                    (true, false, false, false), (true, false, true, true)] {
        #expect(!EditingCommandPolicy.permitsShortcut(textOwnsFocus: true, sameWindow: sameWindow, hasSheet: sheet,
                                                      enabled: enabled, isRepeat: repeating,
                                                      textFocus: .actsWhenTextIsEmpty, textIsEmpty: true))
    }
}

@Test @MainActor func anIMECompositionIsNotEmptyText() {
    let text = NSTextView()
    #expect(EditingRouter.textIsEmpty(text))
    text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0),
                       replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(text.hasMarkedText())
    #expect(!EditingRouter.textIsEmpty(text))
    text.unmarkText()
    text.string = ""
    let field = NSTextField(string: "Paris")
    #expect(!EditingRouter.textIsEmpty(field))
    field.stringValue = ""
    #expect(EditingRouter.textIsEmpty(field))
    #expect(!EditingRouter.textIsEmpty(NSView()))
}

@Test func returnBelongsToMultilineEditorsWhileFieldsKeepSubmit() {
    #expect(EditingCommandPolicy.deliversReturnToEditor(keyCode: 36, isFieldEditor: false, hasModifiers: false))
    #expect(EditingCommandPolicy.deliversReturnToEditor(keyCode: 76, isFieldEditor: false, hasModifiers: false))
    #expect(!EditingCommandPolicy.deliversReturnToEditor(keyCode: 36, isFieldEditor: true, hasModifiers: false))
    #expect(!EditingCommandPolicy.deliversReturnToEditor(keyCode: 36, isFieldEditor: false, hasModifiers: true))
    #expect(!EditingCommandPolicy.deliversReturnToEditor(keyCode: 49, isFieldEditor: false, hasModifiers: false))
}

@Test func shortcutsRequireAnUnobstructedNontextContext() {
    #expect(EditingCommandPolicy.permitsShortcut(textOwnsFocus: false, sameWindow: true, hasSheet: false, enabled: true, isRepeat: false))
    for (text, sameWindow, sheet, enabled, repeating) in [
        (true, true, false, true, false),
        (false, false, false, true, false),
        (false, true, true, true, false),
        (false, true, false, false, false),
        (false, true, false, true, true),
    ] {
        #expect(!EditingCommandPolicy.permitsShortcut(textOwnsFocus: text, sameWindow: sameWindow, hasSheet: sheet, enabled: enabled, isRepeat: repeating))
    }
}

@Test @MainActor func nativeTextAndFieldEditorsOwnTheirKeys() {
    #expect(EditingRouter.textOwnsFocus(NSTextView()))
    #expect(EditingRouter.textOwnsFocus(NSTextField()))
    #expect(!EditingRouter.textOwnsFocus(NSView()))
    #expect(!EditingRouter.textOwnsFocus(nil))
}

@Test @MainActor func independentNativeHistoriesPreserveUnicodeAndWhitespace() {
    let first = PlainTextView(frame: .zero, textContainer: nil)
    let second = PlainTextView(frame: .zero, textContainer: nil)
    first.allowsUndo = true
    second.allowsUndo = true
    let source = "  Весна 🌸\n\nSecond stanza\n"
    first.insertText(source, replacementRange: NSRange(location: 0, length: 0))
    first.breakUndoCoalescing()
    second.insertText("Another poem", replacementRange: NSRange(location: 0, length: 0))
    second.breakUndoCoalescing()
    #expect(first.string == source)
    first.undoManager?.undo()
    #expect(first.string.isEmpty)
    #expect(second.string == "Another poem")
    first.undoManager?.redo()
    #expect(first.string == source)
}

@Test @MainActor func previewRoundTripRetainsActualEditorSelectionAndUndo() throws {
    var draft = "First line\nSecond line"
    let session = PlainTextEditorSession()
    let editor = NativePlainTextEditor(text: Binding(get: { draft }, set: { draft = $0 }),
                                      session: session, label: "Poem", identifier: "poem")
    let coordinator = editor.makeCoordinator()
    let scroll = editor.makeNativeScrollView()
    editor.updateNativeView(scroll, coordinator: coordinator)
    let text = try #require(scroll.documentView as? NSTextView)
    #expect(text.allowsUndo)
    #expect(!text.isRichText)
    #expect(text.usesFindBar)
    #expect(!text.isAutomaticQuoteSubstitutionEnabled)
    text.setSelectedRange(NSRange(location: 5, length: 0))
    text.insertText(" new", replacementRange: text.selectedRange())
    text.breakUndoCoalescing()
    #expect(draft == "First new line\nSecond line")
    let selection = text.selectedRange()
    NativePlainTextEditor.dismantleNSView(scroll, coordinator: coordinator)
    let remounted = editor.makeNativeScrollView()
    editor.updateNativeView(remounted, coordinator: coordinator)
    #expect(remounted === scroll)
    #expect(text.selectedRange() == selection)
    text.undoManager?.undo()
    #expect(draft == "First line\nSecond line")
    text.undoManager?.redo()
    #expect(draft == "First new line\nSecond line")
}

@Test @MainActor func externalReplacementCanBeUndoneAndClampsSelection() throws {
    var draft = "Longer source"
    let editor = NativePlainTextEditor(text: Binding(get: { draft }, set: { draft = $0 }),
                                      session: PlainTextEditorSession(), label: "Source", identifier: "source")
    let coordinator = editor.makeCoordinator()
    let scroll = editor.makeNativeScrollView()
    editor.updateNativeView(scroll, coordinator: coordinator)
    let text = try #require(scroll.documentView as? NSTextView)
    text.setSelectedRange(NSRange(location: 10, length: 3))
    draft = "Short"
    editor.updateNativeView(scroll, coordinator: coordinator)
    #expect(text.string == "Short")
    #expect(text.selectedRange() == NSRange(location: 5, length: 0))
    text.undoManager?.undo()
    #expect(draft == "Longer source")
}

@Test @MainActor func dynamicFieldSessionsAreIndependentAndRetireWithTheirRecords() {
    let sessions = PlainTextEditorSessions()
    let author = sessions.session(for: "author")
    #expect(sessions.session(for: "author") === author)
    #expect(sessions.session(for: "title") !== author)
    sessions.retain(identifiers: ["title"])
    #expect(sessions.session(for: "author") !== author)
}

@Test @MainActor func actualUndoDispatchNeverFallsThroughAnEmptyTextHistory() {
    let text = PlainTextView(frame: .zero, textContainer: nil)
    text.allowsUndo = true
    var contextualUndos = 0
    var contextualRedos = 0
    let context = EditingUndoContext(canUndo: true, canRedo: true,
                                    undo: { contextualUndos += 1 }, redo: { contextualRedos += 1 })
    EditingRouter.performUndo(responder: text, context: context)
    #expect(contextualUndos == 0)
    text.insertText("Typed text", replacementRange: NSRange(location: 0, length: 0))
    text.breakUndoCoalescing()
    EditingRouter.performUndo(responder: text, context: context)
    #expect(text.string.isEmpty)
    #expect(contextualUndos == 0)
    EditingRouter.performUndo(responder: text, context: context, redo: true)
    #expect(text.string == "Typed text")
    #expect(contextualRedos == 0)
    EditingRouter.performUndo(responder: nil, context: context)
    EditingRouter.performUndo(responder: nil, context: context, redo: true)
    #expect(contextualUndos == 1)
    #expect(contextualRedos == 1)
}

@Test @MainActor func bindingRefreshDoesNotReplaceMarkedText() throws {
    var draft = ""
    let editor = NativePlainTextEditor(text: Binding(get: { draft }, set: { draft = $0 }),
                                      session: PlainTextEditorSession(), label: "Source", identifier: "source")
    let scroll = editor.makeNativeScrollView()
    let coordinator = editor.makeCoordinator()
    editor.updateNativeView(scroll, coordinator: coordinator)
    let text = try #require(scroll.documentView as? NSTextView)
    text.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
    #expect(text.hasMarkedText())
    draft = "External refresh"
    editor.updateNativeView(scroll, coordinator: coordinator)
    #expect(text.string == "に")
    text.insertText("日本", replacementRange: text.markedRange())
    #expect(draft == "日本")
}

#endif

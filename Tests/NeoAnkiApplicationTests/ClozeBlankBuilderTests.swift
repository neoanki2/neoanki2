import NeoAnkiApplication
import NeoAnkiCore
import Testing

/// Blank authoring shared by the Mac cloze editor and the iOS cloze selection
/// editor.
@Test func clozeBlankBuilderUsesCurrentSelectionAndRequestedGroup() throws {
    let text = "Alpha beta gamma"
    let blank = try #require(ClozeBlankBuilder.blank(
        text: text,
        selectionStart: 6,
        selectionLength: 4,
        group: 7
    ))

    #expect(blank == ClozeSpan(group: 7, start: 6, length: 4))
    #expect(ClozeValidation.displayText(
        from: text,
        blanks: [blank],
        revealed: false,
        group: 7
    ) == "Alpha […] gamma")
}

@Test func clozeBlankBuilderRejectsExtremeOffsetsWithoutTrapping() {
    #expect(ClozeBlankBuilder.blank(
        text: "safe",
        selectionStart: Int.max,
        selectionLength: 1,
        group: 1
    ) == nil)
    #expect(ClozeBlankBuilder.blank(
        text: "safe",
        selectionStart: 1,
        selectionLength: Int.max,
        group: 1
    ) == nil)
}

/// iOS once numbered a new blank `max + 1` directly, which traps when a
/// stored group is `Int.max`.
@Test func clozeBlankBuilderNumbersNewGroupsWithoutOverflow() {
    #expect(ClozeBlankBuilder.nextGroup(after: []) == 1)
    #expect(ClozeBlankBuilder.nextGroup(after: [ClozeSpan(group: 2, start: 0, length: 1), ClozeSpan(group: 5, start: 2, length: 1)]) == 6)
    #expect(ClozeBlankBuilder.nextGroup(after: [ClozeSpan(group: Int.max, start: 0, length: 1)]) == 1)
}

@Test func clozeBlankBuilderMarksSelectionOrTheLastWordAndRejectsOverlap() throws {
    let text = "Alpha beta gamma"
    let first = try #require(try ClozeBlankBuilder.markingSelection(
        in: text, selectionStart: 0, selectionLength: 5, group: nil, blanks: []
    ))
    #expect(first == [ClozeSpan(group: 1, start: 0, length: 5)])

    let lastWord = try #require(try ClozeBlankBuilder.markingSelection(
        in: text, selectionStart: nil, selectionLength: 0, group: nil, blanks: first
    ))
    #expect(lastWord.last == ClozeSpan(group: 2, start: 11, length: 5))

    #expect(throws: (any Error).self) {
        try ClozeBlankBuilder.markingSelection(in: text, selectionStart: 2, selectionLength: 5, group: nil, blanks: first)
    }
    #expect(try ClozeBlankBuilder.markingSelection(in: "   ", selectionStart: 0, selectionLength: 1, group: nil, blanks: []) == nil)
}

@Test func clozeBlankBuilderConvertsUTF16SelectionsToCharacterOffsets() throws {
    let text = "👍🏽 ok"
    // The emoji with its skin-tone modifier is four UTF-16 units and one character.
    let whole = try #require(ClozeBlankBuilder.characterSelection(in: text, utf16Location: 0, utf16Length: 4))
    #expect(whole.start == 0)
    #expect(whole.length == 1)
    let word = try #require(ClozeBlankBuilder.characterSelection(in: text, utf16Location: 5, utf16Length: 2))
    #expect(word.start == 2)
    #expect(word.length == 2)
    #expect(ClozeBlankBuilder.characterSelection(in: text, utf16Location: 0, utf16Length: 0) == nil)
    #expect(ClozeBlankBuilder.characterSelection(in: text, utf16Location: 6, utf16Length: 9) == nil)
}

@Test func clozeBlankBuilderExplainsRemovedBlanks() {
    #expect(ClozeBlankBuilder.removedBlanksMessage(count: 0) == nil)
    #expect(ClozeBlankBuilder.removedBlanksMessage(count: 1)
        == "One blank was removed because the edit crossed its boundary. Mark it again if needed.")
    #expect(ClozeBlankBuilder.removedBlanksMessage(count: 3)
        == "3 blanks were removed because the edit crossed their boundaries. Mark them again if needed.")
}

import Foundation
import SwiftUI
import Testing

@testable import NeoAnki2

// Every keyboard shortcut the Mac shell binds, by the policy constant that
// owns it. The table is the review surface: a new shortcut must be a named
// constant, appear here, and not collide with another command or with the
// standard macOS equivalents the app keeps (Edit, window, and app menus).

private struct ShellShortcut {
    let command: String
    /// The constant's spelling at its `.keyboardShortcut(...)` call site.
    let constant: String
    let shortcut: KeyboardShortcut
    let expected: KeyboardShortcut
}

private let shellShortcuts: [ShellShortcut] = [
    ShellShortcut(command: "New Item", constant: "LibraryCommandShortcut.newItem",
                  shortcut: LibraryCommandShortcut.newItem, expected: KeyboardShortcut("n", modifiers: .command)),
    ShellShortcut(command: "Add Word…", constant: "LibraryCommandShortcut.addWord",
                  shortcut: LibraryCommandShortcut.addWord, expected: KeyboardShortcut("n", modifiers: [.command, .shift])),
    ShellShortcut(command: "Build Deck…", constant: "LibraryCommandShortcut.buildDeck",
                  shortcut: LibraryCommandShortcut.buildDeck, expected: KeyboardShortcut("b", modifiers: [.command, .shift])),
    ShellShortcut(command: "Browse Items", constant: "LibraryCommandShortcut.browseItems",
                  shortcut: LibraryCommandShortcut.browseItems, expected: KeyboardShortcut("b", modifiers: [.command, .option])),
    ShellShortcut(command: "Show/Hide Answer Column", constant: "LibraryCommandShortcut.toggleAnswerColumn",
                  shortcut: LibraryCommandShortcut.toggleAnswerColumn,
                  expected: KeyboardShortcut("a", modifiers: [.command, .option])),
    ShellShortcut(command: "Item Types…", constant: "TemplatesNavigatorPolicy.openShortcut",
                  shortcut: TemplatesNavigatorPolicy.openShortcut, expected: KeyboardShortcut("t", modifiers: [.command, .shift])),
    ShellShortcut(command: "Start Study", constant: "StudyCommandShortcut.startStudy",
                  shortcut: StudyCommandShortcut.startStudy, expected: KeyboardShortcut("s", modifiers: [.command, .shift])),
    ShellShortcut(command: "Item Type Studio: Save", constant: "MacItemTypeStudioPolicy.saveShortcut",
                  shortcut: MacItemTypeStudioPolicy.saveShortcut, expected: KeyboardShortcut("s", modifiers: .command)),
    ShellShortcut(command: "Item Type Studio: Add Field", constant: "MacItemTypeStudioPolicy.addFieldShortcut",
                  shortcut: MacItemTypeStudioPolicy.addFieldShortcut,
                  expected: KeyboardShortcut("f", modifiers: [.command, .shift])),
]

/// Standard equivalents the app keeps: Undo/Redo (NativeEditingCommands),
/// the system Edit menu and Find, and the app and window menus.
private let reservedShortcuts: [(String, KeyboardShortcut)] = [
    ("Undo", KeyboardShortcut("z", modifiers: .command)),
    ("Redo", KeyboardShortcut("z", modifiers: [.command, .shift])),
    ("Cut", KeyboardShortcut("x", modifiers: .command)),
    ("Copy", KeyboardShortcut("c", modifiers: .command)),
    ("Paste", KeyboardShortcut("v", modifiers: .command)),
    ("Select All", KeyboardShortcut("a", modifiers: .command)),
    ("Find", KeyboardShortcut("f", modifiers: .command)),
    ("Settings…", KeyboardShortcut(",", modifiers: .command)),
    ("Hide", KeyboardShortcut("h", modifiers: .command)),
    ("Quit", KeyboardShortcut("q", modifiers: .command)),
    ("Close", KeyboardShortcut("w", modifiers: .command)),
    ("Minimize", KeyboardShortcut("m", modifiers: .command)),
    ("Full Screen", KeyboardShortcut("f", modifiers: [.command, .control])),
]

private func describe(_ shortcut: KeyboardShortcut) -> String {
    var text = ""
    if shortcut.modifiers.contains(.control) { text += "⌃" }
    if shortcut.modifiers.contains(.option) { text += "⌥" }
    if shortcut.modifiers.contains(.shift) { text += "⇧" }
    if shortcut.modifiers.contains(.command) { text += "⌘" }
    return text + String(shortcut.key.character).uppercased()
}

private func sameShortcut(_ lhs: KeyboardShortcut, _ rhs: KeyboardShortcut) -> Bool {
    lhs.key == rhs.key && lhs.modifiers == rhs.modifiers
}

@Test(arguments: shellShortcuts.map(\.command))
func shellShortcutIsTheDocumentedKeyAndUnique(command: String) throws {
    let entry = try #require(shellShortcuts.first { $0.command == command })
    #expect(sameShortcut(entry.shortcut, entry.expected),
            "\(command) is \(describe(entry.shortcut)), expected \(describe(entry.expected))")

    let clashes = shellShortcuts.filter { $0.command != command && sameShortcut($0.shortcut, entry.shortcut) }
    #expect(clashes.isEmpty, "\(describe(entry.shortcut)) is bound to \(command) and \(clashes.map(\.command))")
    for (name, reserved) in reservedShortcuts where sameShortcut(reserved, entry.shortcut) {
        Issue.record("\(command) takes \(describe(reserved)), the standard \(name) shortcut")
    }
}

/// Every `.keyboardShortcut(...)` in the Mac shell uses a standard action
/// (Return or Escape) or one of the table's named constants, and every
/// constant in the table is bound somewhere.
@Test func shellBindsShortcutsOnlyThroughPolicyConstants() throws {
    let shell = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/NeoAnki2", isDirectory: true)
    let files = try FileManager.default.contentsOfDirectory(at: shell, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" }
    try #require(!files.isEmpty)

    let standard: Set<String> = [".cancelAction", ".defaultAction"]
    let constants = Set(shellShortcuts.map(\.constant))
    let binding = try Regex(#"\.keyboardShortcut\(([^)]*)\)"#)
    var bound = Set<String>()
    for file in files {
        let source = try String(contentsOf: file, encoding: .utf8)
        for match in source.matches(of: binding) {
            let argument = String(source[match.output[1].range!]).trimmingCharacters(in: .whitespaces)
            if standard.contains(argument) { continue }
            #expect(constants.contains(argument),
                    "\(file.lastPathComponent) binds \(argument); use a policy constant listed in MacCommandShortcutTests")
            bound.insert(argument)
        }
    }
    #expect(bound == constants, "Unbound constants: \(constants.subtracting(bound).sorted())")
}

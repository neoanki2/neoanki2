import AppKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
@testable import NeoAnkiSharedUI
import NeoAnkiTestSupport
import SwiftUI
import Testing
@testable import NeoAnki2

// Every multiple-choice card renders the same footer control. The tile row
// must sit on the card's center line. Set NEOANKI_CHOICE_LAYOUT_IMAGES to a
// folder to also write the Mac window and iPhone-width footer images used to
// compare the layout with its mockups. Nothing here opens a window.

@Test @MainActor func choiceTilesSitOnTheFooterCenterLine() throws {
    let notes = "ABCDEFG".map(String.init)
    let picker = StudyChoicePicker(options: notes, arrangement: .tiles, showsShortcuts: true,
                                   choose: { _ in }, decline: {})
        .padding(.horizontal, 24)
    let bounds = try paintedBounds(of: picker, size: CGSize(width: 960, height: 120))
    let center = bounds.midX
    #expect(abs(center - 480) <= 2, "Tiles are centered, not leading (center \(center))")
}

@Test @MainActor func choiceLayoutImagesMatchTheMockups() async throws {
    guard let path = ProcessInfo.processInfo.environment["NEOANKI_CHOICE_LAYOUT_IMAGES"] else { return }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    let piano = try await ChoiceFixture.visual(options: "ABCDEFG".map(String.init), correct: "G")
    try await piano.render("mac-a-piano", in: directory)
    piano.study.choose("B")
    try await piano.render("mac-e-piano-wrong", in: directory)

    let declined = try await ChoiceFixture.visual(options: "ABCDEFG".map(String.init), correct: "G")
    try await declined.render("mac-e-piano-dont-know-before", in: directory)
    declined.study.declineChoice()
    try await declined.render("mac-e-piano-dont-know", in: directory)

    let grammar = try await ChoiceFixture.exercise(cue: "No version has been selected",
        options: ["I need a better version.", "I need better version."])
    try await grammar.render("mac-b-grammar", in: directory)
    grammar.study.choose("I need better version.")
    try await grammar.render("mac-b-grammar-wrong", in: directory)

    let phrases = try await ChoiceFixture.exercise(cue: "Postpone",
        options: ["to give up", "to take over", "to put off", "to look into"])
    try await phrases.render("mac-c-phrases", in: directory)

    let many = try await ChoiceFixture.exercise(cue: "Choose the correct sentence", options: [
        "She has lived here since 2010.", "She lives here since 2010.", "She is living here since 2010.",
        "She has been live here since 2010.", "She lived here since 2010.", "She had lived here since 2010.",
    ])
    try await many.render("mac-d-many", in: directory)

    // The iPhone footer, at phone widths. The iOS shell renders the same
    // shared control without key hints.
    for (name, options, width) in [
        ("phone-f-piano", "ABCDEFG".map(String.init), 390.0),
        ("phone-g-grammar", ["I need a better version.", "I need better version."], 390.0),
        ("phone-c-phrases", ["to give up", "to take over", "to put off", "to look into"], 390.0),
        ("phone-h-piano-narrow", "ABCDEFG".map(String.init), 300.0),
    ] {
        let footer = StudyChoicePicker(options: options, arrangement: StudyChoiceArrangement(labels: options),
                                       showsShortcuts: false, choose: { _ in }, decline: {})
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
        try writePNG(footer, size: CGSize(width: width, height: 260), to: directory.appendingPathComponent("\(name).png"))
    }
}

@MainActor
private struct ChoiceFixture {
    let store: ItemStore
    let study: StudyModel
    let items: ItemBrowserFeatureModel
    let decks: DeckListFeatureModel
    let hosted = HostedStudyView()

    static func make(_ seed: (ItemStore, SQLiteLibraryRepository) async throws -> Void) async throws -> ChoiceFixture {
        let directory = TestTemporaryDirectory.url
            .appendingPathComponent("neoanki2-choice-render-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let media = try MediaStore(rootDirectory: directory)
        let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"), mediaStore: media)
        try await store.bootstrap()
        try await seed(store, SQLiteLibraryRepository(store: store))
        let study = StudyModel(store: store)
        let items = ItemBrowserFeatureModel(store: store, mediaStore: media)
        let decks = DeckListFeatureModel(store: store)
        return ChoiceFixture(store: store, study: study, items: items, decks: decks)
    }

    /// A Piano Staff Note-style card: a staff image with authored note choices.
    static func visual(options: [String], correct: String) async throws -> ChoiceFixture {
        try await make { store, library in
            let exerciseField = FieldDef(name: "Note Choices", type: .studyExercise, isRequired: true)
            let imageField = FieldDef(name: "Staff notation", type: .image, isRequired: true)
            let media = try await library.reserveMedia(data: try staffImage(), kind: .image, altText: "Staff", asOf: .now)
            let type = ItemType(name: "Piano Staff Note", fields: [exerciseField, imageField], templates: [
                Template(name: "Piano Staff Note", layout: .focus, components: [
                    .init(region: .primary, purpose: .question, source: .field(exerciseField.id)),
                    .init(region: .media, purpose: .question, source: .field(imageField.id)),
                    .init(region: .secondary, purpose: .expectedAnswer, source: .literal(correct),
                          presentation: .init(reveal: .hiddenUntilAnswer)),
                ], interaction: .choose, skill: .init(input: .diagram, output: .selection, operation: .recognize)),
            ])
            _ = try await store.createItemType(type)
            let exercise = StudyExercise(mode: .choose, prompt: "Which note is this?",
                                         options: options.map { .init(id: $0, label: $0) }, correctOptionID: correct)
            _ = try await store.createItem(Item(itemTypeID: type.id, fields: [
                .init(fieldID: exerciseField.id, value: .studyExercise(exercise)),
                .init(fieldID: imageField.id, value: .media(media.reference)),
            ]))
        }
    }

    /// An English Grammar — Choose-style exercise; the first option is right.
    static func exercise(cue: String, options: [String]) async throws -> ChoiceFixture {
        try await make { store, _ in
            let exerciseField = FieldDef(name: "Exercise", type: .studyExercise, isRequired: true)
            let cueField = FieldDef(name: "Cue", type: .text)
            let solutionField = FieldDef(name: "Solution", type: .text, isRequired: true)
            let type = ItemType(name: "Grammar Choose", fields: [exerciseField, cueField, solutionField], templates: [
                Template(name: "Choose", layout: .split, components: [
                    .init(region: .primary, purpose: .question, source: .field(exerciseField.id)),
                    .init(region: .label, purpose: .supporting, source: .field(cueField.id)),
                    .init(region: .secondary, purpose: .expectedAnswer, source: .field(solutionField.id),
                          presentation: .init(reveal: .hiddenUntilAnswer)),
                ], interaction: .choose, skill: .init(input: .text, output: .selection, operation: .classify)),
            ])
            _ = try await store.createItemType(type)
            let exercise = StudyExercise(mode: .choose, prompt: "",
                                         options: options.enumerated().map { .init(id: "\($0.offset + 1)", label: $0.element) },
                                         correctOptionID: "1")
            _ = try await store.createItem(Item(itemTypeID: type.id, fields: [
                .init(fieldID: exerciseField.id, value: .studyExercise(exercise)),
                .init(fieldID: cueField.id, value: .text(cue)),
                .init(fieldID: solutionField.id, value: .text(options[0])),
            ]))
        }
    }

    /// The window's view stays hosted across states: `StudyView` starts its
    /// session from `.task`, so a fresh host would reload the card.
    func render(_ name: String, in directory: URL, size: CGSize = CGSize(width: 960, height: 600)) async throws {
        if hosted.view == nil {
            let view = StudyView(
                model: study, itemsModel: items, decksModel: decks, scope: .allDecks, mediaStore: items.mediaStore,
                endSessionTrigger: .constant(false), isEditingCard: .constant(false),
                prepareExtraStudy: { _ in {} }, onEndSession: {}
            )
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: AnyView(view))
            host.appearance = NSAppearance(named: .darkAqua)
            host.frame = CGRect(origin: .zero, size: size)
            hosted.view = host
        }
        let host = try #require(hosted.view)
        // Observable readiness: the card is on screen and nothing is loading.
        for _ in 0 ..< 500 where study.isLoading || study.currentCard == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(study.currentCard != nil && !study.isLoading, "\(name) never showed its card")
        // Let images decode and the state change lay out.
        for _ in 0 ..< 20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: directory.appendingPathComponent("\(name).png"))
    }
}

@MainActor
private final class HostedStudyView {
    var view: NSHostingView<AnyView>?
}

@MainActor
private func staffImage() throws -> Data {
    let size = NSSize(width: 320, height: 320)
    let image = NSImage(size: size, flipped: false) { rect in
        NSColor(white: 0.985, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.1, alpha: 1).setStroke()
        for line in 0 ..< 5 {
            let path = NSBezierPath()
            let y = 120 + CGFloat(line) * 18
            path.move(to: NSPoint(x: 24, y: y))
            path.line(to: NSPoint(x: 296, y: y))
            path.lineWidth = 2
            path.stroke()
        }
        NSColor(white: 0.1, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: 170, y: 84, width: 26, height: 18)).fill()
        return true
    }
    let tiff = try #require(image.tiffRepresentation)
    return try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
}

@MainActor
private func host<V: View>(_ view: V, size: CGSize) throws -> NSBitmapImageRep {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark))
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
}

@MainActor
private func writePNG<V: View>(_ view: V, size: CGSize, to url: URL) throws {
    let bitmap = try host(view, size: size)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
}

/// Bounds, in points, of everything drawn over a black background.
@MainActor
private func paintedBounds<V: View>(of view: V, size: CGSize) throws -> CGRect {
    let bitmap = try host(view.background(Color.black), size: size)
    let scale = CGFloat(bitmap.pixelsWide) / size.width
    var minX = Int.max, maxX = -1
    for y in 0 ..< bitmap.pixelsHigh {
        for x in 0 ..< bitmap.pixelsWide {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if color.redComponent + color.greenComponent + color.blueComponent > 0.06 {
                minX = min(minX, x); maxX = max(maxX, x)
            }
        }
    }
    try #require(maxX >= minX, "Nothing was drawn")
    return CGRect(x: CGFloat(minX) / scale, y: 0, width: CGFloat(maxX - minX + 1) / scale, height: size.height)
}

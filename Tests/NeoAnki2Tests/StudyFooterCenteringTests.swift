import AppKit
import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiTestSupport
import SwiftUI
import Testing
@testable import NeoAnki2

// The Mac Show Answer button sits vertically centered in its footer panel:
// the gap from the footer's divider to the button equals the gap from the
// button to the window's bottom edge. This renders the real StudyView
// offscreen (nothing opens a window) and measures painted pixels, so it
// covers the button chrome and any footer content, not only padding values.
// Set NEOANKI_STUDY_FOOTER_IMAGES to a folder to also write the rendering.

@Test @MainActor func macShowAnswerIsVerticallyCenteredInTheFooter() async throws {
    let directory = TestTemporaryDirectory.url
        .appendingPathComponent("neoanki2-footer-center-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let media = try MediaStore(rootDirectory: directory)
    let store = try ItemStore(databaseURL: directory.appendingPathComponent("test.sqlite"), mediaStore: media)
    try await store.bootstrap()
    _ = try await store.createItem(Item(itemTypeID: BuiltInItemTypes.basicID, fields: [
        .init(fieldID: BuiltInItemTypes.frontFieldID, value: .text("Яка адреса виділеного будинку?")),
        .init(fieldID: BuiltInItemTypes.backFieldID, value: .text("вул. Олександра Олеся")),
    ]))
    let study = StudyModel(store: store)
    let items = ItemBrowserFeatureModel(store: store, mediaStore: media)
    let decks = DeckListFeatureModel(store: store)

    let size = CGSize(width: 960, height: 600)
    let view = StudyView(
        model: study, itemsModel: items, decksModel: decks, scope: .allDecks, mediaStore: media,
        endSessionTrigger: .constant(false), isEditingCard: .constant(false),
        prepareExtraStudy: { _ in {} }, onEndSession: {}
    )
    .frame(width: size.width, height: size.height)
    .environment(\.colorScheme, .dark)
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame = CGRect(origin: .zero, size: size)
    // Observable readiness: the card is on screen and nothing is loading.
    for _ in 0 ..< 500 where study.isLoading || study.currentCard == nil {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(study.currentCard != nil && !study.isLoading, "The card never appeared")
    for _ in 0 ..< 20 {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    }
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    if let path = ProcessInfo.processInfo.environment["NEOANKI_STUDY_FOOTER_IMAGES"] {
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: path).appendingPathComponent("mac-show-answer.png"))
    }

    let geometry = try FooterPixels(bitmap: bitmap, pointWidth: size.width)
    // The divider is at most a pixel or two; allow one point of rounding.
    #expect(abs(geometry.gapAbove - geometry.gapBelow) <= 1,
            "above \(geometry.gapAbove) pt, below \(geometry.gapBelow) pt")
    #expect(geometry.buttonHeight >= 20, "button \(geometry.buttonHeight) pt")
}

/// The accent-filled Show Answer button and the footer divider above it,
/// found on the window's vertical center line (rows are top-down).
private struct FooterPixels {
    let gapAbove: CGFloat
    let gapBelow: CGFloat
    let buttonHeight: CGFloat

    init(bitmap: NSBitmapImageRep, pointWidth: CGFloat) throws {
        let scale = CGFloat(bitmap.pixelsWide) / pointWidth
        let height = bitmap.pixelsHigh
        let center = bitmap.pixelsWide / 2
        func rgb(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat) {
            let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
            return (color?.redComponent ?? 0, color?.greenComponent ?? 0, color?.blueComponent ?? 0)
        }
        // Any accent pixel near the center line: the label's white text
        // covers the exact center, so sample the row across the button.
        let span = Int(150 * scale)
        func isAccent(_ y: Int) -> Bool {
            stride(from: center - span, through: center + span, by: 2).contains { x in
                let (r, g, b) = rgb(x, y)
                return b > 0.5 && b - r > 0.25 && b - g > 0.1
            }
        }
        // The lowest accent run is the footer's button.
        let buttonBottom = try #require((0 ..< height).reversed().first(where: isAccent), "No accent button")
        var buttonTop = buttonBottom
        while buttonTop > 0, isAccent(buttonTop - 1) { buttonTop -= 1 }
        // The divider: the first row above the button whose color at a column
        // clear of the button differs from the panel's color just above it.
        let column = max(2, center - Int(220 * scale))
        let panel = rgb(column, buttonTop - 1)
        func differs(_ y: Int) -> Bool {
            let (r, g, b) = rgb(column, y)
            return abs(r - panel.0) + abs(g - panel.1) + abs(b - panel.2) > 0.03
        }
        let dividerRow = try #require((0 ..< buttonTop).reversed().first(where: differs), "No footer divider")
        gapAbove = CGFloat(buttonTop - dividerRow - 1) / scale
        gapBelow = CGFloat(height - buttonBottom - 1) / scale
        buttonHeight = CGFloat(buttonBottom - buttonTop + 1) / scale
    }
}

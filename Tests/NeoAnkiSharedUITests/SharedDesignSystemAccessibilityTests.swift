import AppKit
import Foundation
import SwiftUI
import Testing
@testable import NeoAnkiSharedUI

/// Headless checks behind the contrast and hit-region audits the platform
/// accessibility inspectors ran in the retired UI tests. Every foreground and
/// fill pair the shared views draw is resolved through SwiftUI for each
/// appearance and contrast setting, composited onto the system backgrounds it
/// appears over, and held to WCAG AA for text (4.5:1).
@MainActor
struct SharedDesignSystemAccessibilityTests {
    /// An opaque sRGB color, gamma encoded.
    private struct RGB: CustomStringConvertible {
        var red: Double, green: Double, blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }
        init(hex: Int) {
            self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
        }

        var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        func contrast(with other: RGB) -> Double {
            let (a, b) = (luminance, other.luminance)
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        var description: String { String(format: "rgb(%.3f, %.3f, %.3f)", red, green, blue) }
    }

    /// A resolved, possibly translucent color.
    private struct Resolved {
        var rgb: RGB
        var opacity: Double

        /// Source-over compositing in sRGB, as the renderer draws a translucent fill.
        func over(_ background: RGB) -> RGB {
            RGB(rgb.red * opacity + background.red * (1 - opacity),
                rgb.green * opacity + background.green * (1 - opacity),
                rgb.blue * opacity + background.blue * (1 - opacity))
        }
    }

    private struct Appearance: CustomStringConvertible {
        let scheme: ColorScheme
        let contrast: ColorSchemeContrast
        /// iOS system backgrounds in this appearance: plain, grouped, and the
        /// elevated levels sheets and cells use (UIKit's documented sRGB values).
        let backgrounds: [RGB]

        var description: String { "\(scheme) \(contrast)" }
    }

    private static let appearances: [Appearance] = [
        Appearance(scheme: .light, contrast: .standard,
                   backgrounds: [RGB(hex: 0xFFFFFF), RGB(hex: 0xF2F2F7), RGB(hex: 0xE5E5EA)]),
        Appearance(scheme: .light, contrast: .increased,
                   backgrounds: [RGB(hex: 0xFFFFFF), RGB(hex: 0xEBEBF0), RGB(hex: 0xE5E5EA)]),
        Appearance(scheme: .dark, contrast: .standard,
                   backgrounds: [RGB(hex: 0x000000), RGB(hex: 0x1C1C1E), RGB(hex: 0x2C2C2E)]),
        Appearance(scheme: .dark, contrast: .increased,
                   backgrounds: [RGB(hex: 0x000000), RGB(hex: 0x242426), RGB(hex: 0x363638)]),
    ]

    /// One value of the iOS app's AccentColor asset and the appearance it
    /// serves. The test process has no app asset catalog, so `Color.accentColor`
    /// would resolve to this Mac's system accent instead.
    private struct AccentEntry {
        let isDark: Bool
        let isHighContrast: Bool
        let rgb: RGB

        func serves(_ appearance: Appearance) -> Bool {
            isDark == (appearance.scheme == .dark) && isHighContrast == (appearance.contrast == .increased)
        }
    }

    private static func iOSAccentEntries() throws -> [AccentEntry] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Platforms/iOS/Assets.xcassets/AccentColor.colorset/Contents.json")
        struct Asset: Decodable {
            struct Variant: Decodable { let appearance: String; let value: String }
            struct Entry: Decodable { let appearances: [Variant]?; let color: Value }
            struct Value: Decodable { let components: [String: String] }
            let colors: [Entry]
        }
        let asset = try JSONDecoder().decode(Asset.self, from: Data(contentsOf: url))
        struct MissingComponent: Error {}
        return try asset.colors.map { entry in
            func component(_ name: String) throws -> Double {
                guard let value = entry.color.components[name].flatMap(Double.init) else { throw MissingComponent() }
                return value
            }
            let variants = entry.appearances ?? []
            return AccentEntry(
                isDark: variants.contains { $0.appearance == "luminosity" && $0.value == "dark" },
                isHighContrast: variants.contains { $0.appearance == "contrast" && $0.value == "high" },
                rgb: RGB(try component("red"), try component("green"), try component("blue")))
        }
    }

    private static func iOSAccentColors() throws -> [RGB] { try iOSAccentEntries().map(\.rgb) }

    private func resolve(_ color: Color, _ appearance: Appearance) -> Resolved {
        var environment = EnvironmentValues()
        environment.colorScheme = appearance.scheme
        let resolved = color.resolve(in: environment)
        return Resolved(rgb: RGB(Double(resolved.red), Double(resolved.green), Double(resolved.blue)),
                        opacity: Double(resolved.opacity))
    }

    /// The lowest contrast of `pair` over every background of `appearance`.
    /// A translucent fill tinted with the accent is also tried with each iOS
    /// accent color, since that is what the app resolves.
    private func minimumContrast(_ pair: SharedDesignSystem.TextOnFill, _ appearance: Appearance,
                                 accents: [RGB] = []) -> Double {
        let foreground = resolve(pair.foreground, appearance)
        let fill = resolve(pair.fill, appearance)
        let fills = [fill] + (fill.opacity < 1 ? accents.map { Resolved(rgb: $0, opacity: fill.opacity) } : [])
        var lowest = Double.infinity
        for background in appearance.backgrounds {
            for fill in fills {
                let surface = fill.over(background)
                lowest = min(lowest, foreground.over(surface).contrast(with: surface))
            }
        }
        return lowest
    }

    @Test func mobileTintTextMeetsAAOnEverySystemBackground() {
        for appearance in Self.appearances {
            let tint = resolve(SharedDesignSystem.mobileTint(for: appearance.scheme), appearance)
            #expect(tint.opacity == 1)
            for background in appearance.backgrounds {
                let ratio = tint.rgb.contrast(with: background)
                #expect(ratio >= 4.5, "Mobile tint \(tint.rgb) on \(background) in \(appearance): \(ratio)")
            }
        }
    }

    /// The asset is the window tint: UIKit alerts, confirmation dialogs, and
    /// any `Color.accentColor` the root `.tint` does not reach draw text in it.
    /// Each appearance must have its own value that meets AA as text.
    @Test func appAccentTextMeetsAAOnEverySystemBackground() throws {
        let entries = try Self.iOSAccentEntries()
        for appearance in Self.appearances {
            let matches = entries.filter { $0.serves(appearance) }
            #expect(matches.count == 1, "AccentColor has exactly one value for \(appearance)")
            guard let accent = matches.first else { continue }
            for background in appearance.backgrounds {
                let ratio = accent.rgb.contrast(with: background)
                #expect(ratio >= 4.5, "Accent \(accent.rgb) as text on \(background) in \(appearance): \(ratio)")
            }
        }
    }

    @Test func whiteLabelsMeetAAOnFilledPrimaryActions() {
        for appearance in Self.appearances {
            let pair = SharedDesignSystem.TextOnFill(foreground: .white, fill: SharedDesignSystem.mobilePrimaryActionFill)
            let ratio = minimumContrast(pair, appearance)
            #expect(ratio >= 4.5, "Primary action in \(appearance): \(ratio)")
        }
    }

    @Test func wordCaptureActionMeetsAAWhenEnabledAndDisabled() {
        for appearance in Self.appearances {
            for isEnabled in [true, false] {
                let ratio = minimumContrast(SharedDesignSystem.captureActionColors(isEnabled: isEnabled), appearance)
                #expect(ratio >= 4.5, "Capture action enabled=\(isEnabled) in \(appearance): \(ratio)")
            }
        }
    }

    @Test func cardSetupEmptyHoleMeetsAAAndInvertsForIncreasedContrast() throws {
        let accents = try Self.iOSAccentColors()
        #expect(accents.count == 4, "AccentColor keeps standard and high-contrast values for light and dark")
        for appearance in Self.appearances {
            let pair = SharedDesignSystem.emptyHoleColors(colorScheme: appearance.scheme, contrast: appearance.contrast)
            let ratio = minimumContrast(pair, appearance, accents: accents)
            #expect(ratio >= 4.5, "Empty hole in \(appearance): \(ratio)")
            if appearance.contrast == .increased {
                // Solid black and white: the maximum ratio, independent of the backdrop.
                #expect(ratio >= 20, "Increased contrast empty hole in \(appearance): \(ratio)")
            }
        }
    }

    @Test func sharedTouchTargetTokensMeetTheMinimum() {
        #expect(SharedDesignSystem.minimumTouchTarget >= 44)
        #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget >= 44)
        #expect(CardSetupEditorLayoutMetrics.minimumTouchTarget == SharedDesignSystem.minimumTouchTarget)
    }

    /// Lays out the modifier headlessly (no window) and measures the region it reserves.
    @Test func touchTargetModifierReservesTheMinimumForTinyControls() {
        for content in [AnyView(Image(systemName: "plus")), AnyView(Text("A").font(.caption2)), AnyView(Color.clear.frame(width: 1, height: 1))] {
            let host = NSHostingView(rootView: content.neoAnkiTouchTarget())
            let size = host.fittingSize
            #expect(size.width >= 44 && size.height >= 44, "Touch target measured \(size)")
        }
    }
}

// swift-tools-version: 6.0
import PackageDescription

/// Build switches for the vendored ICU: the common library only, statically linked, renamed with a
/// suffix of its own, data linked in (never read from files), UTF-8 `char *`, no legacy converters.
let icuSettings: [(String, String)] = [
    ("U_COMMON_IMPLEMENTATION", "1"), ("U_STATIC_IMPLEMENTATION", "1"), ("U_LIB_SUFFIX_C_NAME", "_neoanki"),
    ("UCONFIG_NO_FILE_IO", "1"), ("U_CHARSET_IS_UTF8", "1"), ("UCONFIG_NO_LEGACY_CONVERSION", "1"),
    ("U_USING_ICU_NAMESPACE", "0"),
]

let package = Package(
    name: "NeoAnki2",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .executable(name: "NeoAnki2", targets: ["NeoAnki2"]),
        .library(name: "NeoAnkiFeatures", targets: ["NeoAnkiFeatures"]),
        .library(name: "NeoAnkiMobile", targets: ["NeoAnkiMobile"]),
        .library(name: "NeoAnkiAPI", targets: ["NeoAnkiAPI"]),
        .library(name: "NeoAnkiApplication", targets: ["NeoAnkiApplication"]),
        // Linked by the iOS widget extension, which must not link the library.
        .library(name: "NeoAnkiWidgetContract", targets: ["NeoAnkiWidgetContract"]),
        .library(name: "NeoAnkiSharedUI", targets: ["NeoAnkiSharedUI"]),
        .library(name: "NeoAnkiCloudSync", targets: ["NeoAnkiCloudSync"]),
        .library(name: "NeoAnkiVocabularyKit", targets: ["NeoAnkiVocabularyKit"]),
        .library(name: "NeoAnkiReading", targets: ["NeoAnkiReading"]),
        .library(name: "NeoAnkiTimedMedia", targets: ["NeoAnkiTimedMedia"]),
        .library(name: "NeoAnkiVocabularyCLI", targets: ["NeoAnkiVocabularyCLI"]),
        .executable(name: "neoanki-vocab", targets: ["neoanki-vocab"]),
        .executable(
            name: "neoanki-api-reference",
            targets: ["NeoAnkiAPIReferenceGenerator"]
        ),
        .executable(
            name: "neoanki-template-migrator",
            targets: ["NeoAnkiTemplateMigrator"]
        ),
        .executable(name: "neoanki-poem-repair", targets: ["NeoAnkiPoemRepair"]),
        .library(
            name: "NeoAnkiTemplateMigration",
            targets: ["NeoAnkiTemplateMigration"]
        ),
        .library(name: "PoemDeckBuilder", targets: ["PoemDeckBuilder"]),
        .library(name: "ProseDeckBuilder", targets: ["ProseDeckBuilder"]),
    ],
    dependencies: [
        .package(path: "NeoAnkiCore"),
    ],
    targets: [
        .target(name: "NeoAnkiTextEditing", dependencies: [.product(name: "NeoAnkiCore", package: "NeoAnkiCore")]),
        // AppKit and UIKit image, video, and text-metric adapters that SharedUI composes.
        .target(
            name: "NeoAnkiPlatformViews",
            dependencies: ["NeoAnkiTextEditing", .product(name: "NeoAnkiCore", package: "NeoAnkiCore")],
            path: "Sources/NeoAnkiPlatformViews"
        ),
        .testTarget(
            name: "NeoAnkiTextEditingTests",
            dependencies: ["NeoAnkiTextEditing", .product(name: "NeoAnkiCore", package: "NeoAnkiCore")]
        ),
        .target(
            name: "NeoAnkiFeatures",
            dependencies: [
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                "NeoAnkiApplication",
                "NeoAnkiVocabularyKit",
            ],
            path: "Sources/NeoAnkiFeatures"
        ),
        .target(
            name: "NeoAnkiMobile",
            dependencies: [
                "NeoAnkiTextEditing",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                "NeoAnkiApplication",
                "NeoAnkiFeatures",
                "NeoAnkiSharedUI",
                "NeoAnkiVocabularyKit",
                "PoemDeckBuilder",
            ],
            path: "Sources/NeoAnkiIOS"
        ),
        .executableTarget(
            name: "NeoAnki2",
            dependencies: [
                "NeoAnkiTextEditing",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                "NeoAnkiApplication",
                "NeoAnkiFeatures",
                "NeoAnkiSharedUI",
                "NeoAnkiPlatformViews",
                "NeoAnkiCloudSync",
                "NeoAnkiAPI",
                "NeoAnkiVocabularyKit",
            ],
            path: "Sources/NeoAnki2"
        ),
        .target(
            name: "NeoAnkiApplication",
            dependencies: [
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                "NeoAnkiWidgetContract",
            ],
            path: "Sources/NeoAnkiApplication"
        ),
        // Foundation-only values shared by the iOS app and its widget extension.
        .target(name: "NeoAnkiWidgetContract", path: "Sources/NeoAnkiWidgetContract"),
        .target(
            name: "NeoAnkiSharedUI",
            dependencies: [
                "NeoAnkiTextEditing",
                "NeoAnkiPlatformViews",
                "PoemDeckBuilder",
                "ProseDeckBuilder",
                "NeoAnkiApplication",
                "NeoAnkiFeatures",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Sources/NeoAnkiSharedUI"
        ),
        .target(
            name: "NeoAnkiCloudSync",
            dependencies: [
                "NeoAnkiApplication",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Sources/NeoAnkiCloudSync",
            linkerSettings: [
                .linkedFramework("Security", .when(platforms: [.macOS])),
            ]
        ),
        .target(
            name: "NeoAnkiAPI",
            dependencies: [
                "NeoAnkiApplication",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                "NeoAnkiReading",
                "NeoAnkiTimedMedia",
                "NeoAnkiVocabularyKit",
            ],
            path: "Sources/NeoAnkiAPI",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security"),
            ]
        ),
        .target(
            name: "NeoAnkiVocabularyKit",
            dependencies: [.product(name: "NeoAnkiCore", package: "NeoAnkiCore")],
            path: "Sources/NeoAnkiVocabularyKit",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        // ICU 78.3's common library and break iterator data (Sources/CNeoAnkiICU/README.md),
        // whose word and sentence boundaries match Chrome's Intl.Segmenter. Symbols are renamed.
        .target(
            name: "CNeoAnkiICU",
            path: "Sources/CNeoAnkiICU",
            exclude: ["data", "icu/LICENSE", "README.md"],
            cSettings: icuSettings.map { .define($0.0, to: $0.1) } + [.headerSearchPath("icu/common")],
            cxxSettings: icuSettings.map { .define($0.0, to: $0.1) } + [.headerSearchPath("icu/common")]
        ),
        // Reading Mode language analysis and lookup: pure, deterministic, no UI.
        .target(
            name: "NeoAnkiReading",
            dependencies: [
                "CNeoAnkiICU",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Sources/NeoAnkiReading"
        ),
        // Timed text for mining from videos and recordings: caption parsing and phrase planning.
        .target(name: "NeoAnkiTimedMedia", path: "Sources/NeoAnkiTimedMedia"),
        .testTarget(
            name: "NeoAnkiTimedMediaTests",
            dependencies: ["NeoAnkiTimedMedia"],
            path: "Tests/NeoAnkiTimedMediaTests",
            exclude: ["Fixtures"]
        ),
        .target(
            name: "NeoAnkiVocabularyCLI",
            dependencies: ["NeoAnkiVocabularyKit"],
            path: "Sources/NeoAnkiVocabularyCLI"
        ),
        .executableTarget(
            name: "neoanki-vocab",
            dependencies: ["NeoAnkiVocabularyCLI"],
            path: "Sources/neoanki-vocab"
        ),
        .executableTarget(
            name: "NeoAnkiAPIReferenceGenerator",
            dependencies: ["NeoAnkiAPI"],
            path: "Tools/NeoAnkiAPIReferenceGenerator"
        ),
        // Isolated headless browser-test server; never opens the user's library.
        .executableTarget(
            name: "neoanki-chrome-fixture",
            dependencies: [
                "NeoAnkiAPI", "NeoAnkiApplication", "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Tools/ChromeCompanionFixture"
        ),
        .target(
            name: "NeoAnkiTemplateMigration",
            dependencies: [.product(name: "NeoAnkiCore", package: "NeoAnkiCore")],
            path: "Sources/NeoAnkiTemplateMigration",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "NeoAnkiTemplateMigrator",
            dependencies: ["NeoAnkiTemplateMigration"],
            path: "Tools/NeoAnkiTemplateMigrator"
        ),
        .executableTarget(
            name: "NeoAnkiPoemRepair",
            dependencies: ["NeoAnkiAPI", "PoemDeckBuilder", .product(name: "NeoAnkiCore", package: "NeoAnkiCore")],
            path: "Tools/NeoAnkiPoemRepair"
        ),
        .target(
            name: "PoemDeckBuilder",
            dependencies: [
                "NeoAnkiTextEditing",
                "NeoAnkiApplication",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Sources/PoemDeckBuilder"
        ),
        .target(
            name: "ProseDeckBuilder",
            dependencies: [
                "NeoAnkiTextEditing",
                "NeoAnkiApplication",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Sources/ProseDeckBuilder"
        ),
        .testTarget(
            name: "NeoAnkiFeaturesTests",
            dependencies: [
                "NeoAnkiFeatures",
                "NeoAnkiApplication",
                "NeoAnkiCloudSync",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiFeaturesTests"
        ),
        .testTarget(
            name: "NeoAnkiApplicationTests",
            dependencies: [
                "NeoAnkiApplication",
                "NeoAnkiWidgetContract",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiApplicationTests"
        ),
        .testTarget(
            name: "NeoAnkiCloudSyncTests",
            dependencies: [
                "NeoAnkiCloudSync",
                "NeoAnkiApplication",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiCloudSyncTests"
        ),
        .testTarget(
            name: "NeoAnkiSharedUITests",
            dependencies: [
                "NeoAnkiSharedUI",
                "NeoAnkiApplication",
                "NeoAnkiFeatures",
                "PoemDeckBuilder",
                "ProseDeckBuilder",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiSharedUITests",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Headless iPhone and iPad journeys over the iOS shell library; no app host or Simulator.
        .testTarget(
            name: "NeoAnkiMobileTests",
            dependencies: [
                "NeoAnkiMobile",
                "NeoAnkiSharedUI",
                "NeoAnkiFeatures",
                "NeoAnkiApplication",
                "NeoAnkiTextEditing",
                "NeoAnkiVocabularyKit",
                "PoemDeckBuilder",
                "ProseDeckBuilder",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiMobileTests"
        ),
        .testTarget(
            name: "NeoAnkiTemplateMigrationTests",
            dependencies: [
                "NeoAnkiTemplateMigration",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiTemplateMigrationTests",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "NeoAnki2Tests",
            dependencies: [
                "NeoAnki2",
                "NeoAnkiAPI",
                "NeoAnkiApplication",
                "NeoAnkiFeatures",
                "NeoAnkiSharedUI",
                "NeoAnkiPlatformViews",
                "NeoAnkiTextEditing",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
                "NeoAnkiVocabularyKit",
                "PoemDeckBuilder",
                "ProseDeckBuilder",
            ],
            path: "Tests/NeoAnki2Tests",
            // Read by path from the source tree, as the import journeys do.
            exclude: ["Fixtures"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(
            name: "NeoAnkiAPITests",
            dependencies: [
                "NeoAnkiAPI",
                "NeoAnkiApplication",
                "NeoAnkiReading",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiAPITests"
        ),
        .testTarget(
            name: "PoemDeckBuilderTests",
            dependencies: [
                "PoemDeckBuilder",
                "NeoAnkiApplication",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/PoemDeckBuilderTests"
        ),
        .testTarget(
            name: "ProseDeckBuilderTests",
            dependencies: [
                "ProseDeckBuilder",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/ProseDeckBuilderTests"
        ),
        .testTarget(
            name: "NeoAnkiVocabularyKitTests",
            dependencies: [
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiVocabularyKitTests"
        ),
        .testTarget(
            name: "NeoAnkiReadingTests",
            dependencies: [
                "NeoAnkiReading",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiCore", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiReadingTests",
            // Parity goldens (analysis and lookup) are read in place (#filePath), not bundled.
            exclude: ["Fixtures", "Lookup/Fixtures"]
        ),
        .testTarget(
            name: "NeoAnkiVocabularyCLITests",
            dependencies: [
                "NeoAnkiVocabularyCLI",
                "NeoAnkiVocabularyKit",
                .product(name: "NeoAnkiTestSupport", package: "NeoAnkiCore"),
            ],
            path: "Tests/NeoAnkiVocabularyCLITests"
        ),
    ],
    cxxLanguageStandard: .cxx17
)

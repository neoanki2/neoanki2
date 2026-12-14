#!/usr/bin/env swift

import Foundation

struct Manifest: Decodable {
    let schemaVersion: Int
    let requiredScreenshotFeatureIDs: [String]
    let inventory: Inventory
    let features: [Feature]
}

struct Inventory: Decodable {
    let sourceRoots: [String]
    let fullyMappedSourceRoots: [String]
    let sourceMarkers: [String]
    let testRoots: [String]
    let testMarkers: [String]
    let excludedFiles: [String]
}

struct Feature: Decodable {
    let id: String
    let name: String
    let article: String
    let sources: [String]
    let tests: [String]
    let screenshot: String?
}

struct ClaimsRegistry: Decodable {
    struct Evidence: Decodable {
        let article: String
        let source: String
    }

    struct ArticleAssertion: Decodable {
        let article: String
        let contains: [String]
    }

    struct HistoryClaim: Decodable {
        let article: String
        let source: String
        let reviewLogRetention: String
    }

    let schemaVersion: Int
    let media: Evidence
    let itemImport: Evidence
    let portableDeck: Evidence
    let scheduling: Evidence
    let dailyNewCards: Evidence
    let scheduler: Evidence
    let appData: Evidence
    let history: HistoryClaim
    let compatibility: Evidence
    let articleAssertions: [ArticleAssertion]

    var evidence: [Evidence] {
        [
            media, itemImport, portableDeck, scheduling, dailyNewCards,
            scheduler, appData,
            Evidence(article: history.article, source: history.source),
            compatibility,
        ]
    }
}

struct ScreenshotManifest: Decodable {
    struct Entry: Decodable {
        let filename: String
        let width: Int
        let height: Int
        let sha256: String
        let scenario: String
        /// Identifiers the retired capture harness proved visible. Screenshots
        /// taken by hand have none.
        let expectedVisibleIdentifiers: [String]?
        /// Provenance of a screenshot promoted on its own; the manifest-level
        /// values apply to entries without them.
        let sourceSHA: String?
        let capturedAt: String?
    }

    let schemaVersion: Int
    let sourceSHA: String
    let capturedAt: String
    let appearance: String
    let screenshots: [Entry]
}

struct InfrastructureChangeReview: Decodable {
    let schemaVersion: Int
    let contentSHA256: String
    let files: [String]
    let reason: String
}

let fileManager = FileManager.default
let scriptURL = URL(fileURLWithPath: #filePath).standardizedFileURL
let root = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let docs = root.appendingPathComponent("docs", isDirectory: true)
let manifestURL = docs.appendingPathComponent("features.json")
let claimsURL = docs.appendingPathComponent("claims.json")
let infrastructureReviewURL = docs.appendingPathComponent("infrastructure-change-review.json")
let screenshotManifestURL = docs.appendingPathComponent("assets/screenshots/manifest.json")
let generatedURL = docs.appendingPathComponent("features.md")
let arguments = Set(CommandLine.arguments.dropFirst())
let writeGenerated = arguments.contains("--write")
// Image integrity (files, checksums, dimensions, provenance) is a gate.
// Screenshots are taken by hand, so freshness against application source is an
// advisory report: --check-screenshot-freshness prints warnings, never failures.
let checkScreenshotFreshness = arguments.contains("--check-screenshot-freshness")
let requireScreenshots = arguments.contains("--require-screenshots") || checkScreenshotFreshness
var failures: [String] = []
var warnings: [String] = []

func exists(_ relativePath: String, under base: URL = root) -> Bool {
    fileManager.fileExists(atPath: base.appendingPathComponent(relativePath).standardizedFileURL.path)
}

func hasTransparentWindowCorners(_ url: URL) -> Bool {
    let process = Process()
    process.currentDirectoryURL = root
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
        "python3", root.appendingPathComponent("Scripts/validate-doc-image.py").path,
        url.path,
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    } catch {
        return false
    }
}

func sha256Hex(_ data: Data) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = [
        "python3", "-c",
        "import hashlib,sys;print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())",
    ]
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
        input.fileHandleForWriting.write(data)
        try input.fileHandleForWriting.close()
        let digest = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: digest, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    } catch {
        return nil
    }
}

func fail(_ message: String) {
    failures.append(message)
}

func warn(_ message: String) {
    warnings.append(message)
}

if arguments.contains("--allow-headless-screenshot-deferral") {
    fail("Screenshot deferrals are not supported; capture and promote screenshots explicitly")
}
if exists("headless-screenshot-deferral.json", under: docs) {
    fail("docs/headless-screenshot-deferral.json is forbidden; stale screenshots cannot be deferred")
}

func exitWithFailuresIfNeeded() -> Never {
    for failure in failures {
        fputs("error: \(failure)\n", stderr)
    }
    exit(1)
}

func gitOutput(arguments: [String]) throws -> (status: Int32, data: Data) {
    let process = Process()
    process.currentDirectoryURL = root
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, data)
}

/// The digest an infrastructure change review records: each reviewed file's mode and blob ID at
/// the merge base and at HEAD, or `absent`. Blob IDs name exact contents, so unlike patch text
/// the digest is the same for every git version, diff configuration, and machine, and any later
/// edit to a reviewed file still changes it.
func infrastructureReviewDigest(baseRef: String, files: [String]) throws -> String? {
    let mergeBase = try gitOutput(arguments: ["merge-base", baseRef, "HEAD"])
    guard mergeBase.status == 0 else { return nil }
    let base = String(decoding: mergeBase.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    func entries(at revision: String) throws -> [String: String]? {
        let listing = try gitOutput(arguments: ["ls-tree", "-r", "-z", "--full-tree", revision, "--"] + files)
        guard listing.status == 0 else { return nil }
        var result: [String: String] = [:]
        for record in listing.data.split(separator: 0) {
            // "<mode> <type> <object>\t<path>"
            let line = String(decoding: record, as: UTF8.self)
            guard let tab = line.firstIndex(of: "\t") else { return nil }
            let fields = line[..<tab].split(separator: " ")
            guard fields.count == 3 else { return nil }
            result[String(line[line.index(after: tab)...])] = "\(fields[0]) \(fields[2])"
        }
        return result
    }
    guard let before = try entries(at: base), let after = try entries(at: "HEAD") else { return nil }
    let text = files.map { "\($0)\u{0}\(before[$0] ?? "absent")\u{0}\(after[$0] ?? "absent")\n" }.joined()
    return sha256Hex(Data(text.utf8))
}

// `--print-infrastructure-review-digest --base-ref REF` prints the digest for the files listed in
// docs/infrastructure-change-review.json, to record as its contentSHA256.
if arguments.contains("--print-infrastructure-review-digest") {
    guard let baseIndex = CommandLine.arguments.firstIndex(of: "--base-ref"),
          CommandLine.arguments.indices.contains(baseIndex + 1),
          let data = try? Data(contentsOf: infrastructureReviewURL),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let files = object["files"] as? [String],
          let digest = try? infrastructureReviewDigest(baseRef: CommandLine.arguments[baseIndex + 1], files: files)
    else {
        fputs("error: pass --base-ref REF and list the reviewed files in docs/infrastructure-change-review.json\n", stderr)
        exit(1)
    }
    print(digest)
    exit(0)
}

guard
    let data = try? Data(contentsOf: manifestURL),
    let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
else {
    fputs("Unable to decode docs/features.json\n", stderr)
    exit(1)
}

guard
    let claimsData = try? Data(contentsOf: claimsURL),
    let claims = try? JSONDecoder().decode(ClaimsRegistry.self, from: claimsData)
else {
    fputs("Unable to decode docs/claims.json\n", stderr)
    exit(1)
}

if manifest.schemaVersion != 1 {
    fail("Unsupported feature manifest schema version \(manifest.schemaVersion)")
}
if claims.schemaVersion != 1 {
    fail("Unsupported claims registry schema version \(claims.schemaVersion)")
}
for claim in claims.evidence {
    if !exists(claim.article, under: docs) {
        fail("Claim references missing article docs/\(claim.article)")
    }
    if !exists(claim.source) {
        fail("Claim references missing production source \(claim.source)")
    }
}
let historyBehaviorTest = root.appendingPathComponent(
    "NeoAnkiCore/Tests/NeoAnkiFlowTests/RevertReviewFlowTests.swift"
)
if claims.history.reviewLogRetention != "survives-item-and-card-deletion"
    || (try? String(contentsOf: historyBehaviorTest, encoding: .utf8))?
        .contains("deletingCardDoesNotDeleteReviewHistory") != true {
    fail("Review-log retention claim is not backed by its production behavior test")
}
for assertion in claims.articleAssertions {
    let articleURL = docs.appendingPathComponent(assertion.article)
    guard let article = try? String(contentsOf: articleURL, encoding: .utf8) else {
        fail("Claim assertion references unreadable article docs/\(assertion.article)")
        continue
    }
    for expectedText in assertion.contains where !article.contains(expectedText) {
        fail(
            "High-risk prose in docs/\(assertion.article) is missing registry text: \(expectedText)"
        )
    }
}

var identifiers = Set<String>()
for feature in manifest.features {
    if feature.id.range(of: #"^[a-z0-9]+(?:-[a-z0-9]+)*$"#, options: .regularExpression) == nil {
        fail("Feature ID '\(feature.id)' is not lowercase kebab-case")
    }
    if !identifiers.insert(feature.id).inserted {
        fail("Duplicate feature ID '\(feature.id)'")
    }
    if !exists(feature.article, under: docs) {
        fail("Feature '\(feature.id)' references missing article docs/\(feature.article)")
    }
    for path in feature.sources + feature.tests where !exists(path) {
        fail("Feature '\(feature.id)' references missing file \(path)")
    }
    if let screenshot = feature.screenshot, requireScreenshots, !exists(screenshot, under: docs) {
        fail("Feature '\(feature.id)' references missing screenshot docs/\(screenshot)")
    }
}

let requiredScreenshotFeatureIDs = Set(manifest.requiredScreenshotFeatureIDs)
if requiredScreenshotFeatureIDs.count != manifest.requiredScreenshotFeatureIDs.count
    || manifest.requiredScreenshotFeatureIDs != manifest.requiredScreenshotFeatureIDs.sorted() {
    fail("requiredScreenshotFeatureIDs must be unique and sorted")
}
let unknownScreenshotRequirements = requiredScreenshotFeatureIDs.subtracting(identifiers)
if !unknownScreenshotRequirements.isEmpty {
    fail(
        "Required screenshots reference unknown features: "
            + unknownScreenshotRequirements.sorted().joined(separator: ", ")
    )
}
for feature in manifest.features
    where requiredScreenshotFeatureIDs.contains(feature.id) && feature.screenshot == nil {
    fail("Feature '\(feature.id)' is required to provide a documentation screenshot")
}

if requireScreenshots {
    let screenshotStylesURL = docs.appendingPathComponent("assets/css/site.css")
    guard let screenshotStyles = try? String(contentsOf: screenshotStylesURL, encoding: .utf8)
    else {
        fail("Could not read documentation screenshot presentation styles")
        exitWithFailuresIfNeeded()
    }
    func screenshotPixelCap(named name: String) -> Int? {
        let escapedName = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"--"# + escapedName + #"\s*:\s*([0-9]+)px\s*;"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: screenshotStyles,
                  range: NSRange(screenshotStyles.startIndex..., in: screenshotStyles)
              ),
              let range = Range(match.range(at: 1), in: screenshotStyles) else {
            return nil
        }
        return Int(screenshotStyles[range])
    }
    let screenshotDensityCaps = [
        (name: "documentation-screenshot-2x-max-width", density: 2),
        (name: "documentation-screenshot-3x-max-width", density: 3),
    ]
    let resolvedScreenshotDensityCaps = screenshotDensityCaps.compactMap { cap in
        screenshotPixelCap(named: cap.name).map { (width: $0, density: cap.density) }
    }
    if resolvedScreenshotDensityCaps.count != screenshotDensityCaps.count
        || !screenshotStyles.contains("@media (min-resolution: 2dppx)")
        || !screenshotStyles.contains("@media (min-resolution: 3dppx)")
        || !screenshotStyles.contains(#"a[href*="assets/screenshots/"] > img"#) {
        fail("Documentation screenshots must define enforced 2x and 3x display caps")
    }
    guard
        let screenshotData = try? Data(contentsOf: screenshotManifestURL),
        let screenshotManifest = try? JSONDecoder().decode(
            ScreenshotManifest.self,
            from: screenshotData
        )
    else {
        fail("Missing or invalid docs/assets/screenshots/manifest.json")
        exitWithFailuresIfNeeded()
    }
    if screenshotManifest.schemaVersion != 1 {
        fail("Unsupported screenshot manifest schema version \(screenshotManifest.schemaVersion)")
    }
    if screenshotManifest.appearance != "dark" {
        fail("Documentation screenshots must use dark appearance")
    }
    // Each entry's provenance is its own sourceSHA/capturedAt, or the
    // manifest's when it has none (screenshots promoted as one set).
    func validateProvenance(sourceSHA: String, capturedAt: String, label: String) {
        if sourceSHA.range(of: #"^[0-9a-f]{40}$"#, options: .regularExpression) == nil {
            fail("\(label) sourceSHA must be a 40-character lowercase Git SHA")
            return
        }
        if ISO8601DateFormatter().date(from: capturedAt) == nil {
            fail("\(label) capturedAt must be an ISO-8601 timestamp")
        }
        do {
            let sourceRevision = try gitOutput(
                arguments: ["cat-file", "-e", sourceSHA + "^{commit}"]
            )
            if sourceRevision.status != 0 {
                fail("\(label) sourceSHA is not an available Git commit")
            }
        } catch {
            fail("Could not verify \(label) source revision")
        }
    }
    validateProvenance(
        sourceSHA: screenshotManifest.sourceSHA,
        capturedAt: screenshotManifest.capturedAt,
        label: "Screenshot manifest"
    )
    for entry in screenshotManifest.screenshots
        where entry.sourceSHA != nil || entry.capturedAt != nil {
        if let sourceSHA = entry.sourceSHA, let capturedAt = entry.capturedAt {
            validateProvenance(
                sourceSHA: sourceSHA,
                capturedAt: capturedAt,
                label: "Screenshot \(entry.filename)"
            )
        } else {
            fail("Screenshot \(entry.filename) must record both sourceSHA and capturedAt or neither")
        }
    }
    if checkScreenshotFreshness {
        // Advisory: report screenshots whose feature sources changed after the
        // revision they were taken from. Nothing recaptures them automatically.
        let screenshotSources = Dictionary(
            screenshotManifest.screenshots.map {
                ($0.filename, $0.sourceSHA ?? screenshotManifest.sourceSHA)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var changedPathsByRevision: [String: Set<String>] = [:]
        for feature in manifest.features {
            guard let screenshot = feature.screenshot,
                  let sourceSHA = screenshotSources[URL(fileURLWithPath: screenshot).lastPathComponent]
            else { continue }
            if changedPathsByRevision[sourceSHA] == nil {
                do {
                    let changedSinceCapture = try gitOutput(
                        arguments: ["diff", "--name-only", sourceSHA, "--"]
                    )
                    guard changedSinceCapture.status == 0 else {
                        warn("Could not compare screenshot evidence with source revision \(sourceSHA)")
                        changedPathsByRevision[sourceSHA] = []
                        continue
                    }
                    changedPathsByRevision[sourceSHA] = Set(
                        String(decoding: changedSinceCapture.data, as: UTF8.self)
                            .split(separator: "\n")
                            .map(String.init)
                    )
                } catch {
                    warn("Could not run git for screenshot freshness: \(error.localizedDescription)")
                    changedPathsByRevision[sourceSHA] = []
                    continue
                }
            }
            let changedEvidenceSources = changedPathsByRevision[sourceSHA, default: []]
                .intersection(feature.sources)
            if !changedEvidenceSources.isEmpty {
                warn(
                    "Screenshot docs/\(screenshot) for feature '\(feature.id)' may be stale; "
                        + "its source changed after capture: "
                        + changedEvidenceSources.sorted().joined(separator: ", ")
                )
            }
        }
    }
    let expectedFilenames = Set(
        manifest.features.compactMap(\.screenshot).map {
            URL(fileURLWithPath: $0).lastPathComponent
        }
    )
    let entriesByName = Dictionary(
        screenshotManifest.screenshots.map { ($0.filename, $0) },
        uniquingKeysWith: { first, _ in first }
    )
    if entriesByName.count != screenshotManifest.screenshots.count {
        fail("Screenshot manifest contains duplicate filenames")
    }
    if Set(entriesByName.keys) != expectedFilenames {
        fail("Screenshot manifest entries do not match feature screenshot coverage")
    }
    for entry in screenshotManifest.screenshots {
        let screenshotURL = docs
            .appendingPathComponent("assets/screenshots")
            .appendingPathComponent(entry.filename)
        guard let png = try? Data(contentsOf: screenshotURL), png.count >= 24,
              Array(png.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10] else {
            fail("Screenshot \(entry.filename) is missing or is not a PNG")
            continue
        }
        func pngInteger(at offset: Int) -> Int {
            png[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        if entry.width != pngInteger(at: 16) || entry.height != pngInteger(at: 20)
            || entry.width < 1_024 || entry.height < 674 {
            fail("Screenshot \(entry.filename) dimensions do not match its manifest")
        }
        for cap in resolvedScreenshotDensityCaps
            where entry.width < cap.width * cap.density {
            fail(
                "Screenshot \(entry.filename) is too narrow for the \(cap.density)x "
                    + "display cap (\(entry.width)px source for \(cap.width)px CSS)"
            )
        }
        if entry.sha256 != sha256Hex(png) {
            fail("Screenshot \(entry.filename) SHA-256 does not match its manifest")
        }
        if !hasTransparentWindowCorners(screenshotURL) {
            fail(
                "Screenshot \(entry.filename) must have transparent rounded window corners"
            )
        }
        if entry.scenario.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fail("Screenshot \(entry.filename) is missing its scenario")
        }
        if let identifiers = entry.expectedVisibleIdentifiers,
           identifiers.isEmpty
            || identifiers.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            fail("Screenshot \(entry.filename) lists empty expected visible identifiers")
        }
    }
}

let mappedSources = Set(manifest.features.flatMap(\.sources))
let mappedTests = Set(manifest.features.flatMap(\.tests))
let excludedInventoryFiles = Set(manifest.inventory.excludedFiles)

func inventoryFiles(under relativeRoot: String) -> [URL] {
    let directory = root.appendingPathComponent(relativeRoot, isDirectory: true)
    guard let enumerator = fileManager.enumerator(
        at: directory,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles]
    ) else {
        fail("Feature inventory root does not exist: \(relativeRoot)")
        return []
    }
    return (enumerator.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
}

for sourceRoot in manifest.inventory.sourceRoots {
    for file in inventoryFiles(under: sourceRoot) {
        let relativePath = file.path.replacingOccurrences(of: root.path + "/", with: "")
        guard !excludedInventoryFiles.contains(relativePath),
              let text = try? String(contentsOf: file, encoding: .utf8),
              manifest.inventory.sourceMarkers.contains(where: text.contains)
        else {
            continue
        }
        if !mappedSources.contains(relativePath) {
            fail("User-facing source is missing from docs/features.json: \(relativePath)")
        }
    }
}

for sourceRoot in manifest.inventory.fullyMappedSourceRoots {
    for file in inventoryFiles(under: sourceRoot) {
        let relativePath = file.path.replacingOccurrences(of: root.path + "/", with: "")
        if !excludedInventoryFiles.contains(relativePath), !mappedSources.contains(relativePath) {
            fail("Required core/CLI source is missing from docs/features.json: \(relativePath)")
        }
    }
}

for testRoot in manifest.inventory.testRoots {
    for file in inventoryFiles(under: testRoot) {
        let relativePath = file.path.replacingOccurrences(of: root.path + "/", with: "")
        guard !excludedInventoryFiles.contains(relativePath),
              let text = try? String(contentsOf: file, encoding: .utf8),
              manifest.inventory.testMarkers.contains(where: text.contains)
        else {
            continue
        }
        if !mappedTests.contains(relativePath) {
            fail("User-facing test is missing from docs/features.json: \(relativePath)")
        }
    }
}

func featureIndex(_ features: [Feature]) -> String {
    var output = """
    ---
    title: Feature index
    description: Coverage map from every NeoAnki2 feature to its guide, implementation, tests, and screenshot.
    audience: developer
    nav_order: 3
    permalink: /features/
    ---

    # Feature index

    Looking for an action rather than engineering evidence? Start with the
    [task index](../user/tasks/).

    This contributor-facing page is generated from [`features.json`](../features.json).
    Within its declared app-source and test inventory boundary, each detected
    user-facing file must map to a guide, implementation evidence, and behavioral
    tests. The documentation claims tests are explicitly excluded because they
    verify documentation rather than product behavior.

        Evidence links establish implementation and test ownership; they are not a
        conformance claim. In particular, the accessibility guide identifies which
        VoiceOver, text-size, contrast, and end-to-end checks still require manual testing.

    {% assign source_revision = site.data.build.commit_sha | default: site.documentation.revision %}

    | Feature | Guide | Implementation | Tests | Screenshot |
    | --- | --- | --- | --- | --- |
    """
    for feature in features.sorted(by: { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) {
        let article = feature.article.hasSuffix("/index.md")
            ? feature.article.replacingOccurrences(of: "/index.md", with: "/")
            : feature.article.replacingOccurrences(of: ".md", with: "/")
        let sourceLinks = feature.sources.map { "[`\($0.split(separator: "/").last!)`](https://github.com/neoanki2/neoanki2/blob/{{ source_revision }}/\($0))" }.joined(separator: "<br>")
        let testLinks = feature.tests.map { "[`\($0.split(separator: "/").last!)`](https://github.com/neoanki2/neoanki2/blob/{{ source_revision }}/\($0))" }.joined(separator: "<br>")
        let screenshot = feature.screenshot.map { "[View](../\($0))" } ?? "—"
        output += "\n| \(feature.name) | [Guide](../\(article)) | \(sourceLinks) | \(testLinks) | \(screenshot) |"
    }
    return output + "\n"
}

let expectedIndex = featureIndex(manifest.features)
if writeGenerated {
    do {
        try expectedIndex.write(to: generatedURL, atomically: true, encoding: .utf8)
    } catch {
        fail("Could not write docs/features.md: \(error.localizedDescription)")
    }
} else if (try? String(contentsOf: generatedURL, encoding: .utf8)) != expectedIndex {
    fail("docs/features.md is stale; run: swift Scripts/validate-docs.swift --write")
}

let enumerator = fileManager.enumerator(
    at: docs,
    includingPropertiesForKeys: [.isRegularFileKey],
    options: [.skipsHiddenFiles]
)
let markdownFiles = (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "md" }

func frontMatterValue(_ key: String, in text: String) -> String? {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.first == "---",
          let closingIndex = lines.dropFirst().firstIndex(where: { $0 == "---" }) else {
        return nil
    }
    let prefix = "\(key):"
    guard let line = lines[1..<closingIndex].first(where: { $0.hasPrefix(prefix) }) else {
        return nil
    }
    return line.dropFirst(prefix.count)
        .trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
}

func publishedRoute(for relativePath: String, text: String) -> String {
    if let permalink = frontMatterValue("permalink", in: text) {
        return permalink
    }
    let sourcePath = String(relativePath.dropLast(3))
    if sourcePath == "index" {
        return "/"
    }
    if sourcePath.hasSuffix("/index") {
        return "/\(sourcePath.dropLast(6))/"
    }
    return "/\(sourcePath)/"
}

let allowedAudiences = Set(["user", "api", "developer", "reference"])
let navigationURL = docs.appendingPathComponent("_data/navigation.yml")
let navigationText = (try? String(contentsOf: navigationURL, encoding: .utf8)) ?? ""
let hubPaths = [
    "user/index.md",
    "user/developer/index.md",
    "api/index.md",
    "reference/index.md",
]
let hubText = hubPaths.compactMap {
    try? String(contentsOf: docs.appendingPathComponent($0), encoding: .utf8)
}.joined(separator: "\n")

let repositoryLinkPattern = try! NSRegularExpression(
    pattern: #"https://github\.com/neoanki2/neoanki2/(?:blob|tree)/([A-Za-z0-9._-]+)/([^\s)#?]+)"#
)

for file in markdownFiles {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        fail("Could not read \(file.path)")
        continue
    }
    let relativePath = file.path.replacingOccurrences(of: docs.path + "/", with: "")
    if relativePath == "README.md" {
        continue
    }
    guard text.hasPrefix("---\n") else {
        fail("\(relativePath) is published without YAML front matter")
        continue
    }
    guard let audience = frontMatterValue("audience", in: text),
          allowedAudiences.contains(audience) else {
        fail("\(relativePath) must declare audience: user, api, developer, or reference")
        continue
    }

    let route = publishedRoute(for: relativePath, text: text)
    let archived = frontMatterValue("archived", in: text) == "true"
    let specialPage = relativePath == "404.md"
    let inNavigation = navigationText.contains("url: \(route)")
    let ownedByHub = hubText.contains("'\(route)'") || hubText.contains("\"\(route)\"")
    if !archived && !specialPage && !inNavigation && !ownedByHub {
        fail("\(relativePath) (\(route)) is not reachable from navigation or an owning hub")
    }

    let range = NSRange(text.startIndex..., in: text)
    for match in repositoryLinkPattern.matches(in: text, range: range) {
        guard let pathRange = Range(match.range(at: 2), in: text) else { continue }
        let path = String(text[pathRange]).removingPercentEncoding ?? String(text[pathRange])
        if !exists(path) {
            fail("\(relativePath) links to a missing path in this repository: \(path)")
        }
    }
}

let linkPattern = try! NSRegularExpression(pattern: #"(!?)\[[^\]]*\]\(([^)]+)\)"#)
for file in markdownFiles {
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        fail("Could not read \(file.path)")
        continue
    }
    let range = NSRange(text.startIndex..., in: text)
    for match in linkPattern.matches(in: text, range: range) {
        guard let targetRange = Range(match.range(at: 2), in: text) else { continue }
        let isImage = match.range(at: 1).length == 1
        var target = String(text[targetRange])
        if target.hasPrefix("#") {
            continue
        }
        target = target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? target
        target = target.removingPercentEncoding ?? target
        if target.isEmpty || target.hasPrefix("http://") || target.hasPrefix("https://")
            || target.hasPrefix("mailto:") || target.contains("{{") {
            continue
        }
        if !requireScreenshots && (isImage || target.contains("assets/screenshots/")) {
            continue
        }
        let candidate = file.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
        var valid = fileManager.fileExists(atPath: candidate.path)
        if !valid, target.hasSuffix("/") {
            valid = fileManager.fileExists(atPath: candidate.appendingPathComponent("index.md").path)
        }
        if !valid, target.hasSuffix(".html") {
            let markdownCandidate = candidate.deletingPathExtension().appendingPathExtension("md")
            valid = fileManager.fileExists(atPath: markdownCandidate.path)
        }
        if !valid {
            let outputDirectory = file.lastPathComponent == "index.md"
                ? file.deletingLastPathComponent()
                : file.deletingPathExtension()
            let outputCandidate = outputDirectory.appendingPathComponent(target).standardizedFileURL
            valid = fileManager.fileExists(atPath: outputCandidate.path)
                || fileManager.fileExists(atPath: outputCandidate.appendingPathComponent("index.md").path)
                || fileManager.fileExists(atPath: outputCandidate.path + ".md")
            if !valid, target.hasSuffix(".html") {
                valid = fileManager.fileExists(
                    atPath: outputCandidate.deletingPathExtension().appendingPathExtension("md").path
                )
            }
        }
        if !valid {
            let relativeFile = file.path.replacingOccurrences(of: docs.path + "/", with: "")
            fail("\(relativeFile) has a broken local link: \(target)")
        }
    }
}

if let baseIndex = CommandLine.arguments.firstIndex(of: "--base-ref"),
   CommandLine.arguments.indices.contains(baseIndex + 1) {
    let baseRef = CommandLine.arguments[baseIndex + 1]
    do {
        let changedResult = try gitOutput(
            arguments: ["diff", "--name-only", "\(baseRef)...HEAD"]
        )
        if changedResult.status == 0 {
            let changedData = changedResult.data
            let changed = Set(String(decoding: changedData, as: UTF8.self).split(separator: "\n").map(String.init))
            var reviewedInfrastructureFiles = Set<String>()
            if changed.contains("docs/infrastructure-change-review.json") {
                guard
                    let reviewData = try? Data(contentsOf: infrastructureReviewURL),
                    let review = try? JSONDecoder().decode(
                        InfrastructureChangeReview.self,
                        from: reviewData
                    )
                else {
                    fail("Missing or invalid docs/infrastructure-change-review.json")
                    exitWithFailuresIfNeeded()
                }
                if review.schemaVersion != 2 {
                    fail(
                        "Unsupported infrastructure change review schema version \(review.schemaVersion); "
                            + "version 2 records contentSHA256 from --print-infrastructure-review-digest"
                    )
                }
                let reviewFiles = Set(review.files)
                if reviewFiles.count != review.files.count || review.files != review.files.sorted() {
                    fail("Infrastructure change review files must be unique and sorted")
                }
                if review.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fail("Infrastructure change review must explain why user documentation is unchanged")
                }
                let mappedChangedSources = changed.intersection(mappedSources)
                if !reviewFiles.isSubset(of: mappedChangedSources) {
                    fail(
                        "Infrastructure change review may contain only changed, mapped source files"
                    )
                }
                if let digest = try infrastructureReviewDigest(baseRef: baseRef, files: review.files) {
                    if digest != review.contentSHA256 {
                        fail(
                            "Infrastructure change review hash is stale; review the mapped source diff again"
                        )
                    } else {
                        reviewedInfrastructureFiles = reviewFiles
                    }
                } else {
                    fail("Could not compute the reviewed infrastructure digest")
                }
            }
            let changedProductSources = changed.subtracting(reviewedInfrastructureFiles)
            for feature in manifest.features
                where !changedProductSources.isDisjoint(with: Set(feature.sources)) {
                let articlePath = "docs/\(feature.article)"
                if !changed.contains(articlePath) {
                    fail(
                        "Feature '\(feature.id)' changed without reviewing and updating "
                            + "\(articlePath). This is a good opportunity to make the "
                            + "relevant documentation slightly better."
                    )
                }
                if checkScreenshotFreshness, let screenshot = feature.screenshot {
                    if !changed.contains("docs/assets/screenshots/manifest.json") {
                        warn(
                            "Feature '\(feature.id)' changed without a newly promoted "
                                + "screenshot for docs/\(screenshot); check whether the "
                                + "picture still matches the app."
                        )
                    }
                }
            }
            for claim in claims.evidence where changed.contains(claim.source) {
                let articlePath = "docs/\(claim.article)"
                if !changed.contains("docs/claims.json") || !changed.contains(articlePath) {
                    fail(
                        "High-risk claims source \(claim.source) changed; update "
                            + "docs/claims.json and \(articlePath). This is a good "
                            + "opportunity to make the relevant documentation slightly better."
                    )
                }
            }
        } else {
            fail("Could not compare documentation against base ref \(baseRef)")
        }
    } catch {
        fail("Could not run git for documentation freshness: \(error.localizedDescription)")
    }
}

for warning in warnings {
    fputs("warning: \(warning)\n", stderr)
}
if failures.isEmpty {
    print("Documentation validation passed (\(manifest.features.count) features).")
} else {
    for failure in failures {
        fputs("error: \(failure)\n", stderr)
    }
    exit(1)
}

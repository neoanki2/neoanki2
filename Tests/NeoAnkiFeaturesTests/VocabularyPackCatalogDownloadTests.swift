import CryptoKit
import Foundation
import NeoAnkiTestSupport
import Testing
import zlib
@testable import NeoAnkiFeatures
import NeoAnkiVocabularyKit

// End-to-end catalog downloads against a URLProtocol stub that serves a tiny compiled pack.
// No request leaves the process: every test serves its own host and nothing else is answered.

/// Serves canned responses per host, so parallel tests cannot see each other's routes.
private final class CatalogStubProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case data(Data, status: Int = 200)
        case redirect(String)
        case failure(URLError.Code)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var routes: [String: [String: Response]] = [:]
    nonisolated(unsafe) private static var requests: [String: [URLRequest]] = [:]

    static func serve(_ host: String, _ table: [String: Response]) { lock.withLock { routes[host] = table } }
    static func requests(for host: String) -> [URLRequest] { lock.withLock { requests[host] ?? [] } }
    static func remove(_ host: String) { lock.withLock { routes[host] = nil; requests[host] = nil } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let host = url.host ?? ""
        let response = Self.lock.withLock { () -> Response? in
            Self.requests[host, default: []].append(request)
            return Self.routes[host]?[url.path]
        }
        switch response {
        case let .data(data, status):
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(data.count)"])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            // Several pieces exercise streaming to disk.
            var offset = 0
            while offset < data.count {
                let end = min(offset + 4_096, data.count)
                client?.urlProtocol(self, didLoad: data.subdata(in: offset ..< end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(location):
            let http = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": location])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: location)!), redirectResponse: http)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case nil:
            let http = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: [:])!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private func gzipped(_ data: Data) throws -> Data {
    var stream = z_stream()
    guard deflateInit2_(&stream, 6, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                        zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw CancellationError() }
    defer { deflateEnd(&stream) }
    var output = [UInt8](repeating: 0, count: Int(deflateBound(&stream, UInt(data.count))) + 64)
    var input = [UInt8](data)
    let status = input.withUnsafeMutableBufferPointer { inBuffer in
        output.withUnsafeMutableBufferPointer { outBuffer in
            stream.next_in = inBuffer.baseAddress
            stream.avail_in = uInt(inBuffer.count)
            stream.next_out = outBuffer.baseAddress
            stream.avail_out = uInt(outBuffer.count)
            return deflate(&stream, Z_FINISH)
        }
    }
    guard status == Z_STREAM_END else { throw CancellationError() }
    return Data(output[0 ..< Int(stream.total_out)])
}

private func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// One test's world: a scratch library root, a compiled fixture pack, and a stub host.
private struct CatalogFixture {
    let root: URL
    let host = "catalog-\(UUID().uuidString.lowercased()).example"
    var libraryRoot: URL { root.appendingPathComponent("Vocabulary Packs", isDirectory: true) }
    var catalogURL: URL { URL(string: "https://\(host)/catalog.json")! }

    init() throws {
        root = TestTemporaryDirectory.url.appendingPathComponent("neoanki-catalog-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func cleanUp() {
        CatalogStubProtocol.remove(host)
        try? FileManager.default.removeItem(at: root)
    }

    var client: VocabularyPackCatalogClient {
        VocabularyPackCatalogClient(catalogURL: catalogURL) {
            let configuration = VocabularyPackCatalogClient.sessionConfiguration()
            configuration.protocolClasses = [CatalogStubProtocol.self]
            return configuration
        }
    }

    /// Compiles a one-entry pack whose definition (and therefore checksum) depends on `build`.
    func compilePack(build: String) throws -> (manifest: Data, database: Data, manifestValue: VocabularyPackManifest) {
        let package = root.appendingPathComponent("\(build).neovocab", isDirectory: true)
        let jsonl = root.appendingPathComponent("\(build).jsonl")
        let entry = LexicalEntry(
            id: "en:word:1", language: "en", canonicalForm: .init(text: .init("word", language: "en")),
            senses: [.init(id: "s", definitions: [.init(text: .init("A unit of language (\(build)).", language: "en"))])]
        )
        try (JSONEncoder().encode(entry) + Data([0x0A])).write(to: jsonl)
        let manifest = try VocabularyPackCompiler.compile(
            jsonlURL: jsonl, to: package,
            descriptor: .init(id: "neoanki.dictionary.en-en", title: "English Fixture", languages: ["en"],
                              targetLanguage: "en", hostLanguage: "en", capabilities: [.lexicon])
        )
        return (try Data(contentsOf: package.appendingPathComponent("manifest.json")),
                try Data(contentsOf: package.appendingPathComponent(manifest.databaseFile)), manifest)
    }

    /// Serves `pack` and a catalog listing it; the database downloads gzip-compressed behind a redirect.
    func publish(_ pack: (manifest: Data, database: Data, manifestValue: VocabularyPackManifest), build: String,
                 tamper: Bool = false, redirectTo scheme: String = "https", overrides: [String: CatalogStubProtocol.Response] = [:]) throws {
        let compressed = try gzipped(pack.database)
        let served = tamper ? Data(compressed.reversed()) : compressed
        let catalog: [String: Any] = [
            "format": "neoanki-vocabulary-catalog", "formatVersion": 1, "generator": "test",
            "packs": [[
                "id": pack.manifestValue.id, "title": pack.manifestValue.title, "summary": "A tiny fixture.",
                "targetLanguage": "en", "hostLanguage": "en", "languages": ["en"], "capabilities": ["lexicon"],
                "packFormatVersion": pack.manifestValue.formatVersion, "version": build, "entryCount": 1,
                "license": "CC0", "attribution": "Fixture authors", "databaseSHA256": pack.manifestValue.databaseSHA256,
                "files": [
                    ["path": "manifest.json", "url": "https://\(host)/\(build)/manifest.json", "size": pack.manifest.count,
                     "sha256": hex(pack.manifest), "compression": "none"],
                    ["path": pack.manifestValue.databaseFile, "url": "https://\(host)/\(build)/release/lexicon.sqlite.gz",
                     "size": pack.database.count, "sha256": hex(pack.database), "compression": "gzip",
                     "compressedSize": compressed.count, "compressedSHA256": hex(compressed)],
                ],
                "text": ["url": "https://\(host)/text.jsonl.gz", "size": 1, "sha256": hex(Data()), "compression": "gzip"],
            ]],
        ]
        var routes: [String: CatalogStubProtocol.Response] = [
            "/catalog.json": .data(try JSONSerialization.data(withJSONObject: catalog)),
            "/\(build)/manifest.json": .data(pack.manifest),
            // Release assets redirect to object storage.
            "/\(build)/release/lexicon.sqlite.gz": .redirect("\(scheme)://\(host)/\(build)/objects/lexicon.sqlite.gz"),
            "/\(build)/objects/lexicon.sqlite.gz": .data(served),
        ]
        routes.merge(overrides) { $1 }
        CatalogStubProtocol.serve(host, routes)
    }

    func stagingIsEmpty() -> Bool {
        let container = libraryRoot.appendingPathComponent(".catalog-downloads")
        return ((try? FileManager.default.contentsOfDirectory(atPath: container.path)) ?? []).isEmpty
    }
}

@Test @MainActor func catalogDownloadInstallsAPackAndUpdatesItToANewBuild() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let first = try fixture.compilePack(build: "2026.12.01")
    try fixture.publish(first, build: "2026.12.01")
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)
    let catalog = library.catalog

    await catalog.load()
    #expect(catalog.loadError == nil)
    let entry = try #require(catalog.packs.first)
    #expect(entry.title == "English Fixture" && entry.license == "CC0")
    #expect(catalog.state(of: entry) == .notInstalled)

    await catalog.download(entry)?.value
    #expect(catalog.errors.isEmpty)
    #expect(catalog.transfers.isEmpty)
    #expect(library.installedPacks.map(\.id) == ["neoanki.dictionary.en-en"])
    #expect(library.installedPacks.first?.databaseSHA256 == first.manifestValue.databaseSHA256)
    #expect(catalog.state(of: entry) == .installed)
    #expect(!catalog.canDownload(entry))
    #expect(fixture.stagingIsEmpty())
    // The installed copy opens and answers lookups like an imported pack.
    let pack = try await VocabularyPack.open(at: try #require(library.installedPacks.first).packageURL)
    #expect(try await pack.search(query: "word", mode: .exact).map(\.id) == ["en:word:1"])
    // The redirect was followed, and no request carried cookies or credentials.
    let requests = CatalogStubProtocol.requests(for: fixture.host)
    #expect(requests.contains { $0.url?.path.hasSuffix("/objects/lexicon.sqlite.gz") == true })
    #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil && $0.value(forHTTPHeaderField: "Authorization") == nil })

    // A new build of the same pack is an update, which replaces the installed one.
    let second = try fixture.compilePack(build: "2026.12.15")
    #expect(second.manifestValue.databaseSHA256 != first.manifestValue.databaseSHA256)
    try fixture.publish(second, build: "2026.12.15")
    await catalog.load()
    let update = try #require(catalog.packs.first)
    #expect(catalog.state(of: update) == .updateAvailable)
    await catalog.download(update)?.value
    #expect(catalog.errors.isEmpty)
    #expect(library.installedPacks.count == 1)
    #expect(library.installedPacks.first?.databaseSHA256 == second.manifestValue.databaseSHA256)
    #expect(catalog.state(of: update) == .installed)
    #expect(fixture.stagingIsEmpty())
}

@Test @MainActor func catalogDownloadRejectsATamperedFileAndLeavesNothingBehind() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let pack = try fixture.compilePack(build: "1")
    try fixture.publish(pack, build: "1", tamper: true)
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)
    await library.catalog.load()
    let entry = try #require(library.catalog.packs.first)
    await library.catalog.download(entry)?.value
    #expect(library.catalog.errors[entry.id]?.contains("checksum") == true)
    #expect(library.installedPacks.isEmpty)
    #expect(library.catalog.state(of: entry) == .notInstalled)
    #expect(fixture.stagingIsEmpty())
}

@Test @MainActor func catalogDownloadRefusesAnInsecureRedirect() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let pack = try fixture.compilePack(build: "1")
    try fixture.publish(pack, build: "1", redirectTo: "http")
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)
    await library.catalog.load()
    let entry = try #require(library.catalog.packs.first)
    await library.catalog.download(entry)?.value
    #expect(library.catalog.errors[entry.id] == VocabularyPackCatalogError.insecureRedirect.errorDescription)
    #expect(!CatalogStubProtocol.requests(for: fixture.host).contains { $0.url?.scheme == "http" })
    #expect(library.installedPacks.isEmpty)
    #expect(fixture.stagingIsEmpty())
}

@Test @MainActor func catalogDownloadReportsServerFailuresAndOversizedResponses() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let pack = try fixture.compilePack(build: "1")
    try fixture.publish(pack, build: "1", overrides: ["/1/manifest.json": .data(Data(), status: 503)])
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)
    await library.catalog.load()
    let entry = try #require(library.catalog.packs.first)
    await library.catalog.download(entry)?.value
    #expect(library.catalog.errors[entry.id] == VocabularyPackCatalogError.httpStatus(503).errorDescription)

    // A file larger than the catalog declares is cut off.
    try fixture.publish(pack, build: "1", overrides: ["/1/manifest.json": .data(pack.manifest + Data(count: 10_000))])
    await library.catalog.download(entry)?.value
    #expect(library.catalog.errors[entry.id] == VocabularyPackCatalogError.sizeMismatch("manifest.json").errorDescription)
    #expect(library.installedPacks.isEmpty)
    #expect(fixture.stagingIsEmpty())
}

@Test @MainActor func catalogLoadReportsOfflineAndBadCatalogs() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)

    CatalogStubProtocol.serve(fixture.host, ["/catalog.json": .failure(.notConnectedToInternet)])
    await library.catalog.load()
    #expect(library.catalog.loadError == VocabularyPackCatalogError.offline.errorDescription)

    CatalogStubProtocol.serve(fixture.host, ["/catalog.json": .data(Data(#"{"format": "neoanki-vocabulary-catalog", "formatVersion": 7, "packs": []}"#.utf8))])
    await library.catalog.load()
    #expect(library.catalog.loadError == VocabularyPackCatalogError.unsupportedCatalog.errorDescription)

    CatalogStubProtocol.serve(fixture.host, ["/catalog.json": .data(Data(count: VocabularyPackCatalog.maximumBytes + 1))])
    await library.catalog.load()
    #expect(library.catalog.loadError == VocabularyPackCatalogError.catalogTooLarge.errorDescription)

    // Only HTTPS catalogs are fetched.
    let insecure = VocabularyPackLibraryModel(
        rootURL: fixture.libraryRoot,
        catalogClient: VocabularyPackCatalogClient(catalogURL: URL(string: "http://\(fixture.host)/catalog.json")!))
    await insecure.catalog.load()
    #expect(insecure.catalog.loadError == VocabularyPackCatalogError.insecureAddress.errorDescription)
    #expect(insecure.catalog.packs.isEmpty)

    let unavailable = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: nil)
    #expect(!unavailable.catalog.isAvailable)
}

@Test @MainActor func cancellingACatalogDownloadCleansUp() async throws {
    let fixture = try CatalogFixture()
    defer { fixture.cleanUp() }
    let pack = try fixture.compilePack(build: "1")
    try fixture.publish(pack, build: "1")
    let library = VocabularyPackLibraryModel(rootURL: fixture.libraryRoot, catalogClient: fixture.client)
    await library.catalog.load()
    let entry = try #require(library.catalog.packs.first)
    let task = library.catalog.download(entry)
    #expect(library.catalog.isDownloading(id: entry.id))
    // While it runs, the same pack cannot start again or be removed through iCloud controls.
    #expect(!library.catalog.canDownload(entry))
    #expect(library.sync.isTransferring(packID: entry.id))
    library.catalog.cancelDownload(id: entry.id)
    await task?.value
    #expect(library.catalog.errors[entry.id] == nil)
    #expect(!library.catalog.isDownloading(id: entry.id))
    #expect(!library.sync.isTransferring(packID: entry.id))
    #expect(library.installedPacks.isEmpty)
    #expect(fixture.stagingIsEmpty())
}

import Foundation
import NeoAnkiVocabularyKit

/// Fetches the ready-made pack catalog and pack files over HTTPS.
///
/// This is the app's only vocabulary network client; `NeoAnkiVocabularyKit` stays network-free
/// and checks what this client downloads. Requests carry nothing but what URLSession sends by
/// default: an ephemeral session without cookies, cache, or credentials. Only HTTPS addresses
/// and HTTPS redirects are followed. Each response streams to a file or a bounded buffer and is
/// cut off as soon as it exceeds what the catalog declares.
public final class VocabularyPackCatalogClient: Sendable {
    public let catalogURL: URL
    private let makeConfiguration: @Sendable () -> URLSessionConfiguration

    public init(catalogURL: URL = VocabularyPackCatalog.officialURL,
                makeConfiguration: @escaping @Sendable () -> URLSessionConfiguration = VocabularyPackCatalogClient.sessionConfiguration) {
        self.catalogURL = catalogURL
        self.makeConfiguration = makeConfiguration
    }

    /// An ephemeral configuration that stores and sends no cookies, cache entries, or credentials.
    public static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        return configuration
    }

    public func fetchCatalog() async throws -> VocabularyPackCatalog {
        let data = try await HTTPSFetch.data(from: catalogURL, maximumBytes: Int64(VocabularyPackCatalog.maximumBytes),
                                             configuration: makeConfiguration())
        return try VocabularyPackCatalog.decode(data)
    }

    /// Downloads, verifies, and assembles `entry` in a hidden working directory under `root`.
    /// The returned staging holds the finished `.neovocab` package; the caller installs it and
    /// then removes the staging. On failure or cancellation nothing is left behind.
    public func download(_ entry: VocabularyPackCatalogEntry, into root: URL,
                         progress: @escaping @Sendable (Int64, Int64) -> Void) async throws -> VocabularyPackCatalogStaging {
        try entry.validate()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try VocabularyPackCatalogStaging.checkFreeSpace(for: entry, in: root)
        let staging = try VocabularyPackCatalogStaging.prepare(entry, in: root)
        do {
            let total = entry.downloadSize
            var completed: Int64 = 0
            progress(0, total)
            for (index, file) in entry.files.enumerated() {
                try Task.checkCancellation()
                let destination = try staging.downloadFile(at: index)
                let base = completed
                try await HTTPSFetch.file(from: file.url, to: destination, expectedBytes: file.downloadSize,
                                          label: (file.path as NSString).lastPathComponent, configuration: makeConfiguration()) { progress(base + $0, total) }
                completed += file.downloadSize
                progress(completed, total)
                try Task.checkCancellation()
                try staging.accept(fileAt: index)
            }
            _ = try staging.finish()
            return staging
        } catch {
            staging.remove()
            throw error
        }
    }
}

/// One HTTPS GET streamed through a delegate, so neither size nor redirects are left to defaults.
enum HTTPSFetch {
    static let maximumRedirects = 10

    static func data(from url: URL, maximumBytes: Int64, configuration: URLSessionConfiguration) async throws -> Data {
        let sink = MemorySink()
        try await run(url, maximumBytes: maximumBytes, expectedBytes: nil, label: nil, configuration: configuration,
                      sink: sink, progress: nil)
        return sink.data
    }

    static func file(from url: URL, to destination: URL, expectedBytes: Int64, label: String, configuration: URLSessionConfiguration,
                     progress: @escaping @Sendable (Int64) -> Void) async throws {
        let handle = try FileHandle(forWritingTo: destination)
        let sink = FileSink(handle: handle)
        defer { try? handle.close() }
        try await run(url, maximumBytes: expectedBytes, expectedBytes: expectedBytes, label: label, configuration: configuration,
                      sink: sink, progress: progress)
        try handle.synchronize()
    }

    private static func run(_ url: URL, maximumBytes: Int64, expectedBytes: Int64?, label: String?, configuration: URLSessionConfiguration,
                            sink: any Sink, progress: (@Sendable (Int64) -> Void)?) async throws {
        guard VocabularyPackCatalogEntry.isAllowedDownloadURL(url) else { throw VocabularyPackCatalogError.insecureAddress }
        let delegate = Delegate(maximumBytes: maximumBytes, expectedBytes: expectedBytes, label: label, sink: sink, progress: progress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        // The session retains its delegate until it is invalidated.
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                delegate.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
    }

    protocol Sink: Sendable {
        func write(_ data: Data) throws
    }

    final class MemorySink: Sink, @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        var data: Data { lock.withLock { buffer } }
        func write(_ data: Data) { lock.withLock { buffer.append(data) } }
    }

    final class FileSink: Sink, @unchecked Sendable {
        private let handle: FileHandle
        init(handle: FileHandle) { self.handle = handle }
        func write(_ data: Data) throws { try handle.write(contentsOf: data) }
    }

    /// Callbacks arrive on one serial queue; the lock guards state that `start` also touches.
    final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let maximumBytes: Int64
        private let expectedBytes: Int64?
        /// The file's name in errors; nil for the catalog.
        private let label: String?
        private let sink: any Sink
        private let progress: (@Sendable (Int64) -> Void)?
        private var continuation: CheckedContinuation<Void, any Error>?
        private var failure: (any Error)?
        private var received: Int64 = 0
        private var reported: Int64 = 0
        private var redirects = 0

        init(maximumBytes: Int64, expectedBytes: Int64?, label: String?, sink: any Sink, progress: (@Sendable (Int64) -> Void)?) {
            self.maximumBytes = maximumBytes
            self.expectedBytes = expectedBytes
            self.label = label
            self.sink = sink
            self.progress = progress
        }

        func start(_ task: URLSessionDataTask, continuation: CheckedContinuation<Void, any Error>) {
            lock.withLock { self.continuation = continuation }
            task.resume()
        }

        private func fail(_ error: any Error, cancelling task: URLSessionTask) {
            lock.withLock { if failure == nil { failure = error } }
            task.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            redirects += 1
            guard let url = request.url, VocabularyPackCatalogEntry.isAllowedDownloadURL(url),
                  redirects <= HTTPSFetch.maximumRedirects else {
                fail(VocabularyPackCatalogError.insecureRedirect, cancelling: task)
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                fail(VocabularyPackCatalogError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? 0), cancelling: dataTask)
                completionHandler(.cancel)
                return
            }
            // A declared length beyond the limit is refused before any body arrives. Content
            // encoding can make the declared length differ from the bytes delivered, so only
            // the delivered bytes are compared exactly.
            if http.expectedContentLength > maximumBytes, http.value(forHTTPHeaderField: "Content-Encoding") == nil {
                fail(tooLarge(), cancelling: dataTask)
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard lock.withLock({ failure == nil }) else { return }
            received += Int64(data.count)
            guard received <= maximumBytes else { fail(tooLarge(), cancelling: dataTask); return }
            do { try sink.write(data) } catch { fail(error, cancelling: dataTask); return }
            if received - reported >= 1_048_576 {
                reported = received
                progress?(received)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, failure) = lock.withLock {
                defer { self.continuation = nil }
                return (self.continuation, self.failure)
            }
            guard let continuation else { return }
            if let failure { continuation.resume(throwing: failure); return }
            if let error {
                continuation.resume(throwing: Self.translate(error))
                return
            }
            if let expectedBytes, received != expectedBytes {
                continuation.resume(throwing: VocabularyPackCatalogError.sizeMismatch(label ?? "A file"))
                return
            }
            progress?(received)
            continuation.resume()
        }

        private func tooLarge() -> any Error {
            label.map { VocabularyPackCatalogError.sizeMismatch($0) } ?? VocabularyPackCatalogError.catalogTooLarge
        }

        static func translate(_ error: any Error) -> any Error {
            guard let error = error as? URLError else { return error }
            switch error.code {
            case .cancelled: return CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return VocabularyPackCatalogError.offline
            case .timedOut: return VocabularyPackCatalogError.network("the connection timed out.")
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected:
                return VocabularyPackCatalogError.network("a secure connection could not be made.")
            case .appTransportSecurityRequiresSecureConnection: return VocabularyPackCatalogError.insecureAddress
            default: return VocabularyPackCatalogError.network("the server could not be reached.")
            }
        }
    }
}

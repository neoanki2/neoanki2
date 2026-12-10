import Foundation
import NeoAnkiApplication
import NeoAnkiCore
import Observation

/// One item field whose attachment file is not on this device.
public struct MissingMediaEntry: Identifiable, Sendable, Equatable {
    public var id: String { "\(itemID.uuidString)|\(assetHash)" }
    public let itemID: UUID
    public let itemTitle: String
    public let kind: MediaKind
    public let assetHash: String
    public var availability: SyncMediaAvailability

    public init(itemID: UUID, itemTitle: String, kind: MediaKind, assetHash: String,
                availability: SyncMediaAvailability) {
        self.itemID = itemID
        self.itemTitle = itemTitle
        self.kind = kind
        self.assetHash = assetHash
        self.availability = availability
    }

    /// Whether asking iCloud again can help.
    public var isRequestable: Bool { availability == .notQueued || availability == .notInCloud }
}

/// Library-wide check for attachments referenced by items but absent from this
/// device's media store. Repair re-requests the files through sync; it never
/// edits items, so a later download restores every referencing card.
@MainActor @Observable
public final class MissingMediaCheckModel: Identifiable {
    public nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

    public enum Phase: Sendable, Equatable {
        case idle
        case checking(itemsChecked: Int)
        case finished
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    public private(set) var entries: [MissingMediaEntry] = []
    public private(set) var checkedFileCount = 0
    public private(set) var isRequesting = false
    public private(set) var requestMessage: String?

    private let library: any LibraryRepository
    private let availability: @Sendable (Set<String>) async -> [String: SyncMediaAvailability]
    private let request: @Sendable (Set<String>) async -> SyncMediaRequestReport
    private let pageSize: Int

    public init(
        library: any LibraryRepository,
        availability: @escaping @Sendable (Set<String>) async -> [String: SyncMediaAvailability],
        request: @escaping @Sendable (Set<String>) async -> SyncMediaRequestReport,
        pageSize: Int = 200
    ) {
        self.library = library
        self.availability = availability
        self.request = request
        self.pageSize = max(1, pageSize)
    }

    public var requestableHashes: Set<String> { Set(entries.filter(\.isRequestable).map(\.assetHash)) }

    public func check() async {
        guard !isChecking else { return }
        phase = .checking(itemsChecked: 0)
        requestMessage = nil
        do {
            guard let store = await library.mediaStore() else {
                phase = .failed("Attachment storage isn’t available on this device.")
                return
            }
            // One directory listing confirms present files; only references it
            // cannot confirm are resolved one by one.
            let inventory = try? await store.localInventory()
            var found: [MissingMediaEntry] = []
            var checked = 0
            var itemsChecked = 0
            func inspect(_ item: Item) async {
                var seen: Set<String> = []
                for field in item.fields {
                    guard let reference = field.value.mediaReference,
                          seen.insert(reference.assetHash).inserted else { continue }
                    checked += 1
                    if inventory?.confirmsPresence(of: reference) == true { continue }
                    do { _ = try await store.resolve(reference) }
                    catch MediaError.readFailed {
                        found.append(MissingMediaEntry(itemID: item.id,
                            itemTitle: Self.title(for: item), kind: reference.kind,
                            assetHash: reference.assetHash, availability: .syncUnavailable))
                    } catch {
                        // An invalid stored reference cannot be fetched by hash.
                        continue
                    }
                }
            }
            if let scanner = library as? any LibraryMediaReferenceScanning {
                // Only items with attachment fields are read and decoded.
                var cursor: ItemCreationCursor?
                repeat {
                    try Task.checkCancellation()
                    let page = try await scanner.itemsReferencingMediaPage(after: cursor, limit: pageSize)
                    for item in page.items { await inspect(item) }
                    itemsChecked += page.items.count
                    phase = .checking(itemsChecked: itemsChecked)
                    cursor = page.next
                } while cursor != nil
            } else {
                var offset = 0
                while true {
                    try Task.checkCancellation()
                    let page = try await library.itemRecordsPage(offset: offset, limit: pageSize)
                    guard !page.isEmpty else { break }
                    for record in page { await inspect(record.item) }
                    offset += page.count
                    phase = .checking(itemsChecked: offset)
                    if page.count < pageSize { break }
                }
            }
            checkedFileCount = checked
            entries = found
            await refreshAvailability()
            phase = .finished
        } catch is CancellationError {
            phase = .idle
        } catch {
            phase = .failed((error as? LocalizedError)?.errorDescription ?? "The library couldn’t be checked. Try again.")
        }
    }

    /// Re-requests every missing file iCloud may still have.
    public func requestAll() async {
        await requestFiles(requestableHashes)
    }

    public func requestFile(hash: String) async {
        await requestFiles([hash])
    }

    private func requestFiles(_ hashes: Set<String>) async {
        guard !hashes.isEmpty, !isRequesting else { return }
        isRequesting = true
        defer { isRequesting = false }
        let report = await request(hashes)
        for index in entries.indices {
            if let state = report.availability(for: entries[index].assetHash) {
                entries[index].availability = state
            }
        }
        requestMessage = Self.message(for: report)
    }

    private var isChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    private func refreshAvailability() async {
        let hashes = Set(entries.map(\.assetHash))
        guard !hashes.isEmpty else { return }
        let states = await availability(hashes)
        for index in entries.indices {
            entries[index].availability = states[entries[index].assetHash] ?? .syncUnavailable
        }
    }

    static func message(for report: SyncMediaRequestReport) -> String {
        var parts: [String] = []
        if !report.queued.isEmpty {
            parts.append(report.queued.count == 1 ? "1 file is downloading from iCloud."
                : "\(report.queued.count) files are downloading from iCloud.")
        }
        if !report.notInCloud.isEmpty {
            parts.append(report.notInCloud.count == 1
                ? "1 file isn’t in iCloud yet. Open the device that added it and choose Sync Now."
                : "\(report.notInCloud.count) files aren’t in iCloud yet. Open the device that added them and choose Sync Now.")
        }
        if let failure = report.failureMessage { parts.append(failure) }
        else if !report.unavailable.isEmpty {
            parts.append("Turn on iCloud sync to download missing files.")
        }
        return parts.joined(separator: " ")
    }

    static func title(for item: Item) -> String {
        // Prefer text; an attachment-only item falls back to its description.
        let ordered = item.fields.filter { $0.value.mediaReference == nil } + item.fields.filter { $0.value.mediaReference != nil }
        for field in ordered {
            let text = ItemDisplay.plainText(from: field.value).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text.count > 80 ? String(text.prefix(79)) + "…" : text }
        }
        return "Untitled item"
    }
}

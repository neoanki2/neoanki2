import NeoAnkiFeatures
import NeoAnkiVocabularyKit
import SwiftUI

/// Download Packs: ready-made packs from the public catalog, on Mac and iOS. Each pack shows its
/// languages, size, license, and whether this device has it, an older build of it, or neither.
public struct VocabularyPackCatalogView: View {
    @Bindable private var model: VocabularyPackCatalogModel
    @State private var updating: VocabularyPackCatalogEntry?
    private var actionHeight: CGFloat {
        #if os(iOS)
        44
        #else
        24
        #endif
    }

    public init(model: VocabularyPackCatalogModel) {
        self.model = model
    }

    public static let title = "Download Packs"

    public var body: some View {
        List {
            Section {
                Text(Self.introduction(syncEnabled: model.sync.isEnabled))
                    .font(.footnote).foregroundStyle(.secondary)
                if model.isLoading { ProgressView("Loading the pack list…") }
                if let error = model.loadError {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("vocabularyCatalogError")
                    Button("Retry") { Task { await model.load() } }.disabled(model.isLoading)
                }
                if let skipped = model.catalog?.skipped.count, skipped > 0 {
                    Text("\(skipped) \(skipped == 1 ? "pack" : "packs") in the list can’t be installed by this version of NeoAnki2.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if model.catalog != nil, model.packs.isEmpty, !model.isLoading {
                    Text("No packs are available right now.").foregroundStyle(.secondary)
                }
            }
            if !model.packs.isEmpty {
                Section("Available Packs") {
                    ForEach(model.packs) { entry in row(entry) }
                }
            }
        }
        .navigationTitle(Self.title)
        .refreshable { await model.load() }
        .task { if model.catalog == nil { await model.load() } }
        .confirmationDialog("Update the installed pack?", isPresented: Binding(
            get: { updating != nil }, set: { if !$0 { updating = nil } }
        )) {
            Button("Update") { if let entry = updating { model.download(entry) }; updating = nil }
        } message: {
            Text("Download version \(updating?.version ?? "") of \(updating?.title ?? "this pack"). The installed version stays available until the new download is complete and validated. Saved cards are kept.")
        }
        .accessibilityIdentifier("vocabularyPackCatalog")
    }

    static func introduction(syncEnabled: Bool) -> String {
        let sync = syncEnabled ? " With iCloud sync on, a downloaded pack also uploads to your private iCloud like an imported one." : ""
        return "Ready-made packs from the NeoAnki2 vocabulary-packs project on GitHub. Downloaded packs work offline.\(sync)"
    }

    /// "Japanese → English · 763,075 entries".
    static func detail(_ entry: VocabularyPackCatalogEntry) -> String {
        let pair = entry.languagePairTitle()
        let entries = "\(entry.entryCount.formatted()) \(entry.entryCount == 1 ? "entry" : "entries")"
        return pair.isEmpty ? entries : "\(pair) · \(entries)"
    }

    /// "Download 120 MB · 400 MB installed · Version 2026.12.14".
    static func sizes(_ entry: VocabularyPackCatalogEntry) -> String {
        let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "Download \(format(entry.downloadSize)) · \(format(entry.installedSize)) installed · Version \(entry.version)"
    }

    private func row(_ entry: VocabularyPackCatalogEntry) -> some View {
        let state = model.state(of: entry)
        return VStack(alignment: .leading, spacing: 8) {
            Text(entry.title).font(.headline)
            Text(Self.detail(entry)).font(.subheadline).foregroundStyle(.secondary)
            if let summary = entry.summary, !summary.isEmpty { Text(summary).font(.footnote) }
            Text(Self.sizes(entry)).font(.footnote).foregroundStyle(.secondary)
            if let license = entry.license, !license.isEmpty {
                Text("License: \(license)").font(.caption).foregroundStyle(.secondary)
            }
            if let attribution = entry.attribution, !attribution.isEmpty {
                Text(attribution).font(.caption).foregroundStyle(.secondary)
            }
            if let source = entry.sourceURL.flatMap(URL.init(string:)), source.scheme?.lowercased() == "https" {
                Link("Source", destination: source).font(.caption)
            }
            if let transfer = model.transfers[entry.id] {
                progress(transfer, entry: entry)
            } else {
                switch state {
                case .installed:
                    Label("Installed", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
                case .updateAvailable:
                    Label("Update available", systemImage: "arrow.triangle.2.circlepath").font(.footnote).foregroundStyle(.secondary)
                    actionButton("Update", entry: entry) { updating = entry }
                case .notInstalled:
                    actionButton("Download", entry: entry) { model.download(entry) }
                }
            }
            if let error = model.errors[entry.id] {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vocabularyCatalogPack-\(entry.id)")
    }

    private func actionButton(_ title: String, entry: VocabularyPackCatalogEntry, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "arrow.down.circle").frame(minHeight: actionHeight).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!model.canDownload(entry))
        .accessibilityLabel("\(title) \(entry.title)")
        .accessibilityIdentifier("downloadCatalogPack-\(entry.id)")
    }

    private func progress(_ transfer: VocabularyPackTransferProgress, entry: VocabularyPackCatalogEntry) -> some View {
        let format = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        let verifying = transfer.totalBytes > 0 && transfer.completedBytes >= transfer.totalBytes
        return VStack(alignment: .leading, spacing: 6) {
            if verifying {
                ProgressView().controlSize(.small)
                Text("Verifying and installing…").font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView(value: Double(transfer.completedBytes), total: Double(max(1, transfer.totalBytes)))
                Text("Downloading · \(format(transfer.completedBytes)) of \(format(transfer.totalBytes))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button { model.cancelDownload(id: entry.id) } label: {
                Text("Cancel").frame(minHeight: actionHeight).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Cancel download of \(entry.title)")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("vocabularyCatalogTransfer-\(entry.id)")
    }
}

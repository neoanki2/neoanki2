import Foundation
import NeoAnkiCore
import NeoAnkiFeatures
import SwiftUI
import UniformTypeIdentifiers

public extension UTType {
    /// Whole-library `.neobackup` archive declared by both app bundles.
    static let neoLibraryBackup: UTType = UTType("com.neoanki2.library-backup")
        ?? UTType(filenameExtension: LibraryBackup.fileExtension, conformingTo: .data)
        ?? .data
}

/// A user request that opens the backup workflow at a specific step.
public enum LibraryBackupAction: Hashable, Sendable {
    case backUp, verify, restore
}

/// Back Up, Verify, and Restore controls shared by the Mac sheet and the
/// iPhone/iPad Transfer screen. Place inside a `Form` or `List` section.
///
/// `testingDirectory` replaces the system file choosers in reset-only UI-test
/// launches: backups are written there and the newest archive is reused.
public struct LibraryBackupControls: View {
    @Bindable private var model: LibraryBackupFeatureModel
    private let testingDirectory: URL?
    private let initialAction: LibraryBackupAction?
    @State private var isMovingBackup = false
    @State private var chooserPurpose: ChooserPurpose?

    private enum ChooserPurpose { case verify, restore }

    public init(model: LibraryBackupFeatureModel, testingDirectory: URL? = nil,
                initialAction: LibraryBackupAction? = nil) {
        self.model = model
        self.testingDirectory = testingDirectory
        self.initialAction = initialAction
    }

    public var body: some View {
        Group {
            Button { Task { await backUp() } } label: {
                Label("Back Up Library…", systemImage: "externaldrive.badge.plus")
            }
            .accessibilityIdentifier("backUpLibrary")
            Button { choose(.verify) } label: {
                Label("Verify Backup…", systemImage: "checkmark.shield")
            }
            .accessibilityIdentifier("verifyLibraryBackup")
            Button(role: .destructive) { choose(.restore) } label: {
                Label("Restore from Backup…", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("restoreLibraryBackup")
            if let progress = progressTitle {
                ProgressView(progress)
                    .accessibilityIdentifier("libraryBackupProgress")
            }
            Text("A backup is one verified file containing every deck, item, review, schedule, and media file. Restoring replaces this device’s library after saving a safety copy. Turn off iCloud sync before restoring.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .disabled(model.isBusy)
        .task {
            switch initialAction {
            case .backUp: await backUp()
            case .verify: choose(.verify)
            case .restore: choose(.restore)
            case nil: break
            }
        }
        .fileMover(isPresented: $isMovingBackup, file: model.preparedBackup) { result in
            model.finishBackupExport(result.mapError { $0 as any Error })
        }
        .fileImporter(
            isPresented: Binding(get: { chooserPurpose != nil }, set: { if !$0 { chooserPurpose = nil } }),
            allowedContentTypes: [.neoLibraryBackup],
            allowsMultipleSelection: false
        ) { result in
            let purpose = chooserPurpose
            chooserPurpose = nil
            guard case let .success(urls) = result, let url = urls.first, let purpose else { return }
            Task { await handle(url, for: purpose) }
        }
        .confirmationDialog(
            "Replace Library with Backup?",
            isPresented: Binding(get: { model.pendingRestore != nil }, set: { if !$0 && !model.isBusy { model.cancelRestore() } }),
            titleVisibility: .visible,
            presenting: model.pendingRestore
        ) { _ in
            Button("Replace Library", role: .destructive) { Task { await model.confirmRestore() } }
                .accessibilityIdentifier("confirmLibraryRestore")
            Button("Cancel", role: .cancel) { model.cancelRestore() }
                .accessibilityIdentifier("cancelLibraryRestore")
        } message: { review in
            Text(review.impactMessage)
        }
        .alert(
            model.notice?.title ?? "",
            isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }),
            presenting: model.notice
        ) { _ in
            Button("OK", role: .cancel) { model.notice = nil }
                .accessibilityIdentifier("dismissLibraryBackupNotice")
        } message: { notice in
            Text(notice.message)
                .accessibilityIdentifier("libraryBackupNotice")
        }
    }

    private var progressTitle: String? {
        switch model.activity {
        case .idle: nil
        case .backingUp: "Backing up and verifying…"
        case .verifying: "Verifying backup…"
        case .preparingRestore: "Checking backup…"
        case .restoring: "Restoring library…"
        }
    }

    private func backUp() async {
        guard let prepared = await model.prepareBackup() else { return }
        if let testingDirectory {
            let destination = testingDirectory.appendingPathComponent(prepared.lastPathComponent)
            do {
                try FileManager.default.createDirectory(at: testingDirectory, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: prepared, to: destination)
                model.finishBackupExport(.success(destination))
            } catch {
                model.finishBackupExport(.failure(error))
            }
            return
        }
        isMovingBackup = true
    }

    private func choose(_ purpose: ChooserPurpose) {
        if let testingDirectory {
            let newest = (try? FileManager.default.contentsOfDirectory(at: testingDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey]))?
                .filter { $0.pathExtension == LibraryBackup.fileExtension }
                .max { lhs, rhs in
                    let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return left < right
                }
            if let newest { Task { await handle(newest, for: purpose) } }
            return
        }
        chooserPurpose = purpose
    }

    private func handle(_ url: URL, for purpose: ChooserPurpose) async {
        switch purpose {
        case .verify: await model.verifyBackup(at: url)
        case .restore: await model.reviewRestore(from: url)
        }
    }
}

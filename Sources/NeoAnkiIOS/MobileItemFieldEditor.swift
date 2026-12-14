#if os(iOS)
import NeoAnkiApplication
import NeoAnkiCore
import NeoAnkiFeatures
import NeoAnkiSharedUI
import NeoAnkiTextEditing
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The form hosting the shared item field editor. New Item and Edit Item use
/// the same editor, draft, and media import; only identifiers differ.
enum MobileItemEditorMode {
    case adding
    case editing

    private var prefix: String { self == .adding ? "add-card" : "edit-card" }

    /// `add-card-field-front`, `edit-card-description-photo`, and so on.
    func identifier(_ role: String, for field: FieldDef) -> String {
        "\(prefix)-\(role)-\(field.name.lowercased())"
    }

    var keyboardDoneIdentifier: String { "\(prefix)-keyboard-done" }
}

/// Where imported media goes. Each form supplies its own draft and alert.
@MainActor
struct MobileMediaTarget {
    let model: MobileAppModel
    /// The description already entered for a field, sent with the reservation.
    let description: (UUID) -> String
    let attach: (MediaRef, UUID) -> Void
    let report: (String) -> Void
}

/// The one media importer behind Photos, Files, Camera, and Paste in the
/// item editors: one import at a time, cancelled when the editor closes, and
/// reserved media discarded if the editor is gone before it arrives.
@MainActor @Observable
final class MobileMediaImporter {
    var selectedField: FieldDef?
    var selectedPhoto: PhotosPickerItem?
    var isImportingFile = false
    var isCapturing = false
    var processingAttachments = 0
    private(set) var isPreparing = false
    private(set) var isActive = true
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var draftReferences: [MediaRef] = []

    /// Preparing, or an editor control (paste, occlusion) is still working.
    var isBusy: Bool { isPreparing || processingAttachments > 0 }

    var allowedContentTypes: [UTType] { MediaIngestPolicy.allowedContentTypes(for: selectedField?.type) }

    func activate() { isActive = true }

    func deactivate() {
        isActive = false
        task?.cancel()
    }

    /// Remembers a draft-only reference, such as an occlusion image, to
    /// discard when the editor closes.
    func track(_ reference: MediaRef) { draftReferences.append(reference) }

    func close(discarding extra: [MediaRef] = [], from store: MediaStore?) {
        deactivate()
        let references = draftReferences + extra
        Task { for reference in references { try? await store?.discardDraftReference(reference) } }
    }

    func start(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { await work() }
    }

    func importPhoto(_ item: PhotosPickerItem, for field: FieldDef, into target: MobileMediaTarget) async {
        guard !isPreparing, isActive else { return }
        isPreparing = true
        defer { isPreparing = false; selectedPhoto = nil }
        do {
            if field.type == .image {
                guard let image = try await item.loadTransferable(type: ImportedAttachmentImage.self) else { throw MediaError.readFailed }
                try await importData(image.image.data, for: field, into: target)
            } else if let data = try await item.loadTransferable(type: Data.self) {
                try await importData(data, for: field, into: target)
            }
        } catch { if isActive && !Task.isCancelled { target.report(MobileAppModel.message(for: error)) } }
    }

    func importFile(_ result: Result<URL, Error>, for field: FieldDef, into target: MobileMediaTarget) async {
        guard !isPreparing, isActive else { return }
        isPreparing = true
        defer { isPreparing = false }
        do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if field.type == .image {
                let image = try await AttachmentImagePreparer.prepare(url: url)
                try await importData(image.data, for: field, into: target)
            } else {
                try await importData(Data(contentsOf: url, options: [.mappedIfSafe]), for: field, into: target)
            }
        } catch { reportUnlessCancelled(error, to: target) }
    }

    fileprivate func importCapture(_ result: Result<MobileCameraCapture, Error>, for field: FieldDef, into target: MobileMediaTarget) async {
        defer {
            if case let .success(capture) = result, let url = capture.temporaryURL { try? FileManager.default.removeItem(at: url) }
        }
        guard !isPreparing, isActive else { return }
        isPreparing = true
        defer { isPreparing = false }
        do {
            try await importData(try result.get().data, for: field, into: target)
        } catch { reportUnlessCancelled(error, to: target) }
    }

    func importData(_ data: Data, for field: FieldDef, into target: MobileMediaTarget) async throws {
        let kind = MediaIngestPolicy.mediaKind(for: field.type)
        guard isActive, !Task.isCancelled else { return }
        let reference = try await target.model.reserveMedia(data: data, kind: kind, altText: target.description(field.id))
        guard isActive, !Task.isCancelled else {
            try? await target.model.mediaStore?.discardDraftReference(reference)
            return
        }
        target.attach(reference, field.id)
    }

    private func reportUnlessCancelled(_ error: Error, to target: MobileMediaTarget) {
        if isActive, !Task.isCancelled, !MediaIngestPolicy.isUserCancellation(error) {
            target.report(MobileAppModel.message(for: error))
        }
    }
}

private struct MobileMediaImportModifier: ViewModifier {
    @Bindable var importer: MobileMediaImporter
    let target: MobileMediaTarget

    func body(content: Content) -> some View {
        content
            .environment(\.attachmentProcessing, importer.isBusy)
            .onPreferenceChange(AttachmentProcessingPreferenceKey.self) { importer.processingAttachments = $0 }
            .onAppear { importer.activate() }
            .onDisappear { importer.deactivate() }
            .onChange(of: importer.selectedPhoto) { _, item in
                guard let item, let field = importer.selectedField else { return }
                importer.start { await importer.importPhoto(item, for: field, into: target) }
            }
            .fileImporter(isPresented: $importer.isImportingFile, allowedContentTypes: importer.allowedContentTypes) { result in
                guard let field = importer.selectedField else { return }
                importer.start { await importer.importFile(result, for: field, into: target) }
            }
            .sheet(isPresented: $importer.isCapturing) {
                if let field = importer.selectedField {
                    MobileCameraPicker(allowsVideo: field.type == .video) { result in
                        importer.isCapturing = false
                        importer.start { await importer.importCapture(result, for: field, into: target) }
                    }
                    .ignoresSafeArea()
                }
            }
    }
}

extension View {
    /// Presents the Photos, Files, and Camera imports the field editor asks for.
    func mobileMediaImport(_ importer: MobileMediaImporter, into target: MobileMediaTarget) -> some View {
        modifier(MobileMediaImportModifier(importer: importer, target: target))
    }
}

/// The Content section shared by New Item and Edit Item.
struct MobileItemContentSection: View {
    @Binding var draft: ItemEditorDraft
    let mode: MobileItemEditorMode
    let importer: MobileMediaImporter
    let target: MobileMediaTarget
    var focusedField: FocusState<UUID?>.Binding

    var body: some View {
        Section("Content") {
            ForEach(ContextExamplePreset.authoringFields(in: draft.itemType)) { field in
                MobileItemFieldRow(field: field) {
                    MobileItemFieldEditor(field: field, draft: $draft, mode: mode, importer: importer,
                                          target: target, focusedField: focusedField)
                    if let issue = draft.issue(for: field.id) {
                        Label(issue, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 3)
            }
        }
    }
}

/// One section per item list, shared by New Item and Edit Item.
struct MobileItemListSections: View {
    @Binding var draft: ItemEditorDraft

    var body: some View {
        ForEach(draft.itemType.lists.filter { $0.sharedRows == nil }) { list in
            Section(list.name) {
                ItemListRowsEditor(list: VocabularySet.authoringList(list, in: draft.itemType), rows: Binding(
                    get: { draft.snapshot.listRows[list.id, default: []] },
                    set: { draft.setValue(.rows($0), for: list.id) }
                ), richTextEditor: RichSpanTextEditor.listCell)
            }
        }
    }
}

/// The keyboard's Done button in both item editors.
struct MobileKeyboardDoneToolbar: ToolbarContent {
    let mode: MobileItemEditorMode
    var focusedField: FocusState<UUID?>.Binding

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") {
                focusedField.wrappedValue = nil
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            .accessibilityIdentifier(mode.keyboardDoneIdentifier)
        }
    }
}

/// The editor for one field, for every field type.
private struct MobileItemFieldEditor: View {
    let field: FieldDef
    @Binding var draft: ItemEditorDraft
    let mode: MobileItemEditorMode
    @Bindable var importer: MobileMediaImporter
    let target: MobileMediaTarget
    var focusedField: FocusState<UUID?>.Binding

    private var mediaStore: MediaStore? { target.model.mediaStore }

    var body: some View {
        switch field.type {
        case .checkbox:
            Toggle(field.name, isOn: Binding(
                get: { draft.value(for: field.id) == .checkbox(true) },
                set: { draft.setValue(.checkbox($0), for: field.id) }
            ))
        case .studyExercise:
            StudyExerciseFieldEditor(label: field.name, text: textBinding,
                                     defaultMode: draft.itemType.preferredStudyExerciseMode)
        case .number:
            TextField("Enter \(field.name.lowercased())", text: textBinding)
                .keyboardType(.decimalPad)
                .focused(focusedField, equals: field.id)
                .accessibilityIdentifier(mode.identifier("field", for: field))
        case .richText:
            RichSpanTextEditor(spans: spansBinding)
                .modifier(MobileTextEditorHeight())
        case .text:
            if draft.requiresSpanEditing(for: field.id) {
                RichSpanTextEditor(spans: spansBinding)
                    .modifier(MobileTextEditorHeight())
                    .accessibilityIdentifier(mode.identifier("field", for: field))
            } else {
                TextField("Enter \(field.name.lowercased())", text: textBinding, axis: .vertical)
                    .accessibilityIdentifier(mode.identifier("field", for: field))
                    .focused(focusedField, equals: field.id)
                    .lineLimit(2...6)
            }
        case .cloze:
            ClozeSelectionEditor(text: textBinding, blanks: Binding(
                get: { draft.snapshot.fieldClozeBlanks[field.id, default: []] },
                set: { draft.setValue(.cloze(draft.text(for: field.id), blanks: $0), for: field.id) }
            ))
        case .imageOcclusion:
            ImageOcclusionFieldEditor(label: field.name, content: Binding(
                get: { draft.snapshot.fieldOcclusions[field.id] },
                set: { content in
                    if let content { importer.track(content.image) }
                    draft.setValue(content.map(ContentValue.imageOcclusion) ?? .empty, for: field.id)
                }
            ), mediaStore: mediaStore)
        case .audio, .image, .gif, .video:
            mediaEditor
        }
    }

    private var textBinding: Binding<String> {
        Binding(get: { draft.text(for: field.id) }, set: { draft.setText($0, for: field.id) })
    }

    private var spansBinding: Binding<[Span]> {
        Binding(get: { draft.snapshot.fieldSpans[field.id, default: []] }, set: { draft.setValue(.rich($0), for: field.id) })
    }

    private var mediaEditor: some View {
        let reference = draft.snapshot.fieldMedia[field.id]
        let isProcessing = importer.processingAttachments > 0
        return VStack(alignment: .leading, spacing: 8) {
            TextField(MediaIngestPolicy.descriptionPrompt(for: field.type), text: Binding(
                get: { draft.snapshot.fieldMediaAltText[field.id, default: ""] },
                set: { draft.setMediaDescription($0, for: field.id) }
            ), axis: .vertical)
            .accessibilityIdentifier(mode.identifier("description", for: field))
            .focused(focusedField, equals: field.id)
            if field.type != .audio {
                PhotosPicker(selection: Binding(
                    get: { importer.selectedPhoto },
                    set: { importer.selectedField = field; importer.selectedPhoto = $0 }
                ), matching: field.type == .image || field.type == .gif ? .images : .videos) {
                    Label(reference == nil ? "Photos" : "Replace from Photos", systemImage: "photo.on.rectangle")
                        .frame(minHeight: 44)
                }
                .disabled(isProcessing)
            }
            if field.type == .image {
                ImageAttachmentPasteButton { result in
                    do { try await importer.importData(try result.get().data, for: field, into: target) }
                    catch { target.report(MobileAppModel.message(for: error)) }
                }
                .disabled(importer.isPreparing || mediaStore == nil)
                .accessibilityIdentifier("image-paste-\(field.name.lowercased())")
            }
            if importer.isPreparing { ProgressView("Preparing attachment…") }
            MobileAdaptiveActionGroup {
                Button {
                    importer.selectedField = field
                    importer.isImportingFile = true
                } label: { Label("Files", systemImage: "folder").frame(minHeight: 44) }
                if field.type == .image || field.type == .video {
                    Button {
                        importer.selectedField = field
                        importer.isCapturing = true
                    } label: { Label("Camera", systemImage: "camera").frame(minHeight: 44) }
                    .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                }
            }
            .disabled(isProcessing)
            if let reference {
                if [.image, .gif].contains(field.type) {
                    MobileContentValueView(value: .media(reference), mediaStore: mediaStore, isAnswerRevealed: true)
                        .frame(maxHeight: 160)
                        .accessibilityIdentifier(mode.identifier("preview", for: field))
                }
                Label("Media ready", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(role: .destructive) { draft.removeMedia(for: field.id) } label: { Text("Remove Media").frame(minHeight: 44) }
                    .disabled(isProcessing)
            }
        }
    }
}

private struct MobileItemFieldRow<Editor: View>: View {
    let field: FieldDef
    @ViewBuilder var editor: () -> Editor
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(field.name).font(.subheadline.weight(.medium))
                if field.isRequired { Text("Required").font(.caption).foregroundStyle(.secondary) }
            }
            editor()
        }.padding(.vertical, 4)
            .buttonStyle(.borderless)
    }
}

private struct MobileCameraCapture {
    let data: Data
    let temporaryURL: URL?
}

private struct MobileCameraPicker: UIViewControllerRepresentable {
    let allowsVideo: Bool
    let completion: (Result<MobileCameraCapture, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = allowsVideo ? [UTType.movie.identifier] : [UTType.image.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let completion: (Result<MobileCameraCapture, Error>) -> Void
        private var encodingTask: Task<Void, Never>?
        init(completion: @escaping (Result<MobileCameraCapture, Error>) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            encodingTask?.cancel()
            completion(.failure(CocoaError(.userCancelled)))
        }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                encodingTask?.cancel()
                encodingTask = Task {
                    let data = await Task.detached(priority: .userInitiated) { image.jpegData(compressionQuality: 0.92) }.value
                    guard !Task.isCancelled else { return }
                    if let data { completion(.success(MobileCameraCapture(data: data, temporaryURL: nil))) }
                    else { completion(.failure(MediaError.readFailed)) }
                }
            } else if let url = info[.mediaURL] as? URL {
                do { completion(.success(MobileCameraCapture(data: try Data(contentsOf: url, options: [.mappedIfSafe]), temporaryURL: url))) }
                catch { completion(.failure(error)) }
            } else {
                completion(.failure(CocoaError(.fileReadUnknown)))
            }
        }
    }
}
#endif

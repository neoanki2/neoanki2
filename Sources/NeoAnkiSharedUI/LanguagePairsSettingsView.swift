import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

/// Known Words → Languages: the languages the learner studies and the language for each one's
/// meanings, such as Japanese → English. Set once; Chrome Reading Mode picks the pair for the
/// page's language, and Add Word starts with the pair's meaning language.
struct LanguagePairsSettingsSection: View {
    private let load: @MainActor () async throws -> [LanguagePair]
    private let save: @MainActor ([LanguagePair]) async throws -> Void
    @State private var rows: [Row] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var saving: Task<Void, Never>?

    private struct Row: Identifiable, Equatable {
        let id = UUID()
        var learning: String
        var meaning: String
    }

    init(
        load: @escaping @MainActor () async throws -> [LanguagePair],
        save: @escaping @MainActor ([LanguagePair]) async throws -> Void
    ) {
        self.load = load
        self.save = save
    }

    var body: some View {
        Section {
            ForEach($rows) { $row in
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        VocabularyLanguagePicker(title: "I'm learning", selection: $row.learning)
                            .accessibilityIdentifier("language-pair-learning")
                        VocabularyLanguagePicker(title: "Meanings in", selection: $row.meaning)
                            .accessibilityIdentifier("language-pair-meaning")
                        if isDuplicate(row) {
                            Text("You already have a pair for \(languageName(row.learning)).")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                    Button(role: .destructive) { remove(row) } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this pair")
                    .accessibilityLabel("Remove pair")
                }
            }
            Button {
                rows.append(Row(learning: "", meaning: rows.last?.meaning ?? Locale.current.language.languageCode?.identifier ?? "en"))
            } label: {
                Label("Add Language Pair", systemImage: "plus")
            }
            .disabled(!loaded || rows.count >= LanguagePair.maximumCount)
            .accessibilityIdentifier("language-pair-add")
        } header: {
            Text("Languages")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Chrome Reading Mode uses the pair for the page's language, and Add Word starts with its meaning language.")
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .task {
            do {
                rows = try await load().map { Row(learning: $0.learningLanguage, meaning: $0.meaningLanguage) }
            } catch { self.error = UserFacingErrorMessages.message(from: error) }
            loaded = true
        }
        .onChange(of: rows) { _, _ in persist() }
    }

    private func isDuplicate(_ row: Row) -> Bool {
        !row.learning.isEmpty && rows.first { LanguagePair.normalized($0.learning) == LanguagePair.normalized(row.learning) }?.id != row.id
    }

    private func remove(_ row: Row) {
        rows.removeAll { $0.id == row.id }
    }

    /// Saves the complete rows; a row still missing a language waits until it has both.
    private func persist() {
        guard loaded else { return }
        let pairs = rows.filter { !$0.learning.isEmpty && !$0.meaning.isEmpty }
            .map { LanguagePair(learningLanguage: $0.learning, meaningLanguage: $0.meaning) }
        // One save at a time, in order, so the last change is the one kept.
        let previous = saving
        saving = Task {
            await previous?.value
            do {
                try await save(pairs)
                error = nil
            } catch { self.error = UserFacingErrorMessages.message(from: error) }
        }
    }
}

/// The Languages sheet in Known Words, on Mac, iPhone, and iPad.
struct LanguagePairsSheet: View {
    let library: any LibraryLanguagePairs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                LanguagePairsSettingsSection(
                    load: { try await library.languagePairs() },
                    save: { try await library.setLanguagePairs($0) }
                )
            }
            .formStyle(.grouped)
            .navigationTitle("Languages")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("language-pairs-done")
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 320, idealHeight: 420)
#endif
    }
}

import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

struct StudySettingsView: View {
    @AppStorage(StudyPreferences.usesPassFailGrades) private var usesPassFailGrades = false

    var body: some View {
        Form {
            Section("Grading") {
                Toggle("Use Fail / Pass grades", isOn: $usesPassFailGrades)
                    .accessibilityIdentifier("usesPassFailGrades")

                Text("Shows two choices while studying. Fail schedules as Again; Pass schedules as Good.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Infinite Study") {
                InfiniteStudyPriceSetting()
            }
            ReaderSettingsSection()
        }
        .formStyle(.grouped)
        .padding()
        .frame(minWidth: 420, idealWidth: 480, minHeight: 340, idealHeight: 400)
    }
}

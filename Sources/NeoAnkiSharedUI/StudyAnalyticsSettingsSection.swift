import NeoAnkiFeatures
import SwiftUI

public struct StudyAnalyticsSettingsSection: View {
    private let analytics: StudyAnalytics?
    @State private var updateFailed = false

    public init(analytics: StudyAnalytics?) {
        self.analytics = analytics
    }

    public var body: some View {
        if let analytics, analytics.isAvailable {
            Section {
                Toggle("Share study activity", isOn: Binding(
                    get: { analytics.isEnabled },
                    set: { enabled in
                        do { try analytics.setEnabled(enabled) }
                        catch { updateFailed = true }
                    }
                ))
                .accessibilityIdentifier("share-study-analytics")
                Link(
                    "Study Analytics Privacy Details",
                    destination: URL(string: "https://neoanki2.github.io/user/privacy/#optional-study-analytics")!
                )
            } header: {
                Text("Study Analytics")
            } footer: {
                Text("Share daily card-review counts and a random installation ID with NeoAnki2 to measure how much people study. Card content and answers stay private. Turning this off stops sharing and discards counts waiting to be sent. Shared counts are kept for 90 days.")
            }
            .alert("Could Not Update Study Analytics", isPresented: $updateFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your sharing preference is unchanged. Please try again.")
            }
        }
    }
}

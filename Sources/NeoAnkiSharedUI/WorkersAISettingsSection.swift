import NeoAnkiFeatures
import SwiftUI

public struct WorkersAISettingsSection: View {
    @AppStorage(ContextGenerationSettings.workersAIEnabledKey) private var isEnabled = false

    public init() {}

    public var body: some View {
        let isConfigured = ContextGenerationSettings.workersAIEndpoint != nil
        Section {
            Toggle("Enable Cloudflare Workers AI", isOn: Binding(
                get: { isConfigured && isEnabled },
                set: { isEnabled = $0 }
            ))
            .disabled(!isConfigured)
            .accessibilityIdentifier("workers-ai-generation-enabled")
        } header: {
            Text("Example Generation")
        } footer: {
            if isConfigured {
                Text("When you choose Generate Example, NeoAnki sends the word or phrase, its meaning, and the language to Cloudflare to draft a sentence.")
            } else {
                Text("Cloudflare Workers AI is unavailable in this build.")
            }
        }
    }
}

import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

/// The Mac Recordings pane: the shared list on the detail background.
struct SavedResponsesView: View {
    let model: SavedResponsesFeatureModel

    var body: some View {
        SavedResponsesScreen(model: model, presentation: .mac)
            .background(DesignSystem.detailBackground)
    }
}

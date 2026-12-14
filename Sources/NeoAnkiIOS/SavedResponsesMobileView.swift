#if os(iOS)
import NeoAnkiFeatures
import NeoAnkiSharedUI
import SwiftUI

struct SavedResponsesMobileView: View {
    let model: SavedResponsesFeatureModel

    var body: some View {
        SavedResponsesScreen(model: model, presentation: .mobile)
    }
}
#endif

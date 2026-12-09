import NeoAnkiApplication
import SwiftUI

/// The starter gallery shown wherever a new item type begins. Each choice
/// opens an independent, editable draft; nothing is saved until Save.
public struct ItemTypeStarterMenuItems: View {
    private let choose: (ItemTypeStarter) -> Void

    public init(choose: @escaping (ItemTypeStarter) -> Void) {
        self.choose = choose
    }

    public var body: some View {
        // Keep the established plain titles for the blank starters.
        Button("Basic") { choose(.basic) }
            .accessibilityIdentifier("item-type-starter.basic")
        Button("Image Occlusion") { choose(.imageOcclusion) }
            .accessibilityIdentifier("item-type-starter.imageOcclusion")
        Section("Starters") {
            ForEach(ItemTypeStarter.gallery) { starter in
                Button { choose(starter) } label: {
                    Label {
                        Text(starter.title)
                        Text(starter.summary)
                    } icon: {
                        Image(systemName: starter.systemImage)
                    }
                }
                .accessibilityIdentifier("item-type-starter.\(starter.rawValue)")
                .accessibilityHint(starter.summary)
            }
        }
    }
}

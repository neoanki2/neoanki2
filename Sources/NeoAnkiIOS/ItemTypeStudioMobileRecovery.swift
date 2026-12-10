import Foundation
import NeoAnkiApplication

/// Where the mobile Item Type Studio takes the learner after Save finds an
/// invalid draft. The alert explains the first issue; dismissing it opens the
/// screen that owns the invalid control so its editor can focus it.
enum ItemTypeStudioMobileRecovery: Equatable {
    static let alertTitle = "Finish This Item Type"

    case itemTypeName
    case field(UUID)
    case cardSetup(UUID)

    init(_ target: ItemTypeStudioValidationTarget) {
        switch target {
        case .itemTypeName: self = .itemTypeName
        case let .field(id): self = .field(id)
        case let .cardSetup(id),
             let .component(cardSetupID: id, componentID: _),
             let .availability(cardSetupID: id),
             let .answerMethod(cardSetupID: id),
             let .layout(cardSetupID: id),
             let .recipe(cardSetupID: id, purpose: _):
            self = .cardSetup(id)
        }
    }
}

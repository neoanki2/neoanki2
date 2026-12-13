import Foundation
import NeoAnkiCore

/// Card maturity text shown by item detail and browse on every platform.
public enum MaturityPresentation {
    /// Names one card of an item: its card setup, plus the occlusion region
    /// group or cloze blank it studies.
    public static func cardName(_ detail: CardMaturityDetail, itemType: ItemType) -> String {
        let setup = itemType.templates.first(where: { $0.id == detail.templateID })?.name ?? "Card"
        if let group = detail.occlusionGroup { return "\(setup) · region group \(group)" }
        if let group = detail.clozeGroup { return "\(setup) · blank \(group)" }
        return setup
    }

    /// The notice shown when maturity could not be read but the rest of the
    /// screen loaded.
    public static func unavailableMessage(_ issue: String) -> String {
        "Maturity is unavailable. " + issue
    }

    public static func unavailableMessage(for error: any Error) -> String {
        unavailableMessage(UserFacingErrorMessages.message(from: error))
    }
}

/// How a multiple-choice card lays out its options. Every arrangement answers
/// in one step and sits in the footer slot where the grade buttons appear
/// next. Narrow screens and large text fall back toward `.list`.
public enum StudyChoiceArrangement: Equatable, Sendable {
    /// Short single tokens such as note names: one centered row of equal
    /// tiles, then two balanced rows.
    case tiles
    /// Four or more short one-line phrases: a two-column grid.
    case grid
    /// Sentences and anything longer: one full-width row per option.
    case list

    /// Longest label that still reads as a tile.
    public static let tileLabelLimit = 12
    /// Longest label that still fits half the footer's width.
    public static let gridLabelLimit = 32

    public init(labels: [String]) {
        if labels.allSatisfy({ $0.count <= Self.tileLabelLimit && !$0.contains(where: \.isWhitespace) }) {
            self = .tiles
        } else if labels.count >= 4,
                  labels.allSatisfy({ $0.count <= Self.gridLabelLimit && !$0.contains(where: \.isNewline) }) {
            self = .grid
        } else {
            self = .list
        }
    }
}

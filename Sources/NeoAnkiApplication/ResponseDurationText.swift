import Foundation

/// Elapsed time of a recorded response, as minutes and seconds ("1:05"). The
/// live recording timer and saved responses use the same format.
public enum ResponseDurationText {
    public static func text(seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    public static func text(milliseconds: Int) -> String {
        text(seconds: TimeInterval(milliseconds) / 1_000)
    }
}

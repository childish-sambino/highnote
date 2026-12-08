import Foundation

/// Song positions as text. A length that isn't a number, or is beyond a day, still reads as a time.
public enum SongTime {
    private static let maxSeconds = 86_400.0

    /// `m:ss`.
    public static func clock(_ seconds: Double) -> String {
        let whole = Int(bounded(seconds))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// `m:ss.xx`.
    public static func preciseClock(_ seconds: Double) -> String {
        let hundredths = Int((bounded(seconds) * 100).rounded())
        return String(format: "%d:%02d.%02d", hundredths / 6000, hundredths / 100 % 60, hundredths % 100)
    }

    private static func bounded(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, 0), maxSeconds) : 0
    }
}

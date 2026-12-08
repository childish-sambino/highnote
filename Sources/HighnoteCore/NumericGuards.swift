import Foundation

/// Conversions for numbers that come from a file, the tap, a model, or a resampler. A NaN, an infinity, or an
/// absurd magnitude never reaches an integer conversion or a stored sample.
enum Numeric {
    /// The largest magnitude `int` accepts, far past any sample index or count here.
    static let limit = 1e15

    /// `x` rounded by `rule` as an `Int`, or nil when it isn't a number or is beyond `limit`.
    static func int(_ x: Double, _ rule: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Int? {
        guard x.isFinite, abs(x) <= limit else { return nil }
        return Int(x.rounded(rule))
    }

    /// `x`, or 0 when it is NaN or infinite.
    static func finiteOrZero(_ x: Float) -> Float {
        x.isFinite ? x : 0
    }
}

import Foundation

/// Turns one row of RMVPE salience into a pitch. `scripts/reference.py` is the spec this matches.
public enum SalienceDecoder {
    public static let bins = 360

    public static func cents(bin: Int) -> Double {
        20 * Double(bin) + 1997.3794084376191
    }

    /// The pitch in Hz, or nil when the row's peak doesn't exceed `threshold`. The pitch is the salience-weighted
    /// average of the 9 bins around the peak; bins past either end count as zero.
    public static func hz(_ row: UnsafeBufferPointer<Float>, threshold: Double) -> Double? {
        precondition(row.count == bins)
        var best = 0
        for k in 1..<bins where row[k] > row[best] { best = k }
        guard Double(row[best]) > threshold else { return nil }

        var total = 0.0
        var weighted = 0.0
        for k in max(0, best - 4)...min(bins - 1, best + 4) {
            let value = Double(row[k])
            total += value
            weighted += value * cents(bin: k)
        }
        let cents = weighted / max(total, 1e-9)
        return 10 * pow(2, cents / 1200)
    }

    public static func midi(hz: Double) -> Double {
        69 + 12 * log2(hz / 440)
    }
}

import Foundation

/// The pitches a lane or plot shows, in MIDI semitones.
public struct PitchRange: Sendable, Equatable {
    public var low: Double
    public var high: Double

    public init(low: Double, high: Double) {
        self.low = low
        self.high = high
    }

    /// Centered on `center`, `span` semitones tall.
    public init(center: Double, span: Double) {
        low = center - span / 2
        high = center + span / 2
    }

    public var span: Double { high - low }
    public var center: Double { (low + high) / 2 }
}

/// How tall the lane's pitch range is, which fixes how thick the band is: the band is one semitone tall, ±50 cents.
public enum LaneRange {
    public static let lowPercentile = 0.02
    public static let highPercentile = 0.98
    /// Semitones added past the percentiles on each side.
    public static let margin = 2.0
    public static let minimumSpan = 12.0
    /// The thinnest the band is allowed to be, in points.
    public static let minimumBandPoints = 16.0
    /// How tall a range is, in semitones, when the lane has no learned melody to fit.
    public static let followSpan = 20.0
    /// How far the recent median may sit from the range's center, in semitones, before the range follows it.
    public static let followSlack = 5.0
    /// How long the lane takes to move to a new range.
    public static let followSeconds = 0.3

    /// The points a band one semitone tall takes in a lane of `height` points showing `range`.
    public static func pointsPerSemitone(_ range: PitchRange, height: Double) -> Double {
        height / range.span
    }

    /// The tallest range, in semitones, that keeps the band at least `minimumBandPoints` thick in `height` points. The
    /// lane's thinnest band is the default; a plot read at rest passes its own.
    public static func widestSpan(height: Double, minimumBandPoints: Double = LaneRange.minimumBandPoints) -> Double {
        height / minimumBandPoints
    }

    /// The range for a take on a learned song, from every voiced note the take can play: the 2nd to the 98th
    /// percentile, widened by `margin` on each side and at least `minimumSpan` tall. When that would make the band
    /// thinner than `minimumBandPoints` (the lane's, unless one is given), the range is cut to the tallest one that
    /// doesn't, centered on the median, and the extremes clip. Nil without notes, and a note that isn't a number is
    /// left out. This sorts the notes, so it runs once per take, not once per frame.
    public static func fitting(
        _ midis: [Double], height: Double, minimumBandPoints: Double = LaneRange.minimumBandPoints
    ) -> PitchRange? {
        let sorted = midis.filter(\.isFinite).sorted()
        guard !sorted.isEmpty, height.isFinite, height > 0 else { return nil }
        let low = percentile(sorted, lowPercentile)
        let high = percentile(sorted, highPercentile)
        let span = max(high - low + 2 * margin, minimumSpan)
        if height / span >= minimumBandPoints {
            return PitchRange(center: (low + high) / 2, span: span)
        }
        return PitchRange(
            center: percentile(sorted, 0.5), span: widestSpan(height: height, minimumBandPoints: minimumBandPoints))
    }

    /// The range for a take with no learned melody. It keeps `previous` until `recentMedian`, the song line's median
    /// over the last few seconds, is more than `followSlack` semitones from its center, and then it is centered on
    /// that median rounded to a semitone. With no median and no previous range it is centered on the middle of the
    /// voice, C4.
    public static func following(_ previous: PitchRange?, recentMedian: Double?, height: Double) -> PitchRange {
        let span = min(followSpan, widestSpan(height: height))
        guard let previous else { return PitchRange(center: (recentMedian ?? 60).rounded(), span: span) }
        if let recentMedian, abs(recentMedian - previous.center) > followSlack {
            return PitchRange(center: recentMedian.rounded(), span: span)
        }
        return PitchRange(center: previous.center, span: span)
    }

    /// The middle of `midis`, by counting them into quarter-semitone bins, so it needs no sort. Nil when there are
    /// none.
    public static func median(_ midis: [Double]) -> Double? {
        let binsPerSemitone = 4.0
        let bins = 128 * Int(binsPerSemitone)
        var counts = [Int](repeating: 0, count: bins)
        var total = 0
        for midi in midis where midi.isFinite {
            let bin = min(max(Int((midi * binsPerSemitone).rounded(.down)), 0), bins - 1)
            counts[bin] += 1
            total += 1
        }
        guard total > 0 else { return nil }
        var seen = 0
        for (bin, count) in counts.enumerated() {
            seen += count
            if seen * 2 >= total { return (Double(bin) + 0.5) / binsPerSemitone }
        }
        return nil
    }

    /// `from` moved toward `to` by `progress`, 0 to 1, along an exponential ease-out.
    public static func eased(from: PitchRange, to: PitchRange, progress: Double) -> PitchRange {
        let p = min(max(progress, 0), 1)
        let shape = (1 - exp(-5 * p)) / (1 - exp(-5))
        return PitchRange(
            low: from.low + (to.low - from.low) * shape, high: from.high + (to.high - from.high) * shape)
    }

    private static func percentile(_ sorted: [Double], _ share: Double) -> Double {
        sorted[Int((Double(sorted.count - 1) * share).rounded())]
    }
}
